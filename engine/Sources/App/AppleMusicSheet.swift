import SwiftUI
import UniformTypeIdentifiers

/// Pantalla dentro de la ventana principal: se mira cada una en el YouTube de la app y se baja una a una.
/// Busca en YouTube Music lo que hay en la app Música y baja en audio lo que se marque.
@MainActor
final class AppleMusicImport: ObservableObject {
    /// Uno para toda la app: al cerrar la ventana para escuchar una, lo encontrado sigue ahí.
    static let shared = AppleMusicImport()
    struct Row: Identifiable {
        var id = UUID()
        let song: AppleMusic.Song
        var have = false, verdict: AppleMusic.Verdict?
        /// «Parece que ya la tienes»: la que se le parece.
        var similar: String?
        /// El vídeo elegido para bajar; nil, no se baja.
        var pick: String?
        /// Ya mandada a Descargar desde su propio botón.
        var sent = false
        /// No se ha podido buscar (sin red): sigue sin buscar.
        var failed = false
    }
    @Published var export: AppleMusic.Export?
    @Published var fileName = ""
    /// -1: toda la biblioteca; si no, el número de la lista.
    @Published var source = -1
    @Published var rows: [Row] = []
    @Published var searching = false
    @Published var problem: String?
    /// La barrita de la izquierda, quitada a mano con su X. Vuelve con la próxima búsqueda.
    @Published var hidden = false
    private var stop = false

    /// Las que aún esperan algo de ti: encontradas sin mandar a Descargar, o sin poder buscar.
    var waiting: Int {
        rows.filter { row in
            guard !row.have, !row.sent else { return false }
            if row.failed { return true }
            switch row.verdict { case .sure, .doubtful: return true; default: return false }
        }.count
    }

    var songs: [AppleMusic.Song] {
        guard let export else { return [] }
        return source >= 0 && source < export.playlists.count ? export.playlists[source].songs : export.songs
    }

    func open(_ url: URL) {
        // Lo que se estuviera buscando del archivo anterior se para.
        do { export = try AppleMusic.read(try Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent); stop = true; fileName = url.lastPathComponent; source = -1; rows = []; problem = nil }
        catch { problem = error.localizedDescription }
    }

    func search(library: Library, downloader: Downloader, tool: URL) async {
        loadFound(library)
        var seen = Set<AppleMusic.Song>()
        let music = library.music, videos = Set(library.tracks.compactMap(\.youtube))
        // Al buscar otra vez, las ya mandadas a Descargar siguen marcadas (y con el mismo id, por si se está mirando en YouTube).
        let before = Dictionary(rows.map { ($0.song, $0) }, uniquingKeysWith: { a, _ in a })
        rows = songs.filter { seen.insert($0).inserted }.map { song in
            let have = AppleMusic.have(song, in: music)
            // Sin aviso de «parece que ya la tienes»: las repetidas ya se juntan solas en «Repetidas».
            var row = Row(song: song, have: have)
            if let old = before[song] { row.id = old.id; row.sent = old.sent; row.pick = old.pick }
            // Lo ya buscado antes (si se paró a medias) no se vuelve a buscar.
            if !have, let v = found[song] { apply(v, to: &row, videos: videos) }
            return row
        }
        searching = true; stop = false; problem = nil; hidden = false
        defer { searching = false }
        let todo = rows.indices.filter { !rows[$0].have && rows[$0].verdict == nil }
        var failed = 0
        // De una en una y con una pausa entre canciones, para no forzar a YouTube.
        for (n, i) in todo.enumerated() {
            if n > 0 { await pause() }
            if stop { break }
            // Si YouTube ha frenado (aquí o en una descarga), no se le pregunta más.
            if let until = downloader.pausedUntil, until > Date() { braked(todo[n...], until); break }
            let song = rows[i].song
            let answer = await Self.find(song, tool: tool)
            guard i < rows.count, rows[i].song == song else { break }
            switch answer {
            case .found(let list):
                let v = AppleMusic.judge(song, list)
                found[song] = v
                saveFound(library)
                apply(v, to: &rows[i], videos: videos)
            case .blocked:
                downloader.brake()
                braked(todo[n...], downloader.pausedUntil ?? Date())
                return
            case .failed:
                // Si la búsqueda falla (sin red), no se apunta: se queda sin buscar y «Buscar otra vez» la reintenta.
                rows[i].failed = true; failed += 1
                problem = "Sin conexión con YouTube Music: \(failed == 1 ? "una no se ha" : "\(failed) no se han") podido buscar. Pulsa «Buscar otra vez»."
            }
        }
    }
    /// Segundos entre una canción y la siguiente.
    var rest = 8.0
    /// En tramos cortos, para que «Parar» no tarde.
    private func pause() async {
        let end = Date().addingTimeInterval(rest)
        while !stop, Date() < end { try? await Task.sleep(nanoseconds: UInt64(min(0.25, max(0.01, end.timeIntervalSinceNow)) * 1_000_000_000)) }
    }
    private func braked(_ left: ArraySlice<Int>, _ until: Date) {
        for i in left where i < rows.count { rows[i].failed = true }
        problem = "YouTube pide bajar el ritmo, así que he parado la búsqueda. Lo encontrado está guardado. Pulsa «Buscar otra vez» a partir de las \(until.formatted(date: .omitted, time: .shortened))."
    }

    private enum Answer: Sendable { case found([AppleMusic.Candidate]), blocked, failed }
    /// Una canción en YouTube Music. Si falla la red, un reintento tras una pausa; si YouTube frena, ninguno.
    nonisolated private static func find(_ song: AppleMusic.Song, tool: URL) async -> Answer {
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            do {
                return .found(try await AppleMusic.search(song, tool: tool) { p, a in
                    let r = try await CommandRunner().run(p, a)
                    guard r.status == 0 else {
                        if DownloadProblem.from(r.errors) == .blocked { throw Blocked() }
                        throw MediaFinisher.Failure(r.errors)
                    }
                    return Data(r.output.utf8)
                })
            } catch is Blocked { return .blocked } catch {}
        }
        return .failed
    }
    private struct Blocked: Error {}

    // MARK: Lo ya encontrado, guardado con la biblioteca

    private var foundIn: URL?
    private func loadFound(_ library: Library) {
        guard let file = library.dataFile("apple-music.json"), file != foundIn else { return }
        foundIn = file
        guard let data = try? Data(contentsOf: file), let old = try? JSONDecoder().decode([AppleMusic.Found].self, from: data) else { return }
        for f in old where found[f.song] == nil { found[f.song] = f.verdict }
    }
    /// Las «No encontrada» no se guardan: otro día pueden estar.
    private func saveFound(_ library: Library) {
        guard let file = library.dataFile("apple-music.json") else { return }
        let all = found.filter { $0.value != .missing }.map { AppleMusic.Found(song: $0.key, verdict: $0.value) }
        try? Library.write(all.sorted { ($0.song.artist, $0.song.name) < ($1.song.artist, $1.song.name) }, to: file)
    }

    func cancel() { stop = true }
    /// ¿Se puede bajar? En una dudosa, solo si ha elegido una («Ninguna»: nada que bajar).
    func canSend(_ row: Row) -> Bool {
        if case .doubtful = row.verdict { return row.pick != nil }
        return true
    }
    func canSend(_ row: UUID) -> Bool { rows.first { $0.id == row }.map(canSend) ?? false }
    /// Lo encontrado de cada canción, para no buscarla dos veces.
    private var found: [AppleMusic.Song: AppleMusic.Verdict] = [:]
    private func apply(_ v: AppleMusic.Verdict, to row: inout Row, videos: Set<String>) {
        row.verdict = v
        if case .sure(let c) = v {
            if videos.contains(c.id) { row.have = true; row.pick = nil }
            // Si se parece a una que ya tienes, la decide él.
            else { row.pick = row.similar == nil ? c.id : nil }
        }
    }

    /// La que se está mirando en YouTube: desde allí se baja o se vuelve a la lista.
    struct Checking: Equatable { let row: UUID, video: String, name: String }
    @Published var checking: Checking?
    /// Solo esa, en audio, a la cola de Descargar.
    func send(_ row: UUID, _ video: String, to downloader: Downloader) {
        downloader.add(YouTubeLink.page(video), mode: .audio)
        if let i = rows.firstIndex(where: { $0.id == row }) { rows[i].sent = true }
    }
    func isSent(_ row: UUID) -> Bool { rows.first { $0.id == row }?.sent ?? false }

    var chosen: [String] { rows.filter { !$0.sent }.compactMap(\.pick) }
    var done: Int { rows.filter { $0.have || $0.verdict != nil }.count }
}

struct AppleMusicSheet: View {
    @ObservedObject private var work = AppleMusicImport.shared
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var downloader: Downloader
    @EnvironmentObject private var tool: DownloadTool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Traer de Apple Music", subtitle: work.fileName.isEmpty ? nil : work.fileName) {
                Button { model.screen = .download } label: { Label("Volver a Descargar", systemImage: "chevron.left") }
            }
            if let export = work.export {
                HStack {
                    Picker("Qué traer", selection: $work.source) {
                        Text("Toda la biblioteca (\(export.songs.count))").tag(-1)
                        if !export.playlists.isEmpty { Divider() }
                        ForEach(export.playlists.indices, id: \.self) { i in Text("\(export.playlists[i].name) (\(export.playlists[i].songs.count))").tag(i) }
                    }
                    .disabled(work.searching).frame(maxWidth: 360)
                    Spacer()
                    if work.searching { Button("Parar") { work.cancel() } } else {
                        Button(work.rows.isEmpty ? "Buscar en YouTube Music" : "Buscar otra vez") { Task { await work.search(library: library, downloader: downloader, tool: tool.binary) } }
                            .buttonStyle(.borderedProminent).disabled(tool.status != .ready || work.songs.isEmpty)
                    }
                }
                if work.rows.isEmpty {
                    Text("Busca en YouTube Music la canción oficial, no vídeos: solo marca las que tienen el mismo artista, nombre y duración. Tributos, versiones y directos nunca se marcan solos. Sin usar tu cuenta: va despacio, cerca de medio minuto por canción, para que YouTube no frene: \(work.songs.count) pueden tardar unos \(max(1, work.songs.count / 2)) minutos. Puedes parar cuando quieras y seguir otro día: lo encontrado se guarda.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    if work.searching { ProgressView(value: Double(work.done), total: Double(max(work.rows.count, 1))) { Text("Buscando \(work.done) de \(work.rows.count)…").font(.callout) } }
                    if !summary.isEmpty { Text(summary).font(.callout).foregroundStyle(.secondary) }
                    ScrollView { LazyVStack(alignment: .leading, spacing: 0) { ForEach($work.rows) { RowView(row: $0, listen: listen, download: download) } }.padding(8) }
                        .frame(maxHeight: .infinity).glass(18)
                }
            } else { start; Spacer() }
            if let p = work.problem { Text(p).foregroundStyle(.orange) }
        }
        .padding(.bottom, 14)
        .onDrop(of: [.fileURL], isTargeted: nil) { items in
            _ = items.first?.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in work.open(url) } } }
            return true
        }
    }

    /// Abre esa canción en el YouTube de AlvidiPlay, con una barra para bajarla o volver aquí.
    private func listen(_ row: Binding<AppleMusicImport.Row>, _ id: String) {
        guard let url = URL(string: YouTubeLink.song(id)) else { return }
        model.openYouTube(url)
        work.checking = .init(row: row.wrappedValue.id, video: id, name: [row.wrappedValue.song.name, row.wrappedValue.song.artist].filter { !$0.isEmpty }.joined(separator: " — "))
    }

    private func download(_ row: Binding<AppleMusicImport.Row>, _ id: String) { work.send(row.wrappedValue.id, id, to: downloader) }

    private var summary: String {
        let have = work.rows.filter(\.have).count
        let doubtful = work.rows.filter { if case .doubtful = $0.verdict { return true } else { return false } }.count
        let missing = work.rows.filter { $0.verdict == .missing }.count
        let similar = work.rows.filter { !$0.have && $0.similar != nil }.count
        return [work.rows.filter(\.sent).count > 0 ? "\(work.rows.filter(\.sent).count) mandadas a descargas" : nil, have > 0 ? "\(have) ya las tienes" : nil, similar > 0 ? "\(similar) se parecen a otras tuyas" : nil, doubtful > 0 ? "\(doubtful) dudosas: elige tú" : nil, missing > 0 ? "\(missing) sin encontrar" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("AlvidiPlay no entra en la app Música: lee una copia que exportas tú. No hace falta ningún permiso.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Label("En Música: Archivo › Biblioteca › Exportar biblioteca…", systemImage: "1.circle.fill")
            Label("Para una sola lista: elígela y Archivo › Biblioteca › Exportar lista…, en «Texto Unicode» o XML.", systemImage: "2.circle.fill")
            Label("Elige aquí ese archivo, o arrástralo a esta ventana.", systemImage: "3.circle.fill")
            Button("Elegir el archivo…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.xml, .propertyList, .plainText]
                if panel.runModal() == .OK, let url = panel.url { work.open(url) }
            }.buttonStyle(.borderedProminent).padding(.top, 4)
        }
    }

    private struct RowView: View {
        @Binding var row: AppleMusicImport.Row
        let listen: (Binding<AppleMusicImport.Row>, String) -> Void
        let download: (Binding<AppleMusicImport.Row>, String) -> Void
        var body: some View {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        if let similar = row.similar, !row.have {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                                .help("Parece que ya la tienes: «\(similar)»").accessibilityLabel("Parece que ya la tienes")
                        }
                        Text(row.song.name).lineLimit(1)
                    }
                    Text(row.similar.map { row.have ? row.song.artist : "Parece que ya la tienes: \($0)" } ?? row.song.artist).font(.caption).foregroundStyle(row.similar != nil && !row.have ? .orange : .secondary).lineLimit(1)
                }
                Spacer()
                status
                if let id = row.pick ?? first, !row.have {
                    Button { listen($row, id) } label: { Label("YouTube", systemImage: "play.rectangle") }
                        .help("Ábrela en YouTube para comprobar que es la buena")
                    if row.sent {
                        Label("En descargas", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                    } else if AppleMusicImport.shared.canSend(row) {
                        // En una dudosa se baja solo la elegida; con «Ninguna», nada.
                        Button { download($row, id) } label: { Label("Descargar", systemImage: "arrow.down.circle") }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
        }
        private var first: String? {
            switch row.verdict { case .sure(let c): c.id; case .doubtful(let all): all.first?.id; default: nil }
        }
        @ViewBuilder private var status: some View {
            if row.have { Text("Ya la tienes").font(.callout).foregroundStyle(.secondary) } else {
                switch row.verdict {
                case nil: if row.failed { Text("Sin buscar").font(.callout).foregroundStyle(.orange).help("Todavía no se ha podido buscar en YouTube Music") } else { ProgressView().controlSize(.small) }
                case .missing: Text("No encontrada").font(.callout).foregroundStyle(.secondary)
                case .sure(let c): Text(Self.text(c)).font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 460, alignment: .trailing)
                        .help("Canción oficial en YouTube Music: mismo artista, mismo nombre y misma duración")
                case .doubtful(let all):
                    Picker("Cuál", selection: $row.pick) {
                        Text("Ninguna").tag(String?.none)
                        ForEach(all, id: \.id) { Text(Self.text($0)).tag(String?.some($0.id)) }
                    }.labelsHidden().frame(maxWidth: 460).disabled(row.sent)
                }
            }
        }
        static func text(_ c: AppleMusic.Candidate) -> String {
            let time = c.seconds.map { String(format: " · %d:%02d", Int($0) / 60, Int($0) % 60) } ?? ""
            return "\(c.title) — \(c.artist)\(c.album.isEmpty ? "" : " · " + c.album)\(time)"
        }
    }
}


/// Encima del YouTube de la app, mientras se comprueba una canción de Apple Music.
struct AppleMusicCheckBar: View {
    @ObservedObject private var work = AppleMusicImport.shared
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var downloader: Downloader
    var body: some View {
        if let c = work.checking {
            HStack(spacing: 10) {
                Image(systemName: "music.note.house").foregroundStyle(.secondary)
                Text("Comprobando «\(c.name)»").lineLimit(1)
                Spacer()
                if work.isSent(c.row) {
                    Label("En descargas", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if !work.canSend(c.row) {
                    // Dudosa con «Ninguna» elegida: se escucha, pero para bajarla hay que elegirla en la lista.
                    Text("Elige cuál en la lista para bajarla").font(.callout).foregroundStyle(.secondary)
                } else {
                    Button { work.send(c.row, c.video, to: downloader) } label: { Label("Descargar esta", systemImage: "arrow.down.circle") }
                        .buttonStyle(.borderedProminent)
                }
                Button { work.checking = nil; model.screen = .appleMusic } label: { Label("Volver a la lista", systemImage: "chevron.left") }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.primary.opacity(0.06))
        }
    }
}

/// En la barra de la izquierda mientras se busca: se puede seguir usando el programa.
struct AppleMusicProgress: View {
    @ObservedObject private var work = AppleMusicImport.shared
    @EnvironmentObject private var model: AppModel
    var body: some View {
        // Mientras busca y después, mientras quede algo por revisar. Al acabar se va sola; la X la quita antes.
        let waiting = work.waiting
        if !work.hidden, work.searching || waiting > 0, model.screen != .appleMusic {
            HStack(spacing: 4) {
                Button { model.search = ""; model.screen = .appleMusic } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "music.note.house").foregroundStyle(.secondary)
                            Text("Apple Music").lineLimit(1)
                            Spacer(minLength: 4)
                            Text(work.searching ? "\(work.done) de \(work.rows.count)" : "\(waiting) por revisar").monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        }
                        .font(.callout)
                        if work.searching { ProgressView(value: Double(work.done), total: Double(max(work.rows.count, 1))).controlSize(.small) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(work.searching ? "Buscando en YouTube Music. Púlsalo para ver la lista" : "Quedan canciones por revisar. Púlsalo para ver la lista")
                IconButton(symbol: "xmark", label: "Quitar de aquí", size: 10) { work.hidden = true }
                    .help("Quitar de aquí. Lo encontrado sigue en Descargar › Apple Music")
            }
            .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 7)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

/// En Descargar: si ya hay algo de Apple Music en marcha, lo dice y lleva a esa lista en vez de empezar otra.
struct AppleMusicButton: View {
    @ObservedObject private var work = AppleMusicImport.shared
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Button { model.screen = .appleMusic } label: {
            if work.searching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Apple Music en proceso · \(work.done) de \(work.rows.count)").monospacedDigit()
                }
            } else if !work.rows.isEmpty {
                Label("Seguir con Apple Music (\(work.rows.count))", systemImage: "music.note.house")
            } else {
                Label("Traer de Apple Music…", systemImage: "music.note.house")
            }
        }
        .help(work.rows.isEmpty ? "Busca en YouTube Music lo que tienes en la app Música" : "Vuelve a la lista que estás trayendo")
    }
}
