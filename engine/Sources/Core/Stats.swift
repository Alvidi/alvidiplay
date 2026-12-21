import Foundation

/// Estadísticas de lo que escuchas, solo con lo que apunta AlvidiPlay: tops por semana, mes y año, ganadoras, rachas y curiosidades.
/// Todo son funciones puras: `now` y el calendario se pueden cambiar para probarlas.
extension Taste {
    /// Semanas de lunes a domingo, en la hora de este Mac.
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2; c.minimumDaysInFirstWeek = 4
        c.timeZone = .current; c.locale = Locale(identifier: "es_ES")
        return c
    }

    /// Todas las veces que sonó. Las escuchas antiguas sin fecha cuentan el día de la última.
    static func dates(_ p: Listening.Plays) -> [Date] {
        let known = p.times ?? []
        return Array(repeating: p.last, count: max(0, p.count - known.count)) + known
    }

    /// La primera vez que sonó.
    static func firstHeard(_ p: Listening.Plays?) -> Date? { p.flatMap { dates($0).min() } }

    /// El tramo del periodo y el de antes. «Siempre» no tiene tramo.
    static func span(_ period: Period, year: Int? = nil, now: Date = Date(), calendar cal: Calendar = calendar) -> (now: DateInterval?, before: DateInterval?) {
        let unit: Calendar.Component
        var day = now
        switch period {
        case .week: unit = .weekOfYear
        case .month: unit = .month
        case .year:
            unit = .year
            if let year, let first = cal.date(from: DateComponents(year: year, month: 7, day: 1)) { day = first }
        case .ever: return (nil, nil)
        }
        guard let cur = cal.dateInterval(of: unit, for: day), let prev = cal.dateInterval(of: unit, for: cur.start.addingTimeInterval(-1)) else { return (nil, nil) }
        return (cur, prev)
    }

    static func inside(_ d: Date, _ span: DateInterval?) -> Bool { span.map { d >= $0.start && d < $0.end } ?? true }

    /// Cuántas veces sonó cada canción dentro del tramo (sin tramo, todas).
    static func tally(_ plays: [String: Listening.Plays], in span: DateInterval?) -> [String: Int] {
        plays.mapValues { dates($0).filter { inside($0, span) }.count }
    }

    /// Los años con escuchas, del más nuevo al más viejo. El de ahora siempre está.
    static func years(_ plays: [String: Listening.Plays], now: Date = Date(), calendar cal: Calendar = calendar) -> [Int] {
        var all: Set<Int> = [cal.component(.year, from: now)]
        for p in plays.values { for d in dates(p) { all.insert(cal.component(.year, from: d)) } }
        return all.sorted(by: >)
    }

    // MARK: Ganadoras

    struct Winner: Identifiable, Equatable {
        /// El lunes de esa semana.
        let week: Date, track: Track, plays: Int
        var id: Date { week }
    }

    /// La más escuchada de esta semana.
    static func winner(_ tracks: [Track], _ plays: [String: Listening.Plays], now: Date = Date(), calendar cal: Calendar = calendar) -> Winner? {
        guard let week = cal.dateInterval(of: .weekOfYear, for: now), let first = rank(tracks, plays, tally(plays, in: week), limit: 1).first else { return nil }
        return Winner(week: week.start, track: first.track, plays: first.plays)
    }

    /// Las ganadoras de las semanas anteriores, de la más reciente a la más vieja. Las semanas sin escuchas no salen.
    static func winners(_ tracks: [Track], _ plays: [String: Listening.Plays], weeks: Int = 8, now: Date = Date(), calendar cal: Calendar = calendar) -> [Winner] {
        guard var week = cal.dateInterval(of: .weekOfYear, for: now) else { return [] }
        var out: [Winner] = []
        for _ in 0..<weeks {
            guard let prev = cal.dateInterval(of: .weekOfYear, for: week.start.addingTimeInterval(-1)) else { break }
            week = prev
            if let first = rank(tracks, plays, tally(plays, in: week), limit: 1).first { out.append(Winner(week: week.start, track: first.track, plays: first.plays)) }
        }
        return out
    }

    // MARK: Cifras

    enum DayPart: String, CaseIterable, Sendable {
        case dawn = "De madrugada", morning = "Por la mañana", afternoon = "Por la tarde", night = "Por la noche"
        init(hour: Int) { self = hour < 6 ? .dawn : hour < 14 ? .morning : hour < 21 ? .afternoon : .night }
    }

    struct ArtistCount: Identifiable, Equatable {
        let name: String, plays: Int
        var id: String { name }
    }

    /// Más veces una canción en un solo día.
    struct Loop: Equatable {
        let track: Track, times: Int, day: Date
    }

    struct Stats: Equatable {
        /// Escuchas y canciones distintas del periodo. Todo cuenta solo música: los vídeos no son canciones, como en el top.
        var plays = 0, songs = 0
        var seconds = 0.0
        /// Días seguidos escuchando hasta hoy (o ayer, si hoy aún no) y el récord dentro del periodo.
        var streak = 0, bestStreak = 0
        /// Cuándo escuchas más. Solo cuentan las escuchas con su hora apuntada.
        var part: DayPart?
        /// Día de la semana favorito (1 = domingo, como `Calendar`).
        var weekday: Int?
        /// Canciones que sonaron por primera vez en el periodo, la más reciente primero.
        var discoveries: [Track] = []
        var loop: Loop?
        var artists: [ArtistCount] = []
    }

    static func stats(_ tracks: [Track], _ plays: [String: Listening.Plays], _ period: Period, year: Int? = nil, now: Date = Date(), calendar cal: Calendar = calendar) -> Stats {
        let range = span(period, year: year, now: now, calendar: cal).now
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var s = Stats()
        var days = Set<Date>(), allDays = Set<Date>(), parts: [DayPart: Int] = [:], weekdays: [Int: Int] = [:]
        var found: [(Track, Date)] = [], loops: [Loop] = [], artists: [String: Int] = [:], names: [String: String] = [:]
        for (id, p) in plays {
            guard let t = byID[id], t.kind == .music else { continue }
            let all = dates(p)
            for d in all { allDays.insert(cal.startOfDay(for: d)) }
            let here = all.filter { inside($0, range) }
            guard !here.isEmpty else { continue }
            s.plays += here.count; s.songs += 1; s.seconds += Double(here.count) * t.duration
            for d in here { days.insert(cal.startOfDay(for: d)) }
            let known = (p.times ?? []).filter { inside($0, range) }
            var perDay: [Date: Int] = [:]
            for d in known {
                parts[DayPart(hour: cal.component(.hour, from: d)), default: 0] += 1
                weekdays[cal.component(.weekday, from: d), default: 0] += 1
                perDay[cal.startOfDay(for: d), default: 0] += 1
            }
            if let first = all.min(), inside(first, range) { found.append((t, first)) }
            if let best = perDay.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), best.value > 1 { loops.append(Loop(track: t, times: best.value, day: best.key)) }
            let k = Groups.key(t.artist)
            if !k.isEmpty { artists[k, default: 0] += here.count; if names[k] == nil { names[k] = t.artist } }
        }
        s.bestStreak = longestRun(days, cal)
        s.streak = currentRun(allDays, now: now, cal)
        s.part = DayPart.allCases.filter { parts[$0] ?? 0 > 0 }.max { parts[$0]! < parts[$1]! }
        s.weekday = weekdays.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        s.discoveries = found.sorted { ($0.1, $1.0.id) > ($1.1, $0.0.id) }.map(\.0)
        s.loop = loops.max { ($0.times, $0.day, $1.track.id) < ($1.times, $1.day, $0.track.id) }
        s.artists = artists.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(5).map { ArtistCount(name: names[$0.key]!, plays: $0.value) }
        return s
    }

    private static func longestRun(_ days: Set<Date>, _ cal: Calendar) -> Int {
        var best = 0
        for d in days where !days.contains(cal.date(byAdding: .day, value: -1, to: d) ?? d) {
            var n = 1, next = d
            while let after = cal.date(byAdding: .day, value: 1, to: next), days.contains(after) { n += 1; next = after }
            best = max(best, n)
        }
        return best
    }

    private static func currentRun(_ days: Set<Date>, now: Date, _ cal: Calendar) -> Int {
        var day = cal.startOfDay(for: now)
        if !days.contains(day) { guard let y = cal.date(byAdding: .day, value: -1, to: day), days.contains(y) else { return 0 }; day = y }
        var n = 0
        while days.contains(day) { n += 1; guard let before = cal.date(byAdding: .day, value: -1, to: day) else { break }; day = before }
        return n
    }
}
