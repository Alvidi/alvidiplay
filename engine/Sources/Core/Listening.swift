import Combine
import Foundation

/// Qué se escucha y cuánto. Se queda en la carpeta del usuario, en «.alvidiplay/escuchas.json»; no sale del Mac.
@MainActor
final class Listening: ObservableObject {
    struct Plays: Codable, Equatable, Sendable {
        var count: Int, last: Date
        /// Cuándo sonó, todas las veces: para el top y las estadísticas. Se guarda entero, para siempre.
        /// Lo guardado antes puede no tenerlo o tener menos fechas que `count`: esas escuchas cuentan el día de `last`.
        var times: [Date]? = nil
    }
    @Published private(set) var plays: [String: Plays] = [:] { didSet { version &+= 1 } }
    /// Sube cada vez que cambian las escuchas: las cuentas guardadas de las estadísticas saben así cuándo rehacerse.
    private(set) var version = 0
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
        var p = plays[track.id] ?? Plays(count: 0, last: date)
        p.count += 1; p.last = max(p.last, date)
        p.times = (p.times ?? []) + [date]
        plays[track.id] = p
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

    // MARK: Tu top

    enum Period: String, CaseIterable, Identifiable, Sendable {
        case week = "Semana", month = "Mes", year = "Año", ever = "Siempre"
        var id: Self { self }
    }

    /// Cómo se mueve una canción en el top respecto al periodo anterior.
    enum Move: Equatable, Sendable { case up(Int), down(Int), same, new }

    struct Ranked: Identifiable, Equatable {
        let track: Track, plays: Int, move: Move
        var id: String { track.id }
    }

    /// Escuchas dentro del periodo y en el de antes (la semana, el mes o el año anterior; para «Siempre», hasta el lunes).
    /// `year` elige el año con `.year`; si no, el de `now`.
    static func counts(_ plays: [String: Listening.Plays], _ period: Period, year: Int? = nil, now: Date = Date(), calendar cal: Calendar = calendar) -> (now: [String: Int], before: [String: Int]) {
        let (cur, prev) = span(period, year: year, now: now, calendar: cal)
        if let cur, let prev { return (tally(plays, in: cur), tally(plays, in: prev)) }
        let monday = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        return (tally(plays, in: nil), plays.mapValues { dates($0).filter { $0 < monday }.count })
    }

    /// Tus canciones más escuchadas en el periodo, con si suben, bajan o son nuevas.
    static func top(_ tracks: [Track], _ plays: [String: Listening.Plays], _ period: Period, year: Int? = nil, now: Date = Date(), calendar cal: Calendar = calendar, limit: Int = 5) -> [Ranked] {
        let (cur, old) = counts(plays, period, year: year, now: now, calendar: cal)
        return rank(tracks, plays, cur, old, limit: limit)
    }

    static func rank(_ tracks: [Track], _ plays: [String: Listening.Plays], _ cur: [String: Int], _ old: [String: Int] = [:], limit: Int) -> [Ranked] {
        let music = tracks.filter { $0.kind == .music }
        func order(_ n: [String: Int]) -> [Track] {
            music.filter { n[$0.id] ?? 0 > 0 }.sorted { (n[$0.id]!, plays[$0.id]!.last, $1.id) > (n[$1.id]!, plays[$1.id]!.last, $0.id) }
        }
        let before = Dictionary(order(old).enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: min)
        return order(cur).prefix(limit).enumerated().map { pair -> Ranked in
            let i = pair.offset, t = pair.element
            var move = Move.new
            if let was = before[t.id] { move = was == i ? .same : was > i ? .up(was - i) : .down(i - was) }
            return Ranked(track: t, plays: cur[t.id]!, move: move)
        }
    }

    struct Summary: Equatable {
        var artist: String?
        var playlist: Library.Playlist?
        var seconds: Double
    }

    /// El resumen de al lado del top: artista favorito, lista más puesta y tiempo escuchando (artista y tiempo, solo música, como las estadísticas).
    static func summary(_ tracks: [Track], _ plays: [String: Listening.Plays], _ playlists: [Library.Playlist], _ period: Period, year: Int? = nil, now: Date = Date(), calendar cal: Calendar = calendar) -> Summary {
        let cur = counts(plays, period, year: year, now: now, calendar: cal).now
        let music = tracks.filter { $0.kind == .music }
        var byArtist: [String: Int] = [:], name: [String: String] = [:]
        for t in music { let k = Groups.key(t.artist), n = cur[t.id] ?? 0; guard !k.isEmpty, n > 0 else { continue }; byArtist[k, default: 0] += n; if name[k] == nil { name[k] = t.artist } }
        let artist = byArtist.max { ($0.value, $1.key) < ($1.value, $0.key) }.flatMap { name[$0.key] }
        let lists = playlists.map { l in (l, l.items.reduce(0) { $0 + (cur[$1] ?? 0) }) }.filter { $0.1 > 0 }
        let playlist = lists.max { $0.1 < $1.1 }?.0
        let seconds = music.reduce(0.0) { $0 + Double(cur[$1.id] ?? 0) * $1.duration }
        return Summary(artist: artist, playlist: playlist, seconds: seconds)
    }

    /// «Tu mezcla de la semana»: lo que más escuchas este mes, intercalado con lo que tenías olvidado (más de un mes sin sonar).
    static func weekMix(_ tracks: [Track], _ plays: [String: Listening.Plays], now: Date = Date()) -> [Track] {
        let music = tracks.filter { $0.kind == .music }
        let month = plays.mapValues { dates($0).filter { let age = now.timeIntervalSince($0); return age >= 0 && age < 30 * 86_400 }.count }
        let liked = rank(music, plays, month, limit: 12).map(\.track)
        let forgotten = Array(music.filter { plays[$0.id].map { now.timeIntervalSince($0.last) > 30 * 86_400 } ?? false }
            .sorted { (plays[$0.id]!.count, $1.id) > (plays[$1.id]!.count, $0.id) }.prefix(12))
        var out: [Track] = []
        for i in 0..<max(liked.count, forgotten.count) {
            if i < liked.count { out.append(liked[i]) }
            if i < forgotten.count { out.append(forgotten[i]) }
        }
        if out.count < 8 { out += music.sorted { $0.added > $1.added }.filter { !out.contains($0) }.prefix(8 - out.count) }
        return out
    }

    // MARK: Listas automáticas

    /// Listas que se hacen solas con lo que hay y lo que se escucha. Solo música.
    enum Smart: String, CaseIterable, Identifiable, Hashable, Sendable {
        case recent = "Recientes", most = "Más escuchadas", forgotten = "Olvidadas"
        var id: Self { self }
        var symbol: String { switch self { case .recent: "sparkles"; case .most: "flame"; case .forgotten: "hourglass" } }
        var empty: String {
            switch self {
            case .recent: "Cuando traigas canciones nuevas, saldrán aquí."
            case .most: "Cuando escuches canciones enteras, las que más pongas saldrán aquí."
            case .forgotten: "Las canciones que lleven dos meses sin sonar saldrán aquí."
            }
        }
    }

    /// Lo que entra en cada lista automática.
    /// - Añadidas hace poco: lo del último mes, lo más nuevo arriba; si es poco, las 25 últimas.
    /// - Las más escuchadas: las que han sonado, de más a menos (hasta 50).
    /// - Hace tiempo que no suenan: dos meses sin sonar; primero las que más gustaban, luego las que nunca se han puesto (hasta 50).
    static func smart(_ list: Smart, _ tracks: [Track], _ plays: [String: Listening.Plays], now: Date = Date()) -> [Track] {
        let music = tracks.filter { $0.kind == .music }, day = 86_400.0
        switch list {
        case .recent:
            let newest = music.sorted { ($0.added, $1.id) > ($1.added, $0.id) }
            let month = newest.filter { now.timeIntervalSince($0.added) < 30 * day }
            return Array(month.count >= 25 ? month.prefix(100) : newest.prefix(25))
        case .most:
            return Array(music.filter { plays[$0.id]?.count ?? 0 > 0 }
                .sorted { (plays[$0.id]!.count, plays[$0.id]!.last, $1.id) > (plays[$1.id]!.count, plays[$1.id]!.last, $0.id) }.prefix(50))
        case .forgotten:
            let old = 60 * day
            let missed = music.filter { plays[$0.id].map { now.timeIntervalSince($0.last) > old } ?? false }
                .sorted { (plays[$0.id]!.count, plays[$1.id]!.last, $1.id) > (plays[$1.id]!.count, plays[$0.id]!.last, $0.id) }
            let never = music.filter { plays[$0.id] == nil && now.timeIntervalSince($0.added) > old }
                .sorted { ($1.added, $0.id) > ($0.added, $1.id) }
            return Array((missed + never).prefix(50))
        }
    }

    private static func search(_ words: String) -> URL? {
        var c = URLComponents(string: "https://music.youtube.com/search")
        c?.queryItems = [.init(name: "q", value: words)]
        return c?.url
    }
}
