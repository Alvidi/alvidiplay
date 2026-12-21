import SwiftUI
import Charts

/// Cómo se escriben las cifras y las fechas de las estadísticas.
enum Fmt {
    static func time(_ s: Double) -> String {
        let m = Int(s / 60)
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }
    /// Sin `year`, el año solo se escribe si no es el de ahora: «el 3 de marzo» de otro año confunde.
    static func day(_ d: Date, year: Bool? = nil) -> String {
        let cal = Taste.calendar, f = DateFormatter()
        f.calendar = cal; f.locale = Locale(identifier: "es_ES"); f.timeZone = cal.timeZone
        let withYear = year ?? (cal.component(.year, from: d) != cal.component(.year, from: Date()))
        f.dateFormat = withYear ? "d 'de' MMMM 'de' y" : "d 'de' MMMM"
        return f.string(from: d)
    }
    /// «los lunes», «los sábados».
    static func weekdays(_ n: Int) -> String {
        let name = Taste.calendar.weekdaySymbols[(n - 1) % 7]
        return "los " + (name.hasSuffix("s") ? name : name + "s")
    }
    static func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }
}

/// El ancho útil de la pantalla de estadísticas: en una panorámica caben más columnas.
private struct StatsWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 1000 }
extension EnvironmentValues {
    var statsWidth: CGFloat {
        get { self[StatsWidthKey.self] }
        set { self[StatsWidthKey.self] = newValue }
    }
}

/// A partir de aquí la pantalla es «panorámica»: se reparte en más columnas.
let wideScreen: CGFloat = 1800

extension View {
    /// Apunta en `width` el ancho que tiene esta vista, y lo va cambiando con la ventana.
    func measureWidth(_ width: Binding<CGFloat>) -> some View {
        background { GeometryReader { g in Color.clear.onAppear { width.wrappedValue = g.size.width }.onChange(of: g.size.width) { _, new in width.wrappedValue = new } } }
    }
}

/// Las listas largas: una columna en un portátil; dos o tres, de izquierda a derecha, en una panorámica.
private func listColumns(_ w: CGFloat) -> [GridItem] {
    Array(repeating: GridItem(.flexible(), spacing: 24, alignment: .top), count: w >= 2600 ? 3 : w >= 1700 ? 2 : 1)
}

/// Las partes de «Tus estadísticas». Cada bloque se abre en grande en su propia pantalla, dentro del Inicio.
enum StatsPage: Hashable {
    case all, songs, artists, time, when, discoveries, winners, year(Int)
}

/// Los colores de cada cifra: cada bloque tiene el suyo.
enum StatColor {
    static let time = Theme.blue
    static let plays = Color(red: 0.58, green: 0.38, blue: 0.98)
    static let songs = Color(red: 0.10, green: 0.74, blue: 0.68)
    static let streak = Color(red: 1.0, green: 0.55, blue: 0.16)
    static let when = Color(red: 0.95, green: 0.36, blue: 0.62)
    static let discoveries = Color(red: 0.32, green: 0.80, blue: 0.40)
    static let loop = Color(red: 0.98, green: 0.40, blue: 0.40)
    static let artists = Theme.sky
    static let winner = Color(red: 1.0, green: 0.72, blue: 0.12)
}

/// Botones de elegir con color, en vez de los grises de siempre.
struct Chips<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let label: (T) -> String
    var body: some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.self) { item in
                let on = item == selection
                Button { withAnimation(.snappy(duration: 0.2)) { selection = item } } label: {
                    Text(label(item)).font(.callout.weight(on ? .semibold : .medium))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.85)))
                        .background { Capsule().fill(on ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Theme.sky.opacity(0.12))) }
                        .overlay { Capsule().strokeBorder(Theme.sky.opacity(on ? 0 : 0.25)) }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}

/// En el Inicio, la entrada a tus estadísticas: una tarjeta con lo más llamativo.
struct StatsEntry: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @State private var hover = false
    var body: some View {
        let winner = StatsCache.shared.winner(library, listening)
        let streak = StatsCache.shared.stats(library, listening, .week).streak
        Button { model.screen = .stats(.all) } label: {
            HStack(spacing: 16) {
                Image(systemName: "chart.bar.xaxis").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 52, height: 52).background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Tus estadísticas").font(.title3.bold())
                    Text([winner.map { "Ganadora de la semana: \($0.track.title)" }, streak > 1 ? "racha de \(streak) días" : nil, "tus años, tus artistas y más"]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let winner { Artwork(track: winner.track, pixels: 120, radius: 8).frame(width: 46, height: 46).shadow(color: .black.opacity(0.3), radius: 6, y: 3) }
                Image(systemName: "chevron.right").font(.headline).foregroundStyle(.white.opacity(hover ? 1 : 0.7))
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(LinearGradient(colors: [Theme.blue, Theme.deep, Color(red: 0.36, green: 0.16, blue: 0.62)], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: Theme.blue.opacity(hover ? 0.45 : 0.2), radius: hover ? 16 : 8, y: 4)
            .scaleEffect(hover ? 1.01 : 1).animation(.snappy(duration: 0.2), value: hover)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

/// Tus estadísticas: ocupan toda la pantalla, como una parte más del Inicio, con «Atrás».
struct StatsScreen: View {
    let page: StatsPage
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @AppStorage("inicio.periodo") private var period: Taste.Period = .month
    @AppStorage("inicio.año") private var year = Taste.calendar.component(.year, from: Date())
    @State private var width: CGFloat = 1040

    var body: some View {
        let shown = Self.year(year, StatsCache.shared.years(library, listening))
        VStack(alignment: .leading, spacing: 10) {
            header(shown)
            ScrollView {
                Group {
                    switch page {
                    case .all: Overview(period: period, year: shown)
                    case .songs: SongsPage(period: period, year: shown)
                    case .artists: ArtistsPage(period: period, year: shown)
                    case .time: TimePage(period: period, year: shown)
                    case .when: WhenPage(period: period, year: shown)
                    case .discoveries: DiscoveriesPage(period: period, year: shown)
                    case .winners: WinnersPage()
                    case .year(let y): YearPage(year: y)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 20)
                .environment(\.statsWidth, max(width - 40, 300))
            }
            .measureWidth($width)
        }
    }

    /// El año guardado puede no tener escuchas (otra carpeta): entonces, el más nuevo que sí tiene.
    static func year(_ saved: Int, _ all: [Int]) -> Int {
        return all.contains(saved) ? saved : all[0]
    }

    private func header(_ shown: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                // Volver de verdad (no apilar otra visita): así ⌘[ no rebota entre las dos pantallas.
                let to: AppModel.Screen = page == .all ? .home : .stats(.all)
                if model.previousScreen == to { model.back() } else { model.screen = to }
            } label: {
                Label(page == .all ? "Inicio" : "Tus estadísticas", systemImage: "chevron.left")
                    .font(.callout.weight(.semibold)).foregroundStyle(Theme.sky)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Theme.sky.opacity(0.14), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain).help("Atrás")
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 34, weight: .heavy)).lineLimit(1)
                    Text(subtitle(shown)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if usesPeriod {
                    VStack(alignment: .trailing, spacing: 6) {
                        Chips(items: Taste.Period.allCases, selection: $period) { $0.rawValue }
                        if period == .year { Chips(items: StatsCache.shared.years(library, listening), selection: Binding(get: { shown }, set: { year = $0 })) { String($0) } }
                    }
                }
            }
        }
        .padding(.top, 14).padding(.horizontal, 20).padding(.bottom, 4)
        .background(WindowBar())
    }

    private var usesPeriod: Bool {
        switch page { case .winners, .year: false; default: true }
    }
    private var title: String {
        switch page {
        case .all: "Tus estadísticas"
        case .songs: "Tus canciones"
        case .artists: "Tus artistas"
        case .time: "Tiempo escuchando"
        case .when: "Cuándo escuchas"
        case .discoveries: "Descubrimientos"
        case .winners: "Ganadoras de la semana"
        case .year(let y): "Tu \(String(y))"
        }
    }
    private func subtitle(_ year: Int) -> String {
        switch page {
        case .all:
            let ever = StatsCache.shared.stats(library, listening, .ever)
            return "Desde siempre: \(Fmt.count(ever.plays, "escucha", "escuchas")), \(Fmt.count(ever.songs, "canción", "canciones")) y \(Fmt.time(ever.seconds)) de música."
        case .winners: return "La más escuchada de cada semana, de lunes a domingo."
        case .year(let y): return "Todo lo que escuchaste en \(String(y))."
        default: return StatsData.when(period, year)
        }
    }
}

// MARK: - Cuentas guardadas

/// Las cuentas de las estadísticas, hechas una vez y guardadas: cambiar el ancho de la ventana o pasar el ratón no las rehace.
/// Se tiran todas cuando cambian las canciones, las listas o las escuchas, y al cambiar de día (semanas, meses y rachas van por días).
@MainActor
final class StatsCache {
    static let shared = StatsCache()
    private var tracks: [Track] = [], playlists: [Library.Playlist] = [], version = -1, until = Date.distantPast
    private var memo: [AnyHashable: Any] = [:]

    private func value<T>(_ key: AnyHashable, _ library: Library, _ listening: Listening, _ make: () -> T) -> T {
        let now = Date()
        // Comparar las listas es casi gratis si no han cambiado: comparten memoria.
        if listening.version != version || now >= until || library.tracks != tracks || library.playlists != playlists {
            memo = [:]; tracks = library.tracks; playlists = library.playlists; version = listening.version
            let cal = Taste.calendar
            until = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(3600)
        }
        if let hit = memo[key] as? T { return hit }
        let made = make()
        memo[key] = made
        return made
    }
    /// El año solo importa con «Año»: así la semana de 2025 y la de 2026 son la misma cuenta.
    private func key(_ name: String, _ period: Taste.Period, _ year: Int?) -> AnyHashable { [name, period.rawValue, period == .year ? year.map(String.init) ?? "" : ""] }

    func stats(_ l: Library, _ s: Listening, _ period: Taste.Period, year: Int? = nil) -> Taste.Stats {
        value(key("stats", period, year), l, s) { Taste.stats(l.tracks, s.plays, period, year: year) }
    }
    func top(_ l: Library, _ s: Listening, _ period: Taste.Period, year: Int? = nil, limit: Int = 5) -> [Taste.Ranked] {
        value([key("top", period, year), limit], l, s) { Taste.top(l.tracks, s.plays, period, year: year, limit: limit) }
    }
    func summary(_ l: Library, _ s: Listening, _ period: Taste.Period, year: Int? = nil) -> Taste.Summary {
        value(key("summary", period, year), l, s) { Taste.summary(l.tracks, s.plays, l.playlists, period, year: year) }
    }
    func winner(_ l: Library, _ s: Listening) -> Taste.Winner? {
        value("winner", l, s) { Taste.winner(l.tracks, s.plays) }
    }
    func winners(_ l: Library, _ s: Listening, weeks: Int) -> [Taste.Winner] {
        value(["winners", weeks] as [AnyHashable], l, s) { Taste.winners(l.tracks, s.plays, weeks: weeks) }
    }
    func years(_ l: Library, _ s: Listening) -> [Int] {
        value("years", l, s) { Taste.years(s.plays) }
    }
    func artists(_ l: Library, _ s: Listening, _ period: Taste.Period, year: Int) -> [StatsData.Artist] {
        value(key("artists", period, year), l, s) { StatsData.artists(l.tracks, s.plays, period, year: year) }
    }
    func timeline(_ l: Library, _ s: Listening, _ period: Taste.Period, year: Int) -> [StatBar] {
        value(key("timeline", period, year), l, s) { StatsData.timeline(l.tracks, s.plays, period, year: year) }
    }
    func clock(_ l: Library, _ s: Listening, _ period: Taste.Period, year: Int) -> (hours: [StatBar], days: [StatBar]) {
        value(key("clock", period, year), l, s) { StatsData.clock(l.tracks, s.plays, period, year: year) }
    }
    func ideas(_ l: Library, _ s: Listening, turn: Int) -> [Taste.Idea] {
        value(["ideas", turn] as [AnyHashable], l, s) { Taste.ideas(l.tracks, s.plays, turn: turn) }
    }
    func weekMix(_ l: Library, _ s: Listening) -> [Track] {
        value("weekMix", l, s) { Taste.weekMix(l.tracks, s.plays) }
    }
    /// Lo último que entró, lo más nuevo primero.
    func newest(_ l: Library, _ s: Listening) -> [Track] {
        value("newest", l, s) { l.tracks.sorted { $0.added > $1.added } }
    }
}

// MARK: - Cuentas para las pantallas

/// Una barra de una gráfica.
struct StatBar: Identifiable {
    let label: String, value: Double
    var id: String { label }
}

enum StatsData {
    /// «Esta semana», «En 2026»…
    static func when(_ period: Taste.Period, _ year: Int) -> String {
        switch period { case .week: "Esta semana"; case .month: "Este mes"; case .year: "En \(String(year))"; case .ever: "Desde siempre" }
    }

    /// Minutos escuchados en cada día, mes o año del periodo.
    static func timeline(_ tracks: [Track], _ plays: [String: Listening.Plays], _ period: Taste.Period, year: Int) -> [StatBar] {
        let cal = Taste.calendar
        // Solo música, como las demás cifras: los vídeos no cuentan.
        let length = Dictionary(tracks.filter { $0.kind == .music }.map { ($0.id, $0.duration) }, uniquingKeysWith: { a, _ in a })
        let range = Taste.span(period, year: year).now
        let unit: Calendar.Component = period == .week ? .weekday : period == .month ? .day : period == .year ? .month : .year
        var sum: [Int: Double] = [:]
        for (id, p) in plays {
            guard let secs = length[id] else { continue }
            for d in Taste.dates(p) where Taste.inside(d, range) { sum[cal.component(unit, from: d), default: 0] += secs / 60 }
        }
        switch period {
        case .week: return [2, 3, 4, 5, 6, 7, 1].map { StatBar(label: cal.shortWeekdaySymbols[$0 - 1], value: sum[$0] ?? 0) }
        case .month:
            let n = range.flatMap { cal.range(of: .day, in: .month, for: $0.start)?.count } ?? 31
            return (1...n).map { StatBar(label: "\($0)", value: sum[$0] ?? 0) }
        case .year: return (1...12).map { StatBar(label: cal.shortMonthSymbols[$0 - 1], value: sum[$0] ?? 0) }
        case .ever: return Taste.years(plays).reversed().map { StatBar(label: String($0), value: sum[$0] ?? 0) }
        }
    }

    /// Escuchas por hora del día y por día de la semana (solo las que tienen su hora apuntada, y solo de la música que sigue en la biblioteca).
    static func clock(_ tracks: [Track], _ plays: [String: Listening.Plays], _ period: Taste.Period, year: Int, now: Date = Date()) -> (hours: [StatBar], days: [StatBar]) {
        let cal = Taste.calendar
        let range = Taste.span(period, year: year, now: now).now
        let music = Set(tracks.lazy.filter { $0.kind == .music }.map(\.id))
        var hours: [Int: Double] = [:], days: [Int: Double] = [:]
        for (id, p) in plays where music.contains(id) {
            for d in p.times ?? [] where Taste.inside(d, range) {
                hours[cal.component(.hour, from: d), default: 0] += 1
                days[cal.component(.weekday, from: d), default: 0] += 1
            }
        }
        return ((0...23).map { StatBar(label: "\($0) h", value: hours[$0] ?? 0) },
                [2, 3, 4, 5, 6, 7, 1].map { StatBar(label: cal.shortWeekdaySymbols[$0 - 1], value: days[$0] ?? 0) })
    }

    struct Artist: Identifiable {
        let name: String, plays: Int, track: Track, songs: [Track]
        var id: String { name }
    }

    /// Todos los artistas del periodo, del más escuchado al que menos, con su canción más puesta.
    static func artists(_ tracks: [Track], _ plays: [String: Listening.Plays], _ period: Taste.Period, year: Int) -> [Artist] {
        let cur = Taste.counts(plays, period, year: year).now
        var groups: [String: [(Track, Int)]] = [:]
        for t in tracks where t.kind == .music {
            let k = Groups.key(t.artist), n = cur[t.id] ?? 0
            guard !k.isEmpty, n > 0 else { continue }
            groups[k, default: []].append((t, n))
        }
        return groups.values.map { list in
            let sorted = list.sorted { ($0.1, $1.0.id) > ($1.1, $0.0.id) }
            return Artist(name: sorted[0].0.artist, plays: list.reduce(0) { $0 + $1.1 }, track: sorted[0].0, songs: sorted.map(\.0))
        }
        .sorted { ($0.plays, $1.name) > ($1.plays, $0.name) }
    }
}

// MARK: - Piezas

/// Un bloque con su título; si se puede ampliar, «Ver todo».
private struct Panel<Content: View>: View {
    let title: String, symbol: String, color: Color
    var open: (() -> Void)? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: symbol).font(.headline).foregroundStyle(color)
                Spacer()
                if let open {
                    Button(action: open) {
                        HStack(spacing: 3) { Text("Ver todo"); Image(systemName: "chevron.right") }
                            .font(.callout.weight(.semibold)).foregroundStyle(color)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(color.opacity(0.14), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            content
        }
        .padding(18)
        // Puestos uno al lado de otro, todos igual de altos.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [color.opacity(0.12), .primary.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(color.opacity(0.18)) }
    }
}

/// Una cifra con su color. Si tiene `open`, se pulsa para verla en grande.
private struct StatCard: View {
    let symbol: String, label: String, value: String, note: String, color: Color
    var open: (() -> Void)? = nil
    @State private var hover = false
    var body: some View {
        let card = VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: symbol).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(color.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Spacer()
                if open != nil {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption.bold()).foregroundStyle(color).opacity(hover ? 1 : 0.45)
                }
            }
            .padding(.bottom, 2)
            Text(label).font(.caption.bold()).foregroundStyle(color)
            Text(value).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.6)
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 148, maxHeight: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [color.opacity(hover ? 0.30 : 0.20), color.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(color.opacity(hover ? 0.55 : 0.22)) }
        .scaleEffect(hover ? 1.015 : 1).animation(.snappy(duration: 0.2), value: hover)
        .contentShape(Rectangle())
        if let open {
            Button(action: open) { card }.buttonStyle(.plain).onHover { hover = $0 }.help("Ver en grande")
        } else {
            card.accessibilityElement(children: .combine)
        }
    }
}

/// Una canción de una lista de estadísticas: puesto, carátula con play al pasar el ratón, barra y veces.
private struct SongLine: View {
    var rank: Int? = nil
    let track: Track
    var plays: Int? = nil
    var best = 1
    var note: String? = nil
    var color: Color = Theme.sky
    let list: [Track]
    @EnvironmentObject private var model: AppModel
    @State private var hover = false
    var body: some View {
        HStack(spacing: 12) {
            if let rank { Text("\(rank)").font(.headline).monospacedDigit().foregroundStyle(color).frame(width: 28, alignment: .trailing) }
            Artwork(track: track, pixels: 120, radius: 7).frame(width: 42, height: 42)
                .overlay {
                    if hover {
                        Image(systemName: "play.fill").font(.system(size: 16)).foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).fontWeight(.medium).lineLimit(1)
                Text(note ?? (track.artist.isEmpty ? track.album : track.artist)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 120, maxWidth: 460, alignment: .leading)
            // La barra llena lo que sobra: en una fila muy ancha no queda un hueco en medio.
            if let plays {
                ProgressView(value: Double(plays), total: Double(max(best, 1))).tint(color).frame(minWidth: 40, maxWidth: .infinity).padding(.leading, 8)
                Text(Fmt.count(plays, "vez", "veces")).font(.callout).foregroundStyle(.secondary).monospacedDigit().frame(width: 72, alignment: .trailing)
            } else {
                Spacer(minLength: 8)
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(.primary.opacity(hover ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.play(track, in: list) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.play(track, in: list) }
        .contextMenu { TrackMenu(tracks: [track]) }
    }
}

/// Un artista: su canción más puesta de carátula, barra y veces. Al pulsar, suenan sus canciones.
private struct ArtistLine: View {
    let rank: Int, artist: StatsData.Artist, best: Int
    @EnvironmentObject private var model: AppModel
    @State private var hover = false
    var body: some View {
        HStack(spacing: 12) {
            Text("\(rank)").font(.headline).monospacedDigit().foregroundStyle(StatColor.artists).frame(width: 28, alignment: .trailing)
            Artwork(track: artist.track, pixels: 120, radius: 21).frame(width: 42, height: 42)
                .overlay {
                    if hover {
                        Image(systemName: "play.fill").font(.system(size: 16)).foregroundStyle(.white)
                            .frame(width: 42, height: 42).background(.black.opacity(0.45), in: Circle())
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(artist.name).fontWeight(.semibold).lineLimit(1)
                Text("Sobre todo «\(artist.track.title)»").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 120, maxWidth: 460, alignment: .leading)
            ProgressView(value: Double(artist.plays), total: Double(max(best, 1))).tint(StatColor.artists).frame(minWidth: 40, maxWidth: .infinity).padding(.leading, 8)
            Text(Fmt.count(artist.plays, "vez", "veces")).font(.callout).foregroundStyle(.secondary).monospacedDigit().frame(width: 72, alignment: .trailing)
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(.primary.opacity(hover ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.play(artist.songs[0], in: artist.songs) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.play(artist.songs[0], in: artist.songs) }
    }
}

/// Barras con color. Con muchas, solo se escriben algunas etiquetas para que no se pisen.
private struct BarsChart: View {
    let bars: [StatBar], color: Color, unit: String
    var height: CGFloat = 220
    @Environment(\.statsWidth) private var w
    var body: some View {
        // Si hay mucho ancho, caben todas las etiquetas y la gráfica crece algo hacia arriba.
        let step = bars.count > (w >= wideScreen ? 48 : 24) ? 5 : bars.count > (w >= wideScreen ? 24 : 12) ? 3 : 1
        let shown = bars.enumerated().filter { $0.offset % step == 0 }.map(\.element.label)
        Chart(bars) { b in
            BarMark(x: .value("Cuándo", b.label), y: .value(unit, b.value))
                .foregroundStyle(color.gradient)
                .cornerRadius(4)
        }
        .chartXAxis { AxisMarks(values: shown) { _ in AxisValueLabel() } }
        .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(.primary.opacity(0.08)); AxisValueLabel() } }
        .frame(height: w >= wideScreen ? height * 1.25 : height)
    }
}

/// La ganadora de esta semana, en grande.
private struct WinnerHero: View {
    let winner: Taste.Winner
    var open: (() -> Void)? = nil
    @EnvironmentObject private var model: AppModel
    @Environment(\.statsWidth) private var w
    var body: some View {
        let big = w >= wideScreen
        HStack(spacing: 24) {
            Artwork(track: winner.track, pixels: 500, radius: 16).frame(width: big ? 210 : 156, height: big ? 210 : 156)
                .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
            VStack(alignment: .leading, spacing: 6) {
                Label("GANADORA DE LA SEMANA", systemImage: "trophy.fill").font(.caption.bold()).foregroundStyle(Theme.warning)
                Text(winner.track.title).font(.system(size: big ? 40 : 30, weight: .heavy)).lineLimit(2)
                if !winner.track.artist.isEmpty { Text(winner.track.artist).font(.title3.weight(.medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1) }
                Text("\(Fmt.count(winner.plays, "vez", "veces")) esta semana").font(.callout).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 10) {
                    Button { model.play(winner.track, in: [winner.track]) } label: {
                        Label("Escuchar", systemImage: "play.fill").fontWeight(.semibold)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .foregroundStyle(.black).background(.white, in: Capsule()).contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    if let open {
                        Button(action: open) {
                            Label("Ganadoras anteriores", systemImage: "trophy").fontWeight(.semibold)
                                .padding(.horizontal, 16).padding(.vertical, 8)
                                .foregroundStyle(.white).background(.white.opacity(0.2), in: Capsule()).contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(alignment: .trailing) {
            Image(systemName: "trophy.fill").font(.system(size: big ? 200 : 150)).foregroundStyle(.white.opacity(0.09))
                .rotationEffect(.degrees(-12)).offset(x: 10, y: 20).accessibilityHidden(true)
        }
        .background(LinearGradient(colors: [Color(red: 0.96, green: 0.58, blue: 0.10), Color(red: 0.82, green: 0.24, blue: 0.30), Color(red: 0.36, green: 0.11, blue: 0.42)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

// MARK: - Pantallas

/// Todo de un vistazo: la ganadora, las cifras (cada una se abre en grande), canciones, artistas y años.
private struct Overview: View {
    let period: Taste.Period, year: Int
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.statsWidth) private var w

    var body: some View {
        let cache = StatsCache.shared
        let s = cache.stats(library, listening, period, year: year)
        let ever = period == .ever ? s : cache.stats(library, listening, .ever)
        let top = cache.top(library, listening, period, year: year)
        let artists = cache.artists(library, listening, period, year: year)
        let winner = cache.winner(library, listening)
        let now = period != .year || year == Taste.calendar.component(.year, from: Date())
        let cards = 4 + [s.part != nil, !s.discoveries.isEmpty, s.loop != nil, !artists.isEmpty].filter { $0 }.count
        VStack(alignment: .leading, spacing: 22) {
            if w >= wideScreen, let winner {
                // Panorámica: la ganadora a la izquierda y las cifras a su lado, en dos filas.
                HStack(alignment: .top, spacing: 14) {
                    WinnerHero(winner: winner) { model.screen = .stats(.winners) }.frame(width: (w - 14) * 0.42)
                    numbers(s, ever, artists, now, columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: max(2, (cards + 1) / 2)))
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                if let winner { WinnerHero(winner: winner) { model.screen = .stats(.winners) } }
                numbers(s, ever, artists, now, columns: [GridItem(.adaptive(minimum: 200), spacing: 14)])
            }
            if s.plays == 0 {
                Text(period == .ever ? "Aún no has escuchado nada." : "\(StatsData.when(period, year)) aún no has escuchado nada.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
            } else if w >= 1900 {
                // Con mucho ancho, una tercera columna: los minutos de música del periodo.
                HStack(alignment: .top, spacing: 14) { songs(top); artistsPanel(artists); minutes }.fixedSize(horizontal: false, vertical: true)
            } else if w >= 820 {
                HStack(alignment: .top, spacing: 14) { songs(top); artistsPanel(artists) }.fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 14) { songs(top); artistsPanel(artists) }
            }
            if period == .year, top.first != nil || !s.artists.isEmpty {
                Button { model.screen = .stats(.year(year)) } label: { YearCard(year: year, song: top.first?.track, artists: s.artists).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Ver tu \(String(year)) en grande")
            }
            YearsRow()
        }
    }

    private var minutes: some View {
        Panel(title: "Minutos de música", symbol: "chart.bar.fill", color: StatColor.time, open: { model.screen = .stats(.time) }) {
            BarsChart(bars: StatsCache.shared.timeline(library, listening, period, year: year), color: StatColor.time, unit: "Minutos", height: 230)
        }
    }

    private func numbers(_ s: Taste.Stats, _ ever: Taste.Stats, _ artists: [StatsData.Artist], _ now: Bool, columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: 14) {
            StatCard(symbol: "clock.fill", label: "Tiempo escuchando", value: Fmt.time(s.seconds), note: "En total, \(Fmt.time(ever.seconds))", color: StatColor.time) { model.screen = .stats(.time) }
            StatCard(symbol: "play.fill", label: "Escuchas", value: "\(s.plays)", note: "\(ever.plays) en total", color: StatColor.plays) { model.screen = .stats(.time) }
            StatCard(symbol: "music.note.list", label: "Canciones distintas", value: "\(s.songs)", note: "\(Fmt.count(ever.songs, "canción", "canciones")) en total", color: StatColor.songs) { model.screen = .stats(.songs) }
            StatCard(symbol: "flame.fill", label: now ? "Racha" : "Mejor racha", value: Fmt.count(now ? s.streak : s.bestStreak, "día seguido", "días seguidos"),
                     note: now ? "Récord: \(Fmt.count(max(s.bestStreak, s.streak), "día", "días"))" : "Días seguidos escuchando", color: StatColor.streak) { model.screen = .stats(.time) }
            if let part = s.part {
                StatCard(symbol: "sun.horizon.fill", label: "Cuándo escuchas", value: part.rawValue, note: s.weekday.map { "Sobre todo \(Fmt.weekdays($0))" } ?? "", color: StatColor.when) { model.screen = .stats(.when) }
            }
            if !s.discoveries.isEmpty {
                StatCard(symbol: "sparkles", label: "Descubrimientos", value: Fmt.count(s.discoveries.count, "canción nueva", "canciones nuevas"), note: "La última: \(s.discoveries[0].title)", color: StatColor.discoveries) { model.screen = .stats(.discoveries) }
            }
            if let loop = s.loop {
                StatCard(symbol: "repeat", label: "En bucle", value: "\(loop.times) veces en un día", note: "\(loop.track.title), el \(Fmt.day(loop.day))", color: StatColor.loop) { model.play(loop.track, in: [loop.track]) }
            }
            if let artist = artists.first {
                StatCard(symbol: "music.mic", label: "Tu artista", value: artist.name, note: Fmt.count(artist.plays, "escucha", "escuchas"), color: StatColor.artists) { model.screen = .stats(.artists) }
            }
        }
    }

    private func songs(_ top: [Taste.Ranked]) -> some View {
        Panel(title: "Tus canciones", symbol: "music.note", color: StatColor.songs, open: { model.screen = .stats(.songs) }) {
            VStack(spacing: 2) {
                ForEach(Array(top.enumerated()), id: \.element.id) { i, r in
                    SongLine(rank: i + 1, track: r.track, plays: r.plays, best: top.first?.plays ?? 1, color: StatColor.songs, list: top.map(\.track))
                }
            }
        }
    }

    private func artistsPanel(_ all: [StatsData.Artist]) -> some View {
        Panel(title: "Tus artistas", symbol: "music.mic", color: StatColor.artists, open: { model.screen = .stats(.artists) }) {
            VStack(spacing: 2) {
                ForEach(Array(all.prefix(5).enumerated()), id: \.element.id) { i, a in ArtistLine(rank: i + 1, artist: a, best: all.first?.plays ?? 1) }
            }
        }
    }
}

/// Los años con escuchas, cada uno una tarjeta que se abre.
private struct YearsRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.statsWidth) private var w
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tus años").font(.title3.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: w >= wideScreen ? 260 : 200), spacing: 14)], spacing: 14) {
                ForEach(StatsCache.shared.years(library, listening), id: \.self) { y in
                    let s = StatsCache.shared.stats(library, listening, .year, year: y)
                    let first = StatsCache.shared.top(library, listening, .year, year: y, limit: 1).first?.track
                    YearTile(year: y, plays: s.plays, seconds: s.seconds, cover: first) { model.screen = .stats(.year(y)) }
                }
            }
        }
    }
}

private struct YearTile: View {
    let year: Int, plays: Int, seconds: Double, cover: Track?
    let open: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                if let cover { Artwork(track: cover, pixels: 160, radius: 10).frame(width: 56, height: 56) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(year)).font(.title2.weight(.heavy))
                    Text(plays == 0 ? "Sin escuchas" : "\(Fmt.count(plays, "escucha", "escuchas")) · \(Fmt.time(seconds))").font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.white.opacity(hover ? 1 : 0.6))
            }
            .foregroundStyle(.white)
            .padding(14)
            .background(LinearGradient(colors: [Theme.deep, Theme.navy], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.sky.opacity(hover ? 0.6 : 0.2)) }
            .scaleEffect(hover ? 1.015 : 1).animation(.snappy(duration: 0.2), value: hover)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

private struct SongsPage: View {
    let period: Taste.Period, year: Int
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.statsWidth) private var w
    var body: some View {
        let top = StatsCache.shared.top(library, listening, period, year: year, limit: 500)
        Panel(title: Fmt.count(top.count, "canción", "canciones"), symbol: "music.note", color: StatColor.songs) {
            if top.isEmpty { Text("Aún no hay escuchas.").foregroundStyle(.secondary) }
            LazyVGrid(columns: listColumns(w), spacing: 2) {
                ForEach(Array(top.enumerated()), id: \.element.id) { i, r in
                    SongLine(rank: i + 1, track: r.track, plays: r.plays, best: top.first?.plays ?? 1, color: StatColor.songs, list: top.map(\.track))
                }
            }
        }
    }
}

private struct ArtistsPage: View {
    let period: Taste.Period, year: Int
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.statsWidth) private var w
    var body: some View {
        let all = StatsCache.shared.artists(library, listening, period, year: year)
        VStack(alignment: .leading, spacing: 16) {
            if !all.isEmpty {
                BarsChart(bars: all.prefix(10).map { StatBar(label: $0.name, value: Double($0.plays)) }, color: StatColor.artists, unit: "Escuchas", height: 200)
                    .padding(18).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            Panel(title: Fmt.count(all.count, "artista", "artistas"), symbol: "music.mic", color: StatColor.artists) {
                if all.isEmpty { Text("Aún no hay escuchas.").foregroundStyle(.secondary) }
                LazyVGrid(columns: listColumns(w), spacing: 2) {
                    ForEach(Array(all.enumerated()), id: \.element.id) { i, a in ArtistLine(rank: i + 1, artist: a, best: all.first?.plays ?? 1) }
                }
            }
        }
    }
}

private struct TimePage: View {
    let period: Taste.Period, year: Int
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.statsWidth) private var w
    var body: some View {
        let s = StatsCache.shared.stats(library, listening, period, year: year)
        let bars = StatsCache.shared.timeline(library, listening, period, year: year)
        let busiest = bars.max { $0.value < $1.value }
        let cards = LazyVGrid(columns: w >= wideScreen ? [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)] : [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
            StatCard(symbol: "clock.fill", label: "Tiempo escuchando", value: Fmt.time(s.seconds), note: StatsData.when(period, year), color: StatColor.time)
            StatCard(symbol: "play.fill", label: "Escuchas", value: "\(s.plays)", note: Fmt.count(s.songs, "canción distinta", "canciones distintas"), color: StatColor.plays)
            StatCard(symbol: "flame.fill", label: "Racha ahora", value: Fmt.count(s.streak, "día seguido", "días seguidos"), note: "Hasta hoy", color: StatColor.streak)
            StatCard(symbol: "trophy.fill", label: "Mejor racha", value: Fmt.count(s.bestStreak, "día", "días"), note: StatsData.when(period, year), color: StatColor.winner)
        }
        let chart = Panel(title: "Minutos de música", symbol: "chart.bar.fill", color: StatColor.time) {
            if let busiest, busiest.value > 0 {
                Text("Lo que más: \(busiest.label), con \(Fmt.time(busiest.value * 60)).").font(.callout).foregroundStyle(.secondary)
            }
            BarsChart(bars: bars, color: StatColor.time, unit: "Minutos", height: 260)
        }
        if w >= wideScreen {
            // Panorámica: las cifras en un cuadro de dos por dos y la gráfica a su lado.
            HStack(alignment: .top, spacing: 14) { cards.frame(width: min(760, w * 0.3)); chart }.fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 16) { cards; chart }
        }
    }
}

private struct WhenPage: View {
    let period: Taste.Period, year: Int
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.statsWidth) private var w
    var body: some View {
        let s = StatsCache.shared.stats(library, listening, period, year: year)
        let c = StatsCache.shared.clock(library, listening, period, year: year)
        VStack(alignment: .leading, spacing: 16) {
            if c.hours.allSatisfy({ $0.value == 0 }) {
                Text("\(StatsData.when(period, year)) no hay escuchas con su hora apuntada.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else if w >= wideScreen {
                // Panorámica: las dos cifras en una columna y las dos gráficas a su lado, todo en una fila.
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 14) { part(s); day(s) }.frame(width: 320)
                    hours(c.hours)
                    days(c.days).frame(width: w * 0.3)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) { part(s); day(s) }
                hours(c.hours)
                days(c.days)
            }
        }
    }

    @ViewBuilder private func part(_ s: Taste.Stats) -> some View {
        if let part = s.part { StatCard(symbol: "sun.horizon.fill", label: "Cuándo escuchas", value: part.rawValue, note: "La parte del día con más música", color: StatColor.when) }
    }
    @ViewBuilder private func day(_ s: Taste.Stats) -> some View {
        if let day = s.weekday { StatCard(symbol: "calendar", label: "Tu día", value: Fmt.weekdays(day).prefix(1).uppercased() + Fmt.weekdays(day).dropFirst(), note: "El día de la semana con más escuchas", color: StatColor.plays) }
    }
    private func hours(_ bars: [StatBar]) -> some View {
        Panel(title: "A qué hora", symbol: "clock.fill", color: StatColor.when) { BarsChart(bars: bars, color: StatColor.when, unit: "Escuchas") }
    }
    private func days(_ bars: [StatBar]) -> some View {
        Panel(title: "Qué día de la semana", symbol: "calendar", color: StatColor.plays) { BarsChart(bars: bars, color: StatColor.plays, unit: "Escuchas", height: 180) }
    }
}

private struct DiscoveriesPage: View {
    let period: Taste.Period, year: Int
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.statsWidth) private var w
    var body: some View {
        let found = StatsCache.shared.stats(library, listening, period, year: year).discoveries
        Panel(title: Fmt.count(found.count, "canción nueva", "canciones nuevas"), symbol: "sparkles", color: StatColor.discoveries) {
            if found.isEmpty { Text("\(StatsData.when(period, year)) no has descubierto canciones.").foregroundStyle(.secondary) }
            LazyVGrid(columns: listColumns(w), spacing: 2) {
                ForEach(found) { t in
                    let first = Taste.firstHeard(listening.plays[t.id]).map { "Primera vez el \(Fmt.day($0, year: true))" }
                    SongLine(track: t, note: [t.artist.isEmpty ? nil : t.artist, first].compactMap { $0 }.joined(separator: " · "), color: StatColor.discoveries, list: found)
                }
            }
        }
    }
}

private struct WinnersPage: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.statsWidth) private var w
    var body: some View {
        let winner = StatsCache.shared.winner(library, listening)
        let past = StatsCache.shared.winners(library, listening, weeks: 52)
        VStack(alignment: .leading, spacing: 20) {
            if let winner { WinnerHero(winner: winner) }
            if !past.isEmpty {
                Text("Semanas anteriores").font(.title3.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: w >= wideScreen ? 300 : 240), spacing: 14)], spacing: 14) {
                    ForEach(past) { w in WinnerTile(winner: w, list: past.map(\.track)) }
                }
            }
            if winner == nil && past.isEmpty { Text("Aún no hay ganadoras: escucha algo esta semana.").foregroundStyle(.secondary) }
        }
    }
}

private struct WinnerTile: View {
    let winner: Taste.Winner, list: [Track]
    @EnvironmentObject private var model: AppModel
    @State private var hover = false
    var body: some View {
        Button { model.play(winner.track, in: list) } label: {
            HStack(spacing: 12) {
                Artwork(track: winner.track, pixels: 200, radius: 10).frame(width: 64, height: 64)
                    .overlay {
                        if hover {
                            Image(systemName: "play.fill").foregroundStyle(.white).frame(width: 64, height: 64)
                                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Label("Semana del \(Fmt.day(winner.week))", systemImage: "trophy.fill").font(.caption.bold()).foregroundStyle(StatColor.winner)
                    Text(winner.track.title).fontWeight(.semibold).lineLimit(1)
                    Text([winner.track.artist.isEmpty ? nil : winner.track.artist, Fmt.count(winner.plays, "vez", "veces")].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [StatColor.winner.opacity(hover ? 0.26 : 0.16), .primary.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StatColor.winner.opacity(hover ? 0.5 : 0.2)) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

private struct YearPage: View {
    let year: Int
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.statsWidth) private var w
    var body: some View {
        let cache = StatsCache.shared
        let s = cache.stats(library, listening, .year, year: year)
        let top = cache.top(library, listening, .year, year: year, limit: 20)
        let artists = cache.artists(library, listening, .year, year: year)
        VStack(alignment: .leading, spacing: 18) {
            if s.plays == 0 {
                Text("Aún no hay escuchas en \(String(year)).").foregroundStyle(.secondary)
            } else {
                YearCard(year: year, song: top.first?.track, artists: s.artists)
                let wide = w >= wideScreen
                let cards = LazyVGrid(columns: wide ? Array(repeating: GridItem(.flexible(), spacing: 14), count: 3) : [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
                    StatCard(symbol: "clock.fill", label: "Tiempo escuchando", value: Fmt.time(s.seconds), note: Fmt.count(s.plays, "escucha", "escuchas"), color: StatColor.time)
                    StatCard(symbol: "music.note.list", label: "Canciones distintas", value: "\(s.songs)", note: Fmt.count(s.discoveries.count, "descubrimiento", "descubrimientos"), color: StatColor.songs)
                    StatCard(symbol: "flame.fill", label: "Mejor racha", value: Fmt.count(s.bestStreak, "día seguido", "días seguidos"), note: "Escuchando sin fallar un día", color: StatColor.streak)
                    if let part = s.part { StatCard(symbol: "sun.horizon.fill", label: "Cuándo escuchabas", value: part.rawValue, note: s.weekday.map { "Sobre todo \(Fmt.weekdays($0))" } ?? "", color: StatColor.when) }
                    if let loop = s.loop { StatCard(symbol: "repeat", label: "En bucle", value: "\(loop.times) veces en un día", note: "\(loop.track.title), el \(Fmt.day(loop.day))", color: StatColor.loop) }
                }
                let chart = Panel(title: "Minutos de música, mes a mes", symbol: "chart.bar.fill", color: StatColor.time) {
                    BarsChart(bars: cache.timeline(library, listening, .year, year: year), color: StatColor.time, unit: "Minutos")
                }
                if wide {
                    // Panorámica: las cifras y la gráfica del año en la misma fila.
                    HStack(alignment: .top, spacing: 14) { cards.frame(width: w * 0.45); chart }.fixedSize(horizontal: false, vertical: true)
                } else {
                    cards
                    chart
                }
                if w >= 820 {
                    HStack(alignment: .top, spacing: 14) { songs(top); artistsPanel(artists) }.fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 14) { songs(top); artistsPanel(artists) }
                }
            }
        }
    }
    private func songs(_ top: [Taste.Ranked]) -> some View {
        Panel(title: "Tus canciones de \(String(year))", symbol: "music.note", color: StatColor.songs) {
            VStack(spacing: 2) {
                ForEach(Array(top.enumerated()), id: \.element.id) { i, r in
                    SongLine(rank: i + 1, track: r.track, plays: r.plays, best: top.first?.plays ?? 1, color: StatColor.songs, list: top.map(\.track))
                }
            }
        }
    }
    private func artistsPanel(_ all: [StatsData.Artist]) -> some View {
        Panel(title: "Tus artistas de \(String(year))", symbol: "music.mic", color: StatColor.artists) {
            VStack(spacing: 2) {
                ForEach(Array(all.prefix(20).enumerated()), id: \.element.id) { i, a in ArtistLine(rank: i + 1, artist: a, best: all.first?.plays ?? 1) }
            }
        }
    }
}

/// Canción y artista del año, y los cinco artistas que más sonaron.
struct YearCard: View {
    let year: Int, song: Track?, artists: [Taste.ArtistCount]
    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            if let song {
                Artwork(track: song, pixels: 300, radius: 12).frame(width: 120, height: 120).shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("TU \(String(year))").font(.caption.bold()).foregroundStyle(Theme.sky)
                if let song {
                    Text("Canción del año").font(.caption).foregroundStyle(.white.opacity(0.7))
                    Text(song.title).font(.title2.bold()).lineLimit(1)
                }
                if let artist = artists.first {
                    Text("Artista del año").font(.caption).foregroundStyle(.white.opacity(0.7)).padding(.top, 4)
                    Text(artist.name).font(.title3.bold()).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if artists.count > 1 {
                VStack(alignment: .leading, spacing: 5) {
                    Text("TUS ARTISTAS").font(.caption.bold()).foregroundStyle(Theme.sky)
                    ForEach(Array(artists.enumerated()), id: \.element.id) { i, a in
                        HStack(spacing: 8) {
                            Text("\(i + 1)").font(.callout.bold()).monospacedDigit().foregroundStyle(Theme.sky).frame(width: 16, alignment: .trailing)
                            Text(a.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Fmt.count(a.plays, "vez", "veces")).font(.caption).foregroundStyle(.white.opacity(0.7)).monospacedDigit()
                        }
                    }
                }
                // Más ancho si hay sitio, para que no quede un hueco grande en medio.
                .frame(minWidth: 240, maxWidth: 420)
            }
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Theme.deep, Theme.navy, Color(red: 0.30, green: 0.12, blue: 0.50)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
