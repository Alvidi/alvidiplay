import SwiftUI
import UniformTypeIdentifiers

/// Busca en YouTube Music lo que hay en la app Música y baja en audio lo que se marque.
@MainActor
final class AppleMusicImport: ObservableObject {
    struct Row: Identifiable {
        let id = UUID()
        let song: AppleMusic.Song
        var have = false, verdict: AppleMusic.Verdict?
        /// El vídeo elegido para bajar; nil, no se baja.
        var pick: String?
    }
    @Published var export: AppleMusic.Export?
    @Published var fileName = ""
    /// -1: toda la biblioteca; si no, el número de la lista.
    @Published var source = -1
    @Published var rows: [Row] = []
    @Published private(set) var searching = false
    @Published var problem: String?
    private var stop = false

    var songs: [AppleMusic.Song] {
        guard let export else { return [] }
        return source >= 0 && source < export.playlists.count ? export.playlists[source].songs : export.songs
    }

    func open(_ url: URL) {
        do { export = try AppleMusic.read(try Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent); fileName = url.lastPathComponent; source = -1; rows = []; problem = nil }
        catch { problem = error.localizedDescription }
    }

    func search(library: Library, tool: URL) async {
        var seen = Set<AppleMusic.Song>()
        rows = songs.filter { seen.insert($0).inserted }.map { Row(song: $0, have: AppleMusic.have($0, in: library.music)) }
        searching = true; stop = false
        defer { searching = false }
        let todo = rows.indices.filter { !rows[$0].have }
        // De dos en dos: más rápido y sin agobiar a YouTube.
        for start in stride(from: 0, to: todo.count, by: 2) {
            if stop { break }
            let batch = todo[start..<min(start + 2, todo.count)].map { ($0, rows[$0].song) }
            let results = await withTaskGroup(of: (Int, AppleMusic.Song, [AppleMusic.Candidate]).self) { group in
                for (i, song) in batch {
                    group.addTask { (i, song, (try? await AppleMusic.search(song, tool: tool) { p, a in Data(try await CommandRunner().run(p, a).output.utf8) }) ?? []) }
                }
                var all: [(Int, AppleMusic.Song, [AppleMusic.Candidate])] = []
                for await r in group { all.append(r) }
                return all
            }
            for (i, song, found) in results where i < rows.count && rows[i].song == song {
                let v = AppleMusic.judge(song, found)
                rows[i].verdict = v
                if case .sure(let c) = v { rows[i].pick = c.id }
            }
        }
    }
    func cancel() { stop = true }

    var chosen: [String] { rows.compactMap(\.pick) }
    var done: Int { rows.filter { $0.have || $0.verdict != nil }.count }
}

struct AppleMusicSheet: View {
    @StateObject private var work = AppleMusicImport()
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var downloader: Downloader
    @EnvironmentObject private var tool: DownloadTool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Traer de Apple Music").font(.title2.bold())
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
                        Button(work.rows.isEmpty ? "Buscar en YouTube Music" : "Buscar otra vez") { Task { await work.search(library: library, tool: tool.binary) } }
                            .buttonStyle(.borderedProminent).disabled(tool.status != .ready || work.songs.isEmpty)
                    }
                }
                if work.rows.isEmpty {
                    Text("Se busca cada canción sin usar tu cuenta: unos 5 segundos por canción, así que \(work.songs.count) tardan unos \(max(1, work.songs.count * 5 / 60)) minutos. Puedes parar cuando quieras.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    if work.searching { ProgressView(value: Double(work.done), total: Double(max(work.rows.count, 1))) { Text("Buscando \(work.done) de \(work.rows.count)…").font(.callout) } }
                    ScrollView { LazyVStack(alignment: .leading, spacing: 0) { ForEach($work.rows) { RowView(row: $0) } } }
                        .frame(minHeight: 260, maxHeight: 420)
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                }
            } else { start }
            if let p = work.problem { Text(p).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cerrar", role: .cancel) { work.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                if !work.chosen.isEmpty {
                    Button("Bajar \(work.chosen.count) en audio") {
                        downloader.add(work.chosen.map(YouTubeLink.page).joined(separator: "\n"), mode: .audio)
                        work.cancel(); dismiss()
                    }.keyboardShortcut(.defaultAction).disabled(work.searching)
                }
            }
        }
        .padding(24).frame(width: 640)
        .onDrop(of: [.fileURL], isTargeted: nil) { items in
            _ = items.first?.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in work.open(url) } } }
            return true
        }
    }

    private var summary: String {
        let have = work.rows.filter(\.have).count
        let doubtful = work.rows.filter { if case .doubtful = $0.verdict { return true } else { return false } }.count
        let missing = work.rows.filter { $0.verdict == .missing }.count
        return ["\(work.chosen.count) marcadas", have > 0 ? "\(have) ya las tienes" : nil, doubtful > 0 ? "\(doubtful) dudosas: elige tú" : nil, missing > 0 ? "\(missing) sin encontrar" : nil]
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
        var body: some View {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(get: { row.pick != nil }, set: { on in row.pick = on ? first : nil })).labelsHidden().disabled(first == nil || row.have)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.song.name).lineLimit(1)
                    Text(row.song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                status
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
        }
        private var first: String? {
            switch row.verdict { case .sure(let c): c.id; case .doubtful(let all): all.first?.id; default: nil }
        }
        @ViewBuilder private var status: some View {
            if row.have { Text("Ya la tienes").font(.callout).foregroundStyle(.secondary) } else {
                switch row.verdict {
                case nil: ProgressView().controlSize(.small)
                case .missing: Text("No encontrada").font(.callout).foregroundStyle(.secondary)
                case .sure(let c): Text(Self.text(c)).font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 260, alignment: .trailing)
                case .doubtful(let all):
                    Picker("Cuál", selection: $row.pick) {
                        Text("Ninguna").tag(String?.none)
                        ForEach(all, id: \.id) { Text(Self.text($0)).tag(String?.some($0.id)) }
                    }.labelsHidden().frame(maxWidth: 280)
                }
            }
        }
        static func text(_ c: AppleMusic.Candidate) -> String {
            let time = c.seconds.map { String(format: " · %d:%02d", Int($0) / 60, Int($0) % 60) } ?? ""
            return "\(c.title) — \(c.artist)\(time)"
        }
    }
}
