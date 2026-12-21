import SwiftUI

struct DownloadScreen: View {
    @EnvironmentObject private var downloader: Downloader
    @EnvironmentObject private var tool: DownloadTool
    @State private var text = ""
    @State private var mode: DownloadMode = .audio
    @State private var hint: String?
    @AppStorage("calidadVideo") private var quality = 2160
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Descargar de YouTube") {
                Button { importing = true } label: { Label("Traer de Apple Music…", systemImage: "music.note.house") }
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "link").foregroundStyle(.secondary)
                    TextField("Pega aquí uno o varios enlaces", text: $text).textFieldStyle(.plain).font(.title3).onSubmit(add)
                    Button("Pegar") { text = NSPasteboard.general.string(forType: .string) ?? text }
                }
                .padding(12)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                HStack {
                    Picker("Qué guardar", selection: $mode) {
                        ForEach(DownloadMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
                    if mode != .audio {
                        Picker("Calidad", selection: $quality) {
                            ForEach(Downloader.qualities.filter { $0.0 <= 1080 || Downloader.readsAV1 }, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        .fixedSize().help("Si el vídeo no llega a esa calidad, baja la mejor que tenga")
                    }
                    Spacer()
                    Button(action: add) { Label("Descargar", systemImage: "arrow.down") }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let hint { Text(hint).font(.callout).foregroundStyle(.orange) }
            }
            .padding(16)
            .glass(18)

            if tool.status != .ready { InstallCard() }
            SlowDownCard()

            TidySection()
            if downloader.jobs.isEmpty {
                EmptyState(symbol: "arrow.down.circle", title: "Nada descargándose",
                           text: "El sonido va a la carpeta «Música» y los vídeos a «Vídeo».")
            } else {
                HStack {
                    Text("Historial de descargas").font(.title3.bold())
                    Spacer()
                    Button("Quitar las terminadas") { downloader.clearFinished() }.disabled(downloader.jobs.allSatisfy(\.active))
                }
                .padding(.horizontal, 8)
                ScrollView { LazyVStack(spacing: 6) { ForEach(downloader.jobs) { JobRow(job: $0) } }.padding(8) }.glass(18)
            }
        }
        .sheet(isPresented: $importing) { AppleMusicSheet() }
    }

    private func add() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if downloader.add(text, mode: mode, quality: quality) > 0 { text = ""; hint = nil }
        else { hint = "No veo ningún vídeo de YouTube ahí. Las listas enteras todavía no se pueden: pega los vídeos de uno en uno." }
    }
}

/// «Baja el ritmo»: YouTube está frenando. Naranja, para no confundirlo con el amarillo de actualizar.
struct SlowDownCard: View {
    @EnvironmentObject private var downloader: Downloader
    var body: some View {
        if let until = downloader.pausedUntil {
            TimelineView(.periodic(from: .now, by: 10)) { now in
                let minutes = max(1, Int((until.timeIntervalSince(now.date) / 60).rounded(.up)))
                HStack(spacing: 12) {
                    Image(systemName: "tortoise.fill").font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("YouTube pide bajar el ritmo").font(.headline)
                        Text("Sigo solo en \(minutes) \(minutes == 1 ? "minuto" : "minutos"). Lo que tienes en cola no se pierde.").font(.callout)
                    }
                    Spacer()
                    BannerButton(title: "Probar ya") { downloader.resumeNow() }
                }
                .foregroundStyle(.black)
                .padding(14)
                .background(Color(red: 1, green: 0.58, blue: 0.2), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}

/// La barra azul avanza suave hasta donde va la descarga.
private struct JobBar: View {
    let job: DownloadJob
    var body: some View {
        GeometryReader { g in
            Capsule().fill(.primary.opacity(0.12))
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.gradient).frame(width: max(5, g.size.width * job.progress))
                        .animation(.easeOut(duration: job.pace), value: job.progress)
                }
        }
        .frame(height: 5)
        .accessibilityElement()
        .accessibilityLabel("Avance")
        .accessibilityValue("\(Int(job.progress * 100)) %")
    }
}

/// Primera vez (o si se borra): el descargador se baja solo cuando el usuario lo pide.
struct InstallCard: View {
    @EnvironmentObject private var tool: DownloadTool
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "shippingbox.fill").font(.title).foregroundStyle(Theme.gradient)
            VStack(alignment: .leading, spacing: 3) {
                Text("Falta el descargador").font(.headline)
                Text(tool.lastError ?? "AlvidiPlay usa yt-dlp, un programa libre. Se baja de su página oficial en GitHub y se comprueba antes de usarlo.")
                    .font(.callout).foregroundStyle(tool.lastError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            }
            Spacer()
            if case .working(let what) = tool.status {
                ProgressView().controlSize(.small)
                Text(what)
            } else {
                Button("Instalar yt-dlp") { Task { await tool.install() } }.buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .glass(18)
    }
}

private struct JobRow: View {
    let job: DownloadJob
    @EnvironmentObject private var downloader: Downloader

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.mode == .audio ? "music.note" : "film").foregroundStyle(Theme.blue).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title).fontWeight(.medium).lineLimit(1)
                if job.active { JobBar(job: job) }
                Text(status).font(.caption).foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).textSelection(.enabled)
            }
            Spacer()
            switch job.state {
            case .waiting, .downloading: IconButton(symbol: "xmark", label: "Cancelar", size: 12) { downloader.cancel(job.id) }
            case .finishing: ProgressView().controlSize(.small)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.blue)
            case .failed, .cancelled: IconButton(symbol: "arrow.clockwise", label: "Volver a intentar", size: 13) { downloader.retry(job.id) }
            }
        }
        .padding(10)
    }

    private var failed: Bool { if case .failed = job.state { return true } else { return false } }
    private var status: String {
        switch job.state {
        case .waiting: "En espera · \(job.mode.label)"
        case .downloading, .finishing: job.step
        case .done: "Listo · \(job.mode.label) · \(job.date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().locale(Locale(identifier: "es_ES"))))"
        case .failed(let p): p.text
        case .cancelled: "Cancelada"
        }
    }
}

struct OptionsScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var tool: DownloadTool
    @EnvironmentObject private var loudness: LoudnessStore
    @State private var checking = false
    @AppStorage("agentes") private var agentsOn = true
    @State private var linked = AgentSetup.connected
    @State private var agentNote: String?
    @AppStorage("fundido") private var fadeOn = false
    @AppStorage("segundosFundido") private var fadeLength = 6.0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: "Opciones") { EmptyView() }
                box(library.videoRoot == nil ? "Carpeta de la biblioteca" : "Carpeta de la música", "folder.fill", library.root?.path ?? "") {
                    Button("Abrir") { if let r = library.root { NSWorkspace.shared.open(r) } }
                    Button("Cambiar…") { model.chooseFolder() }
                }
                box("Carpeta de los vídeos", "film", library.videoRoot?.path ?? "Junto a la música, en «\(Library.videoFolder)»") {
                    if library.videoRoot != nil { Button("Junto a la música") { do { try library.useVideoFolder(nil) } catch { model.alert = error.localizedDescription } } }
                    Button("Abrir") { if let r = library.folder(for: .video) { NSWorkspace.shared.open(r) } }
                    Button("Cambiar…") { model.chooseVideoFolder() }
                }
                box("Ordenar la biblioteca", "square.on.square", "Encuentra las canciones repetidas o guarda un listado de todas para Excel o Numbers.") {
                    Button("Buscar repetidas") { model.screen = .repeats }
                    Button("Exportar listado…") { model.exportListing() }
                }
                box("Igualar volumen", "speaker.wave.2.fill", loudness.on && loudness.pending > 0
                    ? "Midiendo \(loudness.pending) más…" : "Todas suenan igual de fuertes. No cambia tus archivos.") {
                    Toggle("Igualar volumen", isOn: $loudness.on).toggleStyle(.switch).labelsHidden()
                }
                box("Fundido entre canciones", "wave.3.forward", fadeOn
                    ? "La que acaba se va apagando mientras entra la siguiente." : "Cada canción termina antes de que empiece la otra.") {
                    if fadeOn {
                        Slider(value: $fadeLength, in: 1...12, step: 1) { Text("Duración del fundido") }.labelsHidden().frame(width: 130)
                        Text("\(Int(fadeLength)) s").monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                    }
                    Toggle("Fundido entre canciones", isOn: $fadeOn).toggleStyle(.switch).labelsHidden()
                }
                box("Agentes", "sparkles", agentNote ?? "Deja que Claude ordene tu música: nombres, listas y descargas. Nunca borra sin preguntarte aquí.") {
                    if agentsOn {
                        Button("Copiar para Claude Code") {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(AgentSetup.command, forType: .string)
                            agentNote = "Copiado. Pégalo una vez en el Terminal."
                        }
                        Button(linked ? "Desconectar Claude" : "Conectar Claude") {
                            do { try AgentSetup.set(!linked); linked = AgentSetup.connected; agentNote = "Hecho. Cierra la app de Claude con ⌘Q y vuelve a abrirla." }
                            catch { agentNote = error.localizedDescription }
                        }
                    }
                    Toggle("Agentes", isOn: $agentsOn).toggleStyle(.switch).labelsHidden().onChange(of: agentsOn) { _, on in model.agents.open(on) }
                }
                if tool.status == .ready {
                    box("Descargador de YouTube", "arrow.down.circle.fill",
                        tool.lastError ?? "yt-dlp \(tool.version ?? "")\(tool.updateAvailable ? " · hay una nueva: \(tool.latest ?? "")" : "")") {
                        if checking { ProgressView().controlSize(.small) }
                        Button("Buscar actualización") { Task { checking = true; await tool.checkForUpdate(force: true); checking = false } }
                            .disabled(checking)
                        if tool.updateAvailable { Button("Actualizar") { Task { await tool.install() } }.buttonStyle(.borderedProminent) }
                    }
                } else { InstallCard() }
                box("JavaScript para YouTube", "curlybraces",
                    DownloadTool.javaScriptRuntime().map { "Encontrado: \($0)" } ?? "Falta Node o Deno. Sin uno de los dos, YouTube puede no dar los vídeos.") { EmptyView() }
            }
        }
    }

    private func box(_ title: String, _ symbol: String, _ text: String, @ViewBuilder _ actions: () -> some View) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Theme.gradient).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            actions()
        }
        .padding(16)
        .glass(18)
    }
}
