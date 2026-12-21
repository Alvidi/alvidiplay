import SwiftUI
import WebKit

/// YouTube Music (y YouTube) dentro de la app. Es la página de siempre, con la sesión del usuario si entra en ella;
/// AlvidiPlay solo mira la dirección del vídeo para poder bajarlo.
@MainActor
final class Browser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    enum Site: String, CaseIterable {
        case music = "YouTube Music", videos = "YouTube"
        var home: URL { URL(string: self == .music ? "https://music.youtube.com/" : "https://www.youtube.com/")! }
    }
    @Published private(set) var site = Site.music

    /// El vídeo abierto. En YouTube Music, la canción que suena, aunque se esté mirando otra página.
    @Published private(set) var video: String?
    @Published private(set) var song: String?
    @Published private(set) var loading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var problem: String?
    /// Empieza a sonar algo en la página.
    var started: () -> Void = {}

    private var watches: [NSKeyValueObservation] = []
    private(set) var opened = false

    lazy var web: WKWebView = {
        let c = WKWebViewConfiguration()
        c.applicationNameForUserAgent = "Version/17.0 Safari/605.1.15 AlvidiPlay/0.1"
        c.preferences.isElementFullscreenEnabled = true
        if CommandLine.arguments.contains("--carpeta") {
            // Las pruebas van sin la sesión del usuario y en silencio: no ensucian su historial.
            c.websiteDataStore = .nonPersistent()
            c.userContentController.addUserScript(WKUserScript(source: "document.addEventListener('play', e => { e.target.muted = true }, true)", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        c.userContentController.add(Weak(self), name: "suena")
        // Las vistas previas que salen al pasar el ratón van sin sonido: esas no cuentan.
        c.userContentController.addUserScript(WKUserScript(source: """
            for (const e of ['play', 'volumechange']) document.addEventListener(e, v => {
              const m = v.target; if (m instanceof HTMLMediaElement && !m.paused && !m.muted && m.volume > 0) webkit.messageHandlers.suena.postMessage({})
            }, true);
            if (location.hostname === 'music.youtube.com') {
              let before = '';
              const tell = () => { try {
                const d = document.getElementById('movie_player')?.getVideoData?.();
                if (d && d.video_id && d.video_id + d.title !== before) { before = d.video_id + d.title; webkit.messageHandlers.suena.postMessage({ id: d.video_id, title: d.title || '' }) }
              } catch {} };
              for (const e of ['play', 'playing', 'loadedmetadata']) document.addEventListener(e, () => { tell(); setTimeout(tell, 600) }, true)
            }
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let w = WKWebView(frame: .zero, configuration: c)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        // YouTube cambia de vídeo sin recargar la página: se sigue la dirección.
        watches = [
            w.observe(\.url) { [weak self] w, _ in MainActor.assumeIsolated { self?.moved(w.url) } },
            w.observe(\.isLoading) { [weak self] w, _ in MainActor.assumeIsolated { self?.loading = w.isLoading } },
            w.observe(\.canGoBack) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoBack = w.canGoBack } },
            w.observe(\.canGoForward) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoForward = w.canGoForward } },
        ]
        return w
    }()

    func open() {
        if opened, web.url != nil { return }
        opened = true; problem = nil
        web.load(URLRequest(url: site.home))
    }
    func go(_ to: Site) { open(to.home) }
    func open(_ url: URL) {
        opened = true; problem = nil
        web.load(URLRequest(url: url))
    }
    func reload() { problem = nil; if web.url == nil { web.load(URLRequest(url: site.home)) } else { web.reload() } }
    func pause() { if opened { web.pauseAllMediaPlayback(completionHandler: nil) } }

    private func moved(_ url: URL?) {
        let host = url?.host?.lowercased()
        if host == "music.youtube.com" { site = .music } else if host?.hasSuffix("youtube.com") == true, host != "consent.youtube.com", host != "accounts.youtube.com" { site = .videos }
        let id = url.flatMap { YouTubeLink.id($0.absoluteString) }
        if site == .videos || id != nil { if id != video { video = id; song = nil } }
    }

    /// Lo que dice la página que suena. Solo se usa el identificador, y solo si lo parece.
    private func heard(_ body: Any) {
        guard let d = body as? [String: Any], let raw = d["id"] as? String else { started(); return }
        guard site == .music, let id = YouTubeLink.id(YouTubeLink.page(raw)) else { return }
        let title = (d["title"] as? String).map { String($0.prefix(120)) }.flatMap { $0.isEmpty ? nil : $0 }
        // Solo se avisa si cambia: cada aviso repinta la pantalla mientras la página cambia de canción.
        if video != id { video = id }
        if song != title { song = title }
    }

    /// Solo YouTube y la entrada de Google se quedan aquí; lo demás se abre en el navegador de siempre.
    static func stays(_ url: URL) -> Bool {
        guard url.scheme == "https" || url.scheme == "http", let host = url.host?.lowercased() else { return url.scheme == "about" }
        if host == "youtu.be" { return true }
        if host.range(of: #"^(accounts|consent|myaccount)\.google\.(com|[a-z]{2}|com?\.[a-z]{2})$"#, options: .regularExpression) != nil { return true }
        return ["youtube.com", "youtube-nocookie.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame ?? true, let url = action.request.url, !Self.stays(url) else { return .allow }
        // Solo si lo ha pulsado él: una página no puede abrirle cosas sola.
        if action.navigationType == .linkActivated, url.scheme == "https" || url.scheme == "http" { NSWorkspace.shared.open(url); return .cancel }
        return url.scheme == "https" ? .allow : .cancel
    }

    /// Lo que querría abrirse en otra ventana se abre aquí mismo.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { if Self.stays(url) { webView.load(action.request) } else if action.navigationType == .linkActivated, url.scheme == "https" { NSWorkspace.shared.open(url) } }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        // Cancelar una carga para empezar otra no es un fallo.
        if e.code != NSURLErrorCancelled, e.domain != "WebKitErrorDomain" { problem = error.localizedDescription }
    }
    /// Página cargada de nuevo: lo que sonaba en la anterior ya no suena.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        problem = nil; song = nil
        video = webView.url.flatMap { YouTubeLink.id($0.absoluteString) }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    /// WebKit se queda con quien escucha: así no se retiene al navegador.
    private final class Weak: NSObject, WKScriptMessageHandler {
        weak var to: Browser?
        init(_ to: Browser) { self.to = to }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) { MainActor.assumeIsolated { to?.heard(message.body) } }
    }
}

struct BrowserScreen: View {
    @ObservedObject var browser: Browser

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                IconButton(symbol: "chevron.left", label: "Página anterior") { browser.web.goBack() }.disabled(!browser.canGoBack).opacity(browser.canGoBack ? 1 : 0.3)
                IconButton(symbol: "chevron.right", label: "Página siguiente") { browser.web.goForward() }.disabled(!browser.canGoForward).opacity(browser.canGoForward ? 1 : 0.3)
                IconButton(symbol: "arrow.clockwise", label: "Recargar") { browser.reload() }
                if browser.loading { ProgressView().controlSize(.small).padding(.leading, 4) }
                Spacer()
                Picker("Página", selection: Binding(get: { browser.site }, set: { browser.go($0) })) { ForEach(Browser.Site.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(WindowBar())
            AppleMusicCheckBar()
            ZStack(alignment: .bottomTrailing) {
                WebPage(web: browser.web)
                if let problem = browser.problem {
                    VStack(spacing: 12) {
                        EmptyState(symbol: "wifi.slash", title: "No se puede abrir YouTube", text: problem)
                        Button("Reintentar") { browser.reload() }.buttonStyle(.borderedProminent).padding(.bottom, 60)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.ultraThickMaterial)
                }
                if let video = browser.video { GrabButton(video: video, song: browser.song, onlyAudio: browser.site == .music).id(video).padding(22).padding(.bottom, browser.site == .music ? 72 : 0) }
            }
        }
        .onAppear { browser.open() }
        .onDisappear { browser.pause() }
    }
}

private struct WebPage: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

/// El botón que flota sobre la página. Solo sale cuando hay un vídeo abierto.
struct GrabButton: View {
    let video: String
    /// En YouTube Music, cuál es: puede no verse en la página.
    var song: String?
    /// En YouTube Music no se pregunta: siempre solo el sonido.
    var onlyAudio = false
    @EnvironmentObject private var downloader: Downloader
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var tool: DownloadTool
    @AppStorage("calidadVideo") private var quality = 2160
    @State var asking = false
    @State private var added = false

    var body: some View {
        let job = downloader.jobs.first { $0.video == video && ($0.active || $0.state == .done) }
        // Para no bajar dos veces la misma sin querer.
        let queued = onlyAudio && downloader.jobs.contains { $0.video == video && $0.mode == .audio && $0.active }
        let have = onlyAudio && library.tracks.contains { $0.kind == .music && $0.youtube == video }
        let note: String? = added ? "Añadida a descargas" : have ? "Ya la tienes" : queued ? "Bajando…" : nil
        Button { if onlyAudio, tool.status == .ready { pick(.audio) } else { asking = true } } label: {
            Label(note ?? song.map { "Descargar «\($0.count > 34 ? $0.prefix(32) + "…" : $0[...])»" } ?? "Descargar", systemImage: note == nil ? "arrow.down" : "checkmark")
                .font(.headline).foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 12)
                .background(Theme.gradient, in: Capsule()).shadow(color: .black.opacity(0.45), radius: 12, y: 5).contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(note != nil)
        .popover(isPresented: $asking, arrowEdge: .top) { GrabMenu(quality: $quality, before: job, pick: pick) }
    }

    private func pick(_ mode: DownloadMode) {
        asking = false
        guard downloader.add(YouTubeLink.page(video), mode: mode, quality: quality) > 0 else { return }
        added = true
        Task { try? await Task.sleep(for: .seconds(2.5)); added = false }
    }
}

struct GrabMenu: View {
    @Binding var quality: Int
    let before: DownloadJob?
    let pick: (DownloadMode) -> Void
    @EnvironmentObject private var tool: DownloadTool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let before {
                Text(before.active ? "Ya está en la cola (\(before.mode.label.lowercased()))" : "Ya la has bajado (\(before.mode.label.lowercased()))")
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 4)
            }
            if tool.status == .ready {
                ForEach(DownloadMode.allCases) { mode in
                    Choice(title: mode.label, symbol: mode == .audio ? "music.note" : mode == .videoAudio ? "play.rectangle" : "speaker.slash") { pick(mode) }
                }
                Divider().padding(.vertical, 4)
                Picker("Calidad del vídeo", selection: $quality) {
                    ForEach(Downloader.qualities.filter { $0.0 <= 1080 || Downloader.readsAV1 }, id: \.0) { Text($0.1).tag($0.0) }
                }
                .padding(.horizontal, 10)
            } else { Text("Primero instala el descargador, en «Descargar».").padding(10) }
        }
        .padding(12).frame(width: 250)
    }

    private struct Choice: View {
        let title: String, symbol: String
        let action: () -> Void
        @State private var hover = false
        var body: some View {
            Button(action: action) {
                HStack(spacing: 10) { Image(systemName: symbol).foregroundStyle(Theme.sky).frame(width: 22); Text(title); Spacer() }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(.primary.opacity(hover ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hover = $0 }
        }
    }
}
