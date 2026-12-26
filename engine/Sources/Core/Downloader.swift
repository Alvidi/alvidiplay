#if os(macOS)
import Combine
import Foundation
import VideoToolbox

/// Por qué ha fallado una descarga, en palabras que sirvan de algo.
enum DownloadProblem: Equatable, Sendable, Codable {
    case youtubeChanged, blocked, unavailable, network, needsJavaScript, other(String)

    static func from(_ log: String) -> DownloadProblem {
        let t = log.lowercased()
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        // Lo más concreto primero: un vídeo privado también puede soltar avisos genéricos.
        if has("private video", "video unavailable", "video is unavailable", "video is not available", "has been removed", "members-only", "join this channel",
               "not available in your country", "account has been terminated", "this live event will begin", "premieres in", "confirm your age") { return .unavailable }
        if has("confirm you’re not a bot", "confirm you're not a bot", "http error 429", "too many requests") { return .blocked }
        if has("getaddrinfo", "nodename nor servname", "network is unreachable", "timed out", "connection refused", "connection reset",
               "failed to resolve", "internet connection") { return .network }
        if has("no supported javascript runtime") { return .needsJavaScript }
        if has("nsig", "signature extraction", "unable to extract", "http error 403", "requested format is not available",
               "only images are available", "please report this issue", "failed to extract", "challenge solving failed", "no video formats found") { return .youtubeChanged }
        let last = log.split(separator: "\n").last { $0.hasPrefix("ERROR") } ?? "Error desconocido"
        return .other(String(last.prefix(240)))
    }

    var text: String {
        switch self {
        case .youtubeChanged: "YouTube ha cambiado algo y el descargador ya no lo entiende."
        case .blocked: "YouTube sigue frenando las descargas. Prueba dentro de unas horas."
        case .unavailable: "Este vídeo es privado, está borrado, pide una cuenta o no se puede ver desde aquí."
        case .network: "No hay conexión con YouTube."
        case .needsJavaScript: "Falta Node o Deno en el Mac; YouTube lo necesita para dar los vídeos."
        case .other(let t): t
        }
    }
}

struct DownloadJob: Identifiable, Codable {
    enum State: Equatable, Codable { case waiting, downloading, finishing, done, failed(DownloadProblem), cancelled }
    var id = UUID()
    var video: String
    var mode: DownloadMode
    /// Tope de resolución (2160 es 4K). Las descargas antiguas no lo llevan.
    var quality: Int?
    var date = Date()
    var title: String
    var progress: Double = 0
    /// Segundos que tarda la barra en llegar a `progress`, para que avance suave.
    var pace: Double = 0.4
    /// Qué está haciendo, en palabras.
    var step = ""
    var state: State = .waiting
    var log = ""
    /// Lo que cuenta YouTube, el archivo que ha quedado y si ya está ordenado (para proponer nombre, artista y grupo).
    var source: Guess.Source?
    var file: String?
    var tidied: Bool?
    var active: Bool { state == .waiting || state == .downloading || state == .finishing }
}

@MainActor
final class Downloader: ObservableObject {
    @Published private(set) var jobs: [DownloadJob] = []
    /// Se enciende cuando el fallo huele a cambio de YouTube; lo apaga actualizar o una descarga que sale bien.
    @Published private(set) var youtubeChanged = false

    /// Si YouTube frena las descargas, la cola espera hasta esta hora y sigue sola.
    @Published private(set) var pausedUntil: Date?

    /// Segundos entre una descarga y la siguiente: más cuando ya van varias seguidas, y más aún si son muchas.
    var rest = 5.0, midRest = 20.0, longRest = 60.0
    /// Pausa después de `streak` descargas seguidas.
    func pause(after streak: Int) -> Double { streak >= 10 ? longRest : streak >= 3 ? midRest : rest }
    /// Cuánto esperar cada vez que YouTube frena; tras la última, la descarga se da por fallida.
    var cooldowns: [Double] = [15 * 60, 30 * 60, 60 * 60]
    private var strikes = 0
    private var streak = 0
    private var lastEnd = Date.distantPast
    private var alarm: Task<Void, Never>?

    let tool: DownloadTool
    private let library: Library
    private var runner: CommandRunner?
    private var working = false
    private var loadedRoot: URL?
    private var waits: [AnyCancellable] = []

    init(library: Library, tool: DownloadTool) {
        self.library = library
        self.tool = tool
        // Lo que se pegó antes de tener el descargador (o la carpeta) listo arranca en cuanto lo está.
        waits = [tool.$status.map { _ in () }.eraseToAnyPublisher(), library.$root.map { _ in () }.eraseToAnyPublisher()]
            .map { $0.receive(on: DispatchQueue.main).sink { [weak self] in MainActor.assumeIsolated { self?.loadHistory(); self?.pump() } } }
        loadHistory()
        // Editar lo bajado, desde donde sea, es ordenarlo.
        library.edited.append { [weak self] old, new in
            guard let self, self.jobs.contains(where: { $0.file == old }) else { return }
            for i in self.jobs.indices where self.jobs[i].file == old { self.jobs[i].file = new; self.jobs[i].tidied = true }
            self.saveHistory()
        }
    }

    /// Lo bajado que se podría ordenar mejor, con la propuesta.
    struct Proposal: Identifiable { let job: UUID, track: Track, tags: TagEditor.Tags; var id: UUID { job } }
    var proposals: [Proposal] {
        let waiting = jobs.filter { $0.state == .done && $0.tidied != true && $0.file != nil && $0.source != nil }
        guard !waiting.isEmpty else { return [] }
        let byID = Dictionary(library.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return waiting.compactMap { job in
            guard let track = byID[job.file!] else { return nil }
            var tags = Guess.tags(job.source!, among: library.tracks.filter { $0.id != track.id })
            // El grupo ya no se usa: se queda lo que traiga el archivo.
            tags.album = track.album
            // También las que ya vienen bien de YouTube Music: así se repasan todas las bajadas.
            return Proposal(job: job.id, track: track, tags: tags)
        }
    }
    /// «Déjalo como está».
    func settle(_ id: UUID) { update(id) { $0.tidied = true }; saveHistory() }

    @discardableResult
    func add(_ text: String, mode: DownloadMode, quality: Int = 1080) -> Int {
        loadHistory()
        let ids = YouTubeLink.ids(in: text)
        // La lista va de la más nueva a la más vieja y la cola empieza por abajo: así bajan en el orden en que se pegan.
        jobs.insert(contentsOf: ids.reversed().map { DownloadJob(video: $0, mode: mode, quality: mode == .audio ? nil : quality, title: "youtu.be/\($0)") }, at: 0)
        saveHistory()
        pump()
        return ids.count
    }

    func retry(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }), !job.active else { return }
        jobs.removeAll { $0.id == id }
        var again = DownloadJob(video: job.video, mode: job.mode, quality: job.quality, title: job.title)
        again.progress = 0
        jobs.insert(again, at: 0)
        pump()
    }

    func cancel(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        let running = jobs[i].state == .downloading
        guard jobs[i].state == .waiting || running else { return }
        jobs[i].state = .cancelled
        if running { runner?.cancel() }
        saveHistory()
    }

    /// YouTube ha frenado otra consulta de la app (buscar lo de Apple Music): las descargas también esperan.
    func brake() {
        let until = max(pausedUntil ?? .distantPast, Date().addingTimeInterval(cooldowns[min(strikes, cooldowns.count - 1)]))
        pausedUntil = until
        wake(at: until)
    }

    /// «Probar ya», sin esperar a que pase el tiempo.
    func resumeNow() { pausedUntil = nil; lastEnd = .distantPast; pump() }

    func clearFinished() { jobs.removeAll { !$0.active }; saveHistory() }

    /// Actualiza el descargador y repite lo que falló por culpa del cambio.
    func updateAndRetry() async {
        await tool.install()
        guard tool.lastError == nil else { return }
        youtubeChanged = false
        for job in jobs where job.state == .failed(.youtubeChanged) { retry(job.id) }
    }

    /// Texto para pegárselo a un asistente cuando actualizar no basta.
    var report: String {
        let failed = jobs.filter { if case .failed = $0.state { return true } else { return false } }
        return """
        AlvidiPlay no consigue descargar de YouTube.
        yt-dlp instalado: \(tool.version ?? "?") · última versión: \(tool.latest ?? "?")
        JavaScript: \(DownloadTool.javaScriptRuntime() ?? "no encontrado")
        Código: engine/Sources/Core/Downloader.swift

        """ + failed.prefix(3).map {
            "— \(YouTubeLink.page($0.video)) (\($0.mode.label))\n\(String($0.log.suffix(1500)))"
        }.joined(separator: "\n")
    }

    // MARK: Historial

    private func loadHistory() {
        guard library.ready, let root = library.root, root != loadedRoot else { return }
        loadedRoot = root
        jobs.removeAll { !$0.active }
        guard let file = library.dataFile("descargas.json"), let data = try? Data(contentsOf: file),
              let old = try? JSONDecoder().decode([DownloadJob].self, from: data) else { return }
        // Lo que quedó a medias al cerrar la app vuelve a la cola.
        jobs += old.map { job in
            guard job.active else { return job }
            var again = job
            again.state = .waiting; again.progress = 0; again.step = ""
            return again
        }
    }

    private func saveHistory() {
        guard let file = library.dataFile("descargas.json") else { return }
        try? Library.write(jobs.filter(\.active) + jobs.filter { !$0.active }.prefix(200), to: file)
    }

    // MARK: Por dentro

    private func pump() {
        // Sin nada en cola también se quita el aviso cuando pasa la hora.
        if let until = pausedUntil, until <= Date() { pausedUntil = nil }
        guard !working, tool.status == .ready, library.ready,
              let job = jobs.last(where: { $0.state == .waiting }) else { return }
        // Ritmo tranquilo: una pausa entre descargas, más larga si van muchas seguidas.
        if Date().timeIntervalSince(lastEnd) > 600 { streak = 0 }
        let pause = lastEnd.addingTimeInterval(self.pause(after: streak))
        let next = max(pause, pausedUntil ?? .distantPast)
        if next > Date() { wake(at: next); return }
        alarm?.cancel()
        pausedUntil = nil
        working = true
        Task {
            await perform(job)
            working = false
            runner = nil
            lastEnd = Date()
            streak += 1
            pump()
        }
    }

    private func wake(at date: Date) {
        alarm?.cancel()
        alarm = Task { [weak self] in
            // En tramos cortos: si el Mac se duerme, al despertar no hay que esperar de más.
            while date > Date() {
                try? await Task.sleep(nanoseconds: UInt64(min(max(date.timeIntervalSinceNow, 0.05), 15) * 1_000_000_000))
                if Task.isCancelled { return }
            }
            self?.pump()
        }
    }

    /// Cuándo se enseñó por última vez el progreso de cada descarga.
    private var shown: [UUID: Date] = [:]

    private func update(_ id: UUID, _ change: (inout DownloadJob) -> Void) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { change(&jobs[i]) }
    }

    private func isCancelled(_ id: UUID) -> Bool {
        jobs.first { $0.id == id }.map { $0.state == .cancelled } ?? true
    }

    static let qualities = [(720, "720p"), (1080, "1080p"), (1440, "1440p"), (2160, "4K")]

    /// YouTube solo da H.264 hasta 1080p. Por encima hay AV1, que macOS reproduce si el chip lo trae (M3 y posteriores).
    nonisolated static let readsAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)

    /// Formatos que macOS reproduce sin convertir: H.264 o AV1, con AAC. El primero es el bueno; el segundo, por si no lo hay.
    nonisolated static func formats(_ mode: DownloadMode) -> [String] {
        let video = "bestvideo[vcodec~='^(avc1\(readsAV1 ? "|av01" : ""))'][ext=mp4][protocol^=http]", audio = "bestaudio[ext=m4a][protocol^=http]"
        let whole = "best[ext=mp4][protocol^=http]"
        switch mode {
        case .audio: return [audio, whole]
        case .videoAudio: return [video + "," + audio, whole]
        case .videoOnly: return [video, whole]
        }
    }

    nonisolated static func arguments(video: String, format: String, quality: Int?, folder: URL) -> [String] {
        var a = ["--ignore-config", "--no-quiet", "--no-playlist", "--newline", "--progress", "--encoding", "utf-8", "--fixup", "never",
                 "--no-mtime", "--write-info-json", "--write-thumbnail", "--socket-timeout", "20",
                 "--print", "before_dl:ALVIDI-TITULO|%(title)s",
                 "--progress-template", "download:ALVIDI-AVANCE|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s",
                 "-f", format, "-P", folder.path, "-o", "%(format_id)s.%(ext)s"]
        // La mejor resolución sin pasarse del tope; a igual resolución, H.264, que se ve en cualquier aparato.
        if let quality { a += ["-S", "res:\(quality),fps,vcodec:h264"] }
        if let js = DownloadTool.javaScriptRuntime() { a += ["--js-runtimes", js] }
        return a + ["--", YouTubeLink.page(video)]
    }

    private func perform(_ job: DownloadJob) async {
        // Cancelada justo después de salir de la cola: no se arranca.
        guard let target = library.folder(for: job.mode.kind), !isCancelled(job.id) else { return }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("AlvidiPlay-\(job.id.uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        defer { saveHistory() }
        // Arrancar yt-dlp lleva unos segundos en los que no dice nada: la barra avanza despacio mientras tanto.
        update(job.id) { $0.state = .downloading; $0.step = "Arrancando el descargador…"; $0.progress = 0.3; $0.pace = 7 }
        do {
            var result: CommandRunner.Result?
            for format in Self.formats(job.mode) {
                try? FileManager.default.removeItem(at: temp)
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
                let parts = format.contains(",") ? 2 : 1
                let meter = ProgressMeter(parts: parts)
                let run = CommandRunner()
                runner = run
                result = try await run.run(tool.binary, Self.arguments(video: job.video, format: format, quality: job.mode == .audio ? nil : job.quality ?? 1080, folder: temp)) { [weak self] line in
                    let title = line.hasPrefix("ALVIDI-TITULO|") ? String(line.dropFirst(14)) : nil
                    let news = meter.read(line)
                    guard title != nil || news != nil else { return }
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        // yt-dlp escribe muchas líneas por segundo: la barra se mueve 4 veces por segundo como mucho,
                        // para no repintar la app entera (y frenar YouTube Music) mientras baja.
                        if title == nil, let shown = self.shown[job.id], Date().timeIntervalSince(shown) < 0.25 { return }
                        self.shown[job.id] = Date()
                        self.update(job.id) {
                            if let title { $0.title = title }
                            if let news, $0.state == .downloading, news.progress >= $0.progress {
                                $0.progress = news.progress; $0.step = news.step; $0.pace = 0.4
                            }
                        }
                    }
                }
                if isCancelled(job.id) { return }
                update(job.id) { $0.log += result!.errors }
                if result!.status == 0 { break }
                guard result!.errors.lowercased().contains("requested format is not available") else { break }
            }
            guard let result, result.status == 0 else { return await fail(job.id, .from(result?.errors ?? "")) }

            update(job.id) { $0.state = .finishing; $0.progress = 1; $0.step = "Guardando…" }
            let files = try FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
            let media = files.filter { Track.kind(forExtension: $0.pathExtension) != nil }
            guard !media.isEmpty else { return await fail(job.id, .other("La descarga ha terminado sin dejar ningún archivo.")) }
            let info = Self.info(files, video: job.video), source = Self.source(files)
            let final = try await MediaFinisher.finish(media, mode: job.mode, info: info, into: target)
            update(job.id) { $0.state = .done; $0.title = info.title; $0.source = source
                $0.file = (job.mode.kind == .music ? Library.musicFolder : Library.videoFolder) + "/" + final.lastPathComponent }
            youtubeChanged = false
            strikes = 0
            library.rescan()
        } catch is CancellationError {
            update(job.id) { $0.state = .cancelled }
        } catch {
            await fail(job.id, .other(error.localizedDescription))
        }
    }

    private func fail(_ id: UUID, _ problem: DownloadProblem) async {
        if problem == .blocked, strikes < cooldowns.count {
            // No es culpa del vídeo: vuelve a la cola y se espera.
            pausedUntil = Date().addingTimeInterval(cooldowns[strikes])
            strikes += 1
            update(id) { $0.state = .waiting; $0.progress = 0; $0.step = "" }
            return
        }
        update(id) { $0.state = .failed(problem) }
        // Las demás de la cola no van detrás de golpe: esperan otra vez.
        if problem == .blocked, jobs.contains(where: { $0.state == .waiting }) { pausedUntil = Date().addingTimeInterval(cooldowns.last ?? 0) }
        if problem == .youtubeChanged {
            youtubeChanged = true
            await tool.checkForUpdate(force: true)
        }
    }

    nonisolated static func source(_ files: [URL]) -> Guess.Source? {
        files.first { $0.lastPathComponent.hasSuffix(".info.json") }.flatMap { try? Data(contentsOf: $0) }.flatMap(source)
    }
    nonisolated static func source(_ json: Data) -> Guess.Source? {
        struct Details: Decodable { let title: String?, track: String?, artist: String?, album: String?, channel: String?, uploader: String?, tags: [String]? }
        guard let d = try? JSONDecoder().decode(Details.self, from: json), let title = d.title else { return nil }
        return .init(title: title, channel: d.channel ?? d.uploader ?? "", track: d.track, artist: d.artist, album: d.album, tags: Array((d.tags ?? []).prefix(40)))
    }

    nonisolated static func info(_ files: [URL], video: String) -> MediaFinisher.Info {
        struct Details: Decodable { let title: String?, track: String?, artist: String?, uploader: String?, channel: String? }
        let json = files.first { $0.lastPathComponent.hasSuffix(".info.json") }
        let d = json.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Details.self, from: $0) }
        var artist = d?.artist ?? d?.uploader ?? d?.channel ?? ""
        if artist.hasSuffix(" - Topic") { artist.removeLast(8) }
        let picture = files.first { ["webp", "jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
        return .init(title: d?.track ?? d?.title ?? video, artist: artist, source: YouTubeLink.page(video),
                     artwork: picture.flatMap { try? Data(contentsOf: $0) }.flatMap { ArtworkStore.jpeg($0) })
    }
}

/// Convierte lo que va diciendo yt-dlp en una barra y una frase. Casi todo el tiempo se va en preparar
/// la descarga, no en bajarla, así que la primera mitad de la barra son esos pasos.
final class ProgressMeter: @unchecked Sendable {
    private let parts: Int
    private var finished = 0
    private var last = 0.0
    init(parts: Int) { self.parts = parts }

    func read(_ line: String) -> (progress: Double, step: String)? {
        if line.hasPrefix("ALVIDI-AVANCE|") { return transfer(line) }
        if line.contains("Extracting URL") { return (0.34, "Buscando el vídeo en YouTube…") }
        if line.contains("player API JSON") { return (0.40, "Hablando con YouTube…") }
        if line.contains("Solving JS") { return (0.45, "Hablando con YouTube…") }
        if line.contains("format(s)") { return (0.50, "Preparando la descarga…") }
        return nil
    }

    private func transfer(_ line: String) -> (Double, String)? {
        let n = line.split(separator: "|", omittingEmptySubsequences: false).dropFirst().map { Double($0) }
        guard n.count >= 3, let got = n[0], let total = n[1] ?? n[2], total > 0 else { return nil }
        let now = min(got / total, 1)
        if now < last - 0.5, finished < parts - 1 { finished += 1 }
        last = now
        func megas(_ b: Double) -> String { String(format: "%.1f", b / 1_000_000).replacingOccurrences(of: ".", with: ",") }
        var step = "Bajando \(parts == 2 ? (finished == 0 ? "el vídeo" : "el sonido") + " · " : "")\(megas(got)) de \(megas(total)) MB"
        if n.count > 3, let speed = n[3], speed > 0 { step += " · \(megas(speed)) MB/s" }
        return (0.5 + 0.45 * (Double(finished) + now) / Double(parts), step)
    }
}
#endif
