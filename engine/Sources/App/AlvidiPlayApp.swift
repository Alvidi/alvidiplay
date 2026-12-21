import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Todo lo que comparte la app.
@MainActor
final class AppModel: ObservableObject {
    enum Screen: Hashable { case home, music, videos, playlist(UUID), browse, download, options, repeats }
    enum Sheet: Identifiable {
        case edit(Track, TagEditor.Tags? = nil), newPlaylist([String]), rename(String, (String) -> Void)
        var id: String {
            switch self {
            case .edit(let t, _): "editar" + t.id
            case .newPlaylist: "lista"
            case .rename: "nombre"
            }
        }
    }

    /// Qué se está viendo: una pantalla y, dentro, quizá solo un grupo.
    struct Place: Equatable { var screen = Screen.home; var group: String? }
    @Published private var place = Place()
    @Published private var past: [Place] = []
    @Published private var future: [Place] = []
    var screen: Screen {
        get { place.screen }
        set { go(Place(screen: newValue)) }
    }
    /// El grupo que se está mirando; nil, todos.
    var group: String? {
        get { place.group }
        set { go(Place(screen: screen, group: newValue)) }
    }
    @Published var nowPlayingOpen = false
    @Published var search = ""
    @Published var alert: String?
    @Published var sheet: Sheet?
    @Published var fullScreen = false
    @Published var deleting: Library.Playlist?
    /// Lo que se va a borrar, a la espera de que el usuario diga que sí.
    @Published var trashing: [Track] = []
    /// Al borrar repetidas, la que se queda: ocupa su sitio en las listas.
    @Published var keeping: Track?
    /// Cambia cada vez que se pulsa ⌘F.
    @Published var findPressed = 0

    let library: Library
    let player = Player()
    let browser = Browser()
    @Published var importing = false
    private(set) lazy var agents = AgentDesk(self)
    private var watching: AnyCancellable?
    let tool: DownloadTool
    let downloader: Downloader
    let loudness: LoudnessStore
    let equalizer: EqualizerStore
    let listening: Listening
    let repeats: Repeats
    private var keys: Any?
    private var gestures: Any?
    private var slide = CGSize.zero, slid = false
    private var windowTokens: [NSObjectProtocol] = []

    init() {
        // «--carpeta ruta» abre la app sobre una carpeta de pruebas sin tocar los ajustes del usuario.
        let args = CommandLine.arguments
        var fixed: URL?
        if let i = args.firstIndex(of: "--carpeta"), i + 1 < args.count { fixed = URL(fileURLWithPath: args[i + 1], isDirectory: true) }
        library = Library(fixedRoot: fixed)
        // «--descargador ruta» usa un yt-dlp de mentira, para probar los avisos sin internet.
        var fake: URL?
        if fixed != nil, let i = args.firstIndex(of: "--descargador"), i + 1 < args.count { fake = URL(fileURLWithPath: args[i + 1]) }
        tool = DownloadTool(binary: fake)
        downloader = Downloader(library: library, tool: tool)
        loudness = LoudnessStore(library: library)
        listening = Listening(library: library)
        repeats = Repeats(library: library)
        player.heard = { [listening] in listening.add($0) }
        equalizer = EqualizerStore(defaults: fixed == nil ? .standard : nil)
        equalizer.spectrum = { [loudness] in loudness.level($0)?.spectrum }
        equalizer.changed = { [player] in player.updateGain() }
        player.soundFor = { [equalizer] in equalizer.on ? equalizer.setting($0) : nil }
        player.gainFor = { [loudness] in loudness.gain($0) }
        loudness.changed = { [player] in player.updateGain() }
        for (name, on) in [(NSWindow.didEnterFullScreenNotification, true), (NSWindow.willExitFullScreenNotification, false)] {
            windowTokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fullScreen = on }
            })
        }
        player.fadeSeconds = {
            let d = UserDefaults.standard
            return d.bool(forKey: "fundido") ? d.object(forKey: "segundosFundido") as? Double ?? 6 : 0
        }
        // Que no suenen a la vez la página y el reproductor: manda lo último que se pone.
        browser.started = { [player] in if player.playing { player.pause() } }
        watching = player.$playing.removeDuplicates().sink { [browser] on in if on { browser.pause() } }
        // En las pruebas solo se abre si se le da un enchufe aparte.
        if fixed == nil || ProcessInfo.processInfo.environment["ALVIDIPLAY_ENCHUFE"] != nil {
            agents.open(fixed != nil || UserDefaults.standard.object(forKey: "agentes") as? Bool ?? true)
        }
        // Atrás y adelante deslizando dos dedos, o con los botones laterales del ratón, como en Safari y en el Finder.
        gestures = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.gesture(event) ?? false } ? nil : event
        }
        // Espacio pausa y sigue; las flechas atrasan o adelantan 10 segundos. Nada de esto mientras se escribe.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard [49, 123, 124].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, event.window?.attachedSheet == nil, event.window?.sheetParent == nil,
                  !(event.window?.firstResponder is NSTextView), !Self.inPage(event.window?.firstResponder) else { return event }
            return MainActor.assumeIsolated {
                guard let self, self.player.current != nil else { return event }
                if event.keyCode == 49 { if !event.isARepeat { self.player.toggle() } }
                else { self.player.skip(event.keyCode == 124 ? 10 : -10) }
                return nil
            }
        }
    }

    /// Con el cursor en la página de YouTube, las teclas son suyas.
    private static func inPage(_ r: NSResponder?) -> Bool {
        var view = r as? NSView
        while let v = view { if v is WKWebView { return true }; view = v.superview }
        return false
    }

    /// Enseña el vídeo en el YouTube de dentro de la app.
    func openYouTube(_ track: Track) {
        if let id = track.youtube, let url = URL(string: track.kind == .music ? YouTubeLink.song(id) : YouTubeLink.page(id)) { openYouTube(url) }
    }
    func openYouTube(_ url: URL) {
        search = ""; nowPlayingOpen = false
        browser.open(url)
        screen = .browse
    }

    /// Acepta las propuestas de nombre, artista y grupo.
    func tidy(_ all: [Downloader.Proposal]) async {
        var failed: [String] = []
        for p in all {
            if p.tags == p.track.tags { downloader.settle(p.job); continue }
            do { player.replace(p.track.id, with: try await library.edit(p.track, tags: p.tags)) } catch { failed.append(p.track.title) }
        }
        if !failed.isEmpty { alert = "No he podido cambiar: " + failed.joined(separator: ", ") }
    }

    // MARK: Atrás y adelante

    private func go(_ new: Place) {
        guard new != place else { return }
        past.append(place); future = []
        if past.count > 100 { past.removeFirst() }
        place = new
    }

    /// Una lista borrada ya no es un sitio al que volver.
    private func exists(_ p: Place) -> Bool {
        if case .playlist(let id) = p.screen { return library.playlists.contains { $0.id == id } }
        return true
    }
    var canGoBack: Bool { !search.isEmpty || (screen == .browse && browser.canGoBack) || past.contains { exists($0) && $0 != place } }
    var canGoForward: Bool { future.contains { exists($0) && $0 != place } }

    func back() {
        // Primero se cierra lo que está encima: lo que suena o los resultados de buscar.
        if nowPlayingOpen { nowPlayingOpen = false; return }
        if !search.isEmpty { search = ""; return }
        if screen == .browse, browser.canGoBack { browser.web.goBack(); return }
        guard canGoBack else { return }
        while let last = past.popLast() {
            guard exists(last), last != place else { continue }
            future.append(place); place = last
            return
        }
    }

    func forward() {
        guard !nowPlayingOpen, canGoForward else { return }
        search = ""
        while let next = future.popLast() {
            guard exists(next), next != place else { continue }
            past.append(place); place = next
            return
        }
    }

    /// Devuelve si el gesto era para esto.
    private func gesture(_ event: NSEvent) -> Bool {
        guard let window = event.window, window.attachedSheet == nil, window.sheetParent == nil, !fullScreen else { return false }
        switch event.type {
        case .otherMouseDown:
            guard event.buttonNumber == 3 || event.buttonNumber == 4 else { return false }
            event.buttonNumber == 3 ? back() : forward()
            return true
        case .swipe:
            guard event.deltaX != 0 else { return false }
            event.deltaX > 0 ? back() : forward()
            return true
        default:
            // Respeta el ajuste del trackpad «Deslizar entre páginas».
            guard screen != .browse || !search.isEmpty, NSEvent.isSwipeTrackingFromScrollEventsEnabled, event.hasPreciseScrollingDeltas else { return false }
            if event.phase == .began { slide = .zero; slid = false }
            guard event.phase == .began || event.phase == .changed, !slid else { return false }
            let way: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
            slide.width += event.scrollingDeltaX * way
            slide.height += abs(event.scrollingDeltaY)
            guard abs(slide.width) > 70, abs(slide.width) > slide.height * 2 else { return false }
            slid = true
            slide.width > 0 ? back() : forward()
            return true
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Usar esta carpeta"
        panel.message = "Elige dónde guardar tu música y tus vídeos. Dentro se crearán las carpetas «Música» y «Vídeo»."
        panel.directoryURL = library.root?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if url != library.root { player.stop() }
            try library.open(url)
        } catch {
            alert = "No puedo usar esa carpeta: \(error.localizedDescription)"
        }
    }

    func chooseVideoFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Usar esta carpeta"
        panel.message = "Elige dónde guardar los vídeos. Los que ya tengas no se mueven."
        panel.directoryURL = library.folder(for: .video)?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try library.useVideoFolder(url) } catch { alert = error.localizedDescription }
    }

    /// Lo soltado desde el Finder. Si hay una lista abierta, entra también en ella.
    func importFiles(_ urls: [URL]) async {
        var list: UUID?
        if search.isEmpty, case .playlist(let id) = screen { list = id }
        importing = true
        let r = await library.importFiles(urls)
        importing = false
        if let list { library.add(r.ids, to: list) }
        var say: [String] = []
        if r.there > 0, list == nil { say.append(r.there == 1 ? "Este archivo ya está en tu biblioteca." : "\(r.there) archivos ya estaban en tu biblioteca.") }
        if !r.odd.isEmpty { say.append("AlvidiPlay no puede reproducir: \(r.odd.prefix(5).joined(separator: ", "))\(r.odd.count > 5 ? " y \(r.odd.count - 5) más" : "").") }
        if !r.failed.isEmpty { say.append("No he podido copiar: \(r.failed.prefix(5).joined(separator: ", "))\(r.failed.count > 5 ? " y \(r.failed.count - 5) más" : "").") }
        if r.ids.isEmpty, say.isEmpty { say.append("Ahí no hay música ni vídeos.") }
        if !say.isEmpty { alert = say.joined(separator: "\n") }
    }

    func rename(_ list: Library.Playlist) { sheet = .rename(list.name) { [library] new in library.update(list.id) { $0.name = new } } }

    /// Añade a una lista y avisa de las que ya estaban. Devuelve si ha entrado alguna.
    @discardableResult
    func add(_ ids: [String], to list: Library.Playlist) -> Bool {
        let repeated = library.add(ids, to: list.id)
        if let first = repeated.first {
            let title = library.tracks.first { $0.id == first }?.title ?? first
            alert = repeated.count == 1 ? "«\(title)» ya está en la lista «\(list.name)»."
                : "\(repeated.count) ya estaban en la lista «\(list.name)»."
            if repeated.count < ids.count { alert! += " He añadido \(ids.count - repeated.count == 1 ? "la otra" : "las demás")." }
        }
        return repeated.count < ids.count
    }

    func play(_ track: Track, in list: [Track]) {
        player.play(track, in: list)
        showIfVideo()
    }

    func showIfVideo() { if player.current?.kind == .video { nowPlayingOpen = true } }

    func toggleFullScreen() { (NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible })?.toggleFullScreen(nil) }

    func inGroup(_ tracks: [Track]) -> [Track] { group.map { g in tracks.filter { Groups.belongs($0.album, to: g) } } ?? tracks }

    /// Cambia el nombre del grupo en todas sus canciones y vídeos: dentro de cada archivo y en su nombre.
    @discardableResult
    func rename(group old: String, to new: String) async -> [String] {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Groups.key(name).isEmpty, name != old else { return [] }
        var failed: [String] = []
        for track in library.tracks where Groups.belongs(track.album, to: old) {
            var tags = track.tags
            tags.album = Groups.renamed(track.album, from: old, to: name)
            guard tags != track.tags else { continue }
            do { player.replace(track.id, with: try await library.edit(track, tags: tags)) } catch { failed.append(track.title) }
        }
        func fix(_ p: inout Place) { p.group = p.group.map { Groups.renamed($0, from: old, to: name) } }
        fix(&place); for i in past.indices { fix(&past[i]) }; for i in future.indices { fix(&future[i]) }
        if !failed.isEmpty { alert = "No he podido cambiar el grupo en: \(failed.joined(separator: ", "))." }
        return failed
    }

    /// Dentro de una lista, solo lo de esa lista; fuera, todo lo del grupo en Música o en Vídeos.
    func show(group name: String, like track: Track) {
        search = ""
        if case .playlist(let id) = screen, library.playlists.first(where: { $0.id == id })?.items.contains(track.id) == true {
            go(Place(screen: screen, group: name)); return
        }
        go(Place(screen: track.kind == .music ? .music : .videos, group: name))
    }

    func trash(_ track: Track, keeping keep: Track? = nil) {
        do {
            try library.moveToTrash(track); player.forget(track.id)
            if let keep { library.replaceInPlaylists(track.id, with: keep.id) }
        } catch { alert = "No he podido moverlo a la papelera: \(error.localizedDescription)" }
    }

    /// De un grupo de repetidas, se queda con una y pregunta antes de mandar las demás a la Papelera.
    func keep(_ track: Track, of group: Duplicates.Group) {
        keeping = track
        trashing = group.tracks.filter { $0.id != track.id }
    }

    /// Guarda un listado de toda la biblioteca para Excel o Numbers.
    func exportListing() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "AlvidiPlay - listado.csv"
        panel.message = "Todas tus canciones y vídeos, para abrir en Excel o en Numbers."
        panel.prompt = "Guardar"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let all = library.tracks.sorted { ($0.artist.lowercased(), $0.title.lowercased()) < ($1.artist.lowercased(), $1.title.lowercased()) }
        do { try Data(Listing.csv(all, playlists: library.playlists).utf8).write(to: url, options: .atomic) }
        catch { alert = "No he podido guardar el listado: \(error.localizedDescription)" }
    }
}

struct AlvidiPlayApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("AlvidiPlay", id: "principal") {
            RootView()
                .environmentObject(model)
                .environmentObject(model.library)
                .environmentObject(model.player)
                .environmentObject(model.tool)
                .environmentObject(model.downloader)
                .environmentObject(model.loudness)
                .environmentObject(model.equalizer)
                .environmentObject(model.listening)
                .frame(minWidth: 860, minHeight: 560)
                .tint(Theme.blue)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandMenu("Reproducción") {
                Button("Reproducir o pausar") { model.player.toggle() }.keyboardShortcut("p")
                Button("Siguiente") { model.player.next() }.keyboardShortcut(.rightArrow)
                Button("Anterior") { model.player.previous() }.keyboardShortcut(.leftArrow)
                Button("Adelantar 10 segundos (→)") { model.player.skip(10) }
                Button("Atrasar 10 segundos (←)") { model.player.skip(-10) }
                Divider()
                Button("Editar lo que suena…") { if let t = model.player.current { model.sheet = .edit(t) } }.keyboardShortcut("i")
                Divider()
                Button("Aleatorio") { model.player.toggleShuffle() }
                Button("Repetir") { model.player.cycleRepeat() }
            }
            CommandMenu("Ir") {
                Button("Atrás") { model.back() }.keyboardShortcut("[").disabled(!model.canGoBack && !model.nowPlayingOpen)
                Button("Adelante") { model.forward() }.keyboardShortcut("]").disabled(!model.canGoForward)
            }
            CommandGroup(after: .textEditing) { Button("Buscar") { model.findPressed += 1 }.keyboardShortcut("f") }
            CommandGroup(replacing: .newItem) {
                Button("Lista nueva…") { model.sheet = .newPlaylist([]) }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Descargar de YouTube…") { model.nowPlayingOpen = false; model.screen = .download }.keyboardShortcut("n")
                Button("Cambiar la carpeta…") { model.chooseFolder() }
                Divider()
                Button("Exportar listado…") { model.exportListing() }
                Button("Buscar repetidas") { model.nowPlayingOpen = false; model.search = ""; model.screen = .repeats }
            }
        }
    }
}
