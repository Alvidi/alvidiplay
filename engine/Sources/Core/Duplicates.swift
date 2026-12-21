import Combine
import Foundation

/// Canciones que parecen la misma: mismo vídeo de YouTube, o mismo nombre y artista con casi la misma duración.
/// Da igual cómo estén escritas: «ARCANE- Goodbye» sin artista y «Goodbye (Official Video)» de Arcane son la misma.
enum Duplicates {
    struct Group: Identifiable, Equatable {
        let tracks: [Track]
        /// Por qué parecen la misma.
        let reason: String
        var id: String { tracks.map(\.id).sorted().joined(separator: "\n") }
    }

    /// Hasta cuántos segundos de diferencia se consideran la misma duración.
    static let slack: Double = 3

    /// Cómo se apunta que dos no son la misma: sus ids, en orden.
    static func pair(_ a: String, _ b: String) -> String { a < b ? a + "\n" + b : b + "\n" + a }

    /// El nombre sin lo que sobra: «(Official Video)», «[4K]», el « (2)» de las copias…
    static func cleanTitle(_ s: String) -> String {
        Guess.strip(s).replacingOccurrences(of: "\\s*\\(\\d{1,2}\\)$", with: "", options: .regularExpression)
    }

    /// El artista sin «- Topic», «VEVO» ni «Official».
    static func cleanArtist(_ s: String) -> String {
        s.replacingOccurrences(of: "(?i)(\\s*-\\s*topic|vevo|\\s+(official|oficial)( channel)?)$", with: "", options: .regularExpression)
    }

    private static func words(_ s: String) -> Set<String> {
        Set(Groups.plain(s).split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    private struct Key {
        let track: Track, title: String, artist: String, words: Set<String>
        init(_ t: Track) {
            track = t
            let name = cleanTitle(t.title), who = cleanArtist(t.artist)
            title = Groups.key(name); artist = Groups.key(who)
            words = Duplicates.words(name + " " + who)
        }
    }

    /// ¿Son la misma? Devuelve por qué, o nil. Una canción y un vídeo nunca lo son: se bajan los dos a propósito.
    private static func same(_ a: Key, _ b: Key) -> String? {
        guard a.track.kind == b.track.kind else { return nil }
        if let y = a.track.youtube, y == b.track.youtube { return "Del mismo vídeo de YouTube" }
        guard abs(a.track.duration - b.track.duration) <= slack, !a.title.isEmpty, !b.title.isEmpty else { return nil }
        if a.words == b.words || (a.title == b.title && (a.artist == b.artist || a.artist.isEmpty || b.artist.isEmpty)) {
            return "Mismo nombre y duración"
        }
        return nil
    }

    /// Los grupos de sospechosas. `apart` son las parejas de las que el usuario ya dijo que no son la misma.
    static func find(_ tracks: [Track], apart: Set<String> = []) -> [Group] {
        let keys = tracks.map(Key.init)
        // Solo se comparan las que comparten algo: así no hace falta mirar todas con todas.
        var buckets: [String: [Int]] = [:]
        for (i, k) in keys.enumerated() {
            if let y = k.track.youtube { buckets["y" + y, default: []].append(i) }
            if !k.title.isEmpty {
                buckets["t" + k.title, default: []].append(i)
                buckets["w" + k.words.sorted().joined(separator: " "), default: []].append(i)
            }
        }
        var parent = Array(keys.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        var why: [Int: String] = [:]
        for members in buckets.values where members.count > 1 {
            for (n, i) in members.enumerated() {
                for j in members[(n + 1)...] {
                    guard !apart.contains(pair(keys[i].track.id, keys[j].track.id)), let reason = same(keys[i], keys[j]) else { continue }
                    let a = root(i), b = root(j)
                    if a != b { parent[b] = a }
                    // Si alguna pareja es del mismo vídeo, eso es lo que se dice del grupo: es lo más claro.
                    if why[i] == nil || reason.hasPrefix("Del") { why[i] = reason }
                }
            }
        }
        var together: [Int: [Int]] = [:]
        for i in keys.indices { together[root(i), default: []].append(i) }
        return together.values.filter { $0.count > 1 }.map { members in
            let reasons = members.compactMap { why[$0] }
            return Group(tracks: members.map { keys[$0].track }.sorted { ($0.added, $0.id) < ($1.added, $1.id) },
                         reason: reasons.first { $0.hasPrefix("Del") } ?? reasons.first ?? "Mismo nombre y duración")
        }
        .sorted { a, b in
            let c = a.tracks[0].title.localizedStandardCompare(b.tracks[0].title)
            return c == .orderedSame ? a.id < b.id : c == .orderedAscending
        }
    }
}

/// Las repetidas de la biblioteca, al día. Lo que el usuario dice que no son repetidas se guarda junto a su música,
/// en «.alvidiplay/no-repetidas.json», y ya no vuelve a salir.
@MainActor
final class Repeats: ObservableObject {
    @Published private(set) var groups: [Duplicates.Group] = []
    private(set) var apart: Set<String> = []
    private let library: Library
    private var loaded: URL?
    private var watch: [AnyCancellable] = []

    init(library: Library) {
        self.library = library
        load()
        watch.append(library.$root.receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.load() } })
        watch.append(library.$tracks.receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } })
        // Al cambiar de nombre un archivo, lo apuntado sobre él le sigue.
        library.edited.append { [weak self] old, new in
            guard let self, old != new else { return }
            let moved = Set(self.apart.map { p -> String in
                let ids = p.components(separatedBy: "\n").map { $0 == old ? new : $0 }
                return ids.count == 2 ? Duplicates.pair(ids[0], ids[1]) : p
            })
            if moved != self.apart { self.apart = moved; self.save() }
        }
    }

    func load() {
        guard library.ready, let root = library.root, root != loaded else { return }
        loaded = root
        let saved = library.dataFile("no-repetidas.json").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([[String]].self, from: $0) } ?? []
        apart = Set(saved.filter { $0.count == 2 }.map { Duplicates.pair($0[0], $0[1]) })
        refresh()
    }

    func refresh() { groups = Duplicates.find(library.tracks, apart: apart) }

    /// «No son repetidas»: ninguna de ese grupo vuelve a salir con las demás.
    func notRepeated(_ group: Duplicates.Group) {
        load()
        for (n, a) in group.tracks.enumerated() { for b in group.tracks[(n + 1)...] { apart.insert(Duplicates.pair(a.id, b.id)) } }
        save()
        refresh()
    }

    private func save() {
        guard let file = library.dataFile("no-repetidas.json") else { return }
        try? Library.write(apart.sorted().map { $0.components(separatedBy: "\n") }, to: file)
    }
}

/// El listado de toda la biblioteca para abrirlo en Excel o en Numbers.
enum Listing {
    static let columns = ["Canción", "Artista", "Tipo", "Duración", "Listas", "Código de YouTube", "Enlace de YouTube", "Archivo", "Añadida"]

    /// Punto y coma entre columnas, que es lo que espera Excel en español (Numbers lee los dos).
    /// Empieza con la marca UTF-8 (BOM) para que los acentos salgan bien.
    static func csv(_ tracks: [Track], playlists: [Library.Playlist], separator: String = ";", timeZone: TimeZone = .current) -> String {
        var homes: [String: [String]] = [:]
        for p in playlists { for id in Set(p.items) { homes[id, default: []].append(p.name) } }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = timeZone
        day.dateFormat = "yyyy-MM-dd HH:mm"
        let rows = [columns] + tracks.map { t in
            [t.title, t.artist, t.kind == .music ? "música" : "vídeo", clockText(t.duration), (homes[t.id] ?? []).joined(separator: ", "),
             t.youtube ?? "", t.youtube.map(YouTubeLink.page) ?? "", t.url.path, day.string(from: t.added)]
        }
        return "\u{FEFF}" + rows.map { $0.map { field($0, separator) }.joined(separator: separator) }.joined(separator: "\r\n") + "\r\n"
    }

    /// Entre comillas si lleva separador, coma, comillas o saltos de línea; las comillas de dentro, dobles.
    static func field(_ s: String, _ separator: String = ";") -> String {
        guard s.contains(separator) || s.contains(where: { ",;\"\n\r".contains($0) }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
