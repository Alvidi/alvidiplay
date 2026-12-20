import Combine
import Foundation

/// Qué se escucha y cuánto. Se queda en la carpeta del usuario, en «.alvidiplay/escuchas.json»; no sale del Mac.
@MainActor
final class Listening: ObservableObject {
    struct Plays: Codable, Equatable, Sendable { var count: Int, last: Date }
    @Published private(set) var plays: [String: Plays] = [:]
    private let library: Library
    private var loaded: URL?
    private var watch: AnyCancellable?

    init(library: Library) {
        self.library = library
        load()
        watch = library.$root.receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.load() } }
        library.edited.append { [weak self] old, new in
            guard let self, old != new, let p = self.plays.removeValue(forKey: old) else { return }
            self.plays[new] = p; self.save()
        }
    }

    /// Al cambiar de carpeta, sus propias escuchas.
    func load() {
        guard library.ready, let root = library.root, root != loaded else { return }
        loaded = root
        plays = library.dataFile("escuchas.json").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Plays].self, from: $0) } ?? [:]
    }

    func add(_ track: Track, at date: Date = Date()) {
        load()
        plays[track.id] = Plays(count: (plays[track.id]?.count ?? 0) + 1, last: date)
        save()
    }

    private func save() { if let file = library.dataFile("escuchas.json") { try? Library.write(plays, to: file) } }
}

/// Las filas del Inicio y las ideas para descubrir música.
enum Taste {
    static func recent(_ tracks: [Track], _ plays: [String: Listening.Plays]) -> [Track] {
        tracks.filter { plays[$0.id] != nil }.sorted { plays[$0.id]!.last > plays[$1.id]!.last }
    }

    /// Lo más escuchado, a partir de dos veces.
    static func favorites(_ tracks: [Track], _ plays: [String: Listening.Plays]) -> [Track] {
        tracks.filter { plays[$0.id]?.count ?? 0 > 1 }.sorted { (plays[$0.id]!.count, plays[$0.id]!.last) > (plays[$1.id]!.count, plays[$1.id]!.last) }
    }

    struct Idea: Identifiable, Equatable {
        let title: String, text: String, why: String, url: URL, track: Track
        var id: String { url.absoluteString }
    }

    /// Seis puertas a YouTube Music según lo que más gusta: mezclas que parten de una canción, y más de un grupo o de un artista.
    /// `turn` cambia cada día y con «Otras ideas», para que no salgan siempre las mismas.
    static func ideas(_ tracks: [Track], _ plays: [String: Listening.Plays], turn: Int, now: Date = Date()) -> [Idea] {
        // Cada escucha vale la mitad al cabo de un mes. Lo que aún no ha sonado cuenta un poco, más si es nuevo.
        func fresh(_ d: Date) -> Double { pow(0.5, max(0, now.timeIntervalSince(d)) / 86_400 / 30) }
        let score = Dictionary(tracks.map { t in (t.id, (plays[t.id].map { Double($0.count) * fresh($0.last) } ?? 0) + 0.3 * fresh(t.added)) }, uniquingKeysWith: max)
        let ranked = tracks.filter { $0.kind == .music }.sorted { (score[$0.id]!, $1.id) > (score[$1.id]!, $0.id) }

        func names(_ field: (Track) -> String) -> [(name: String, track: Track)] {
            var sum: [String: Double] = [:], first: [String: Track] = [:]
            for t in ranked { let k = Groups.key(field(t)); guard !k.isEmpty else { continue }; sum[k, default: 0] += score[t.id]!; if first[k] == nil { first[k] = t } }
            return sum.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { (field(first[$0.key]!), first[$0.key]!) }
        }
        // Los primeros salen más: se rota solo entre los que más gustan.
        func turned<T>(_ all: [T], _ take: Int) -> [T] {
            let pool = Array(all.prefix(take * 4))
            return pool.isEmpty ? [] : (0..<min(take, pool.count)).map { pool[($0 + turn * take) % pool.count] }
        }
        func count(_ field: (Track) -> String, _ name: String) -> String {
            let n = ranked.filter { Groups.key(field($0)) == Groups.key(name) }.count
            return n == 1 ? "una canción" : "\(n) canciones"
        }
        func why(_ t: Track) -> String {
            guard let p = plays[t.id] else { return "Porque la tienes" }
            return p.count > 1 ? "Porque la has escuchado \(p.count) veces" : "Porque la has escuchado"
        }
        // Una mezcla por mundo, para que no sean todas de lo mismo.
        var worlds = Set<String>()
        let seeds = ranked.filter { $0.youtube != nil && worlds.insert(Groups.key($0.album.isEmpty ? $0.artist : $0.album)).inserted }
        let mixes = turned(seeds, 3).compactMap { t -> Idea? in
            guard let id = t.youtube, let url = URL(string: YouTubeLink.song(id) + "&list=RDAMVM" + id) else { return nil }
            return Idea(title: t.title, text: "Mezcla de", why: why(t), url: url, track: t)
        }
        let groups = turned(names(\.album), 2).compactMap { g in search(g.name).map { Idea(title: g.name, text: "Más de", why: "Porque tienes \(count(\.album, g.name))", url: $0, track: g.track) } }
        let artists = turned(names(\.artist), 6 - mixes.count - groups.count).compactMap { a in search(a.name).map { Idea(title: a.name, text: "Más de", why: "Porque tienes \(count(\.artist, a.name))", url: $0, track: a.track) } }
        var out: [Idea] = [], seen = Set<String>()
        for i in 0..<6 { for list in [mixes, groups, artists] where i < list.count && seen.insert(list[i].id).inserted { out.append(list[i]) } }
        return out
    }

    private static func search(_ words: String) -> URL? {
        var c = URLComponents(string: "https://music.youtube.com/search")
        c?.queryItems = [.init(name: "q", value: words)]
        return c?.url
    }
}
