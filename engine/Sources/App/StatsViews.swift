import SwiftUI

/// Cómo se escriben las cifras y las fechas de las estadísticas.
enum Fmt {
    static func time(_ s: Double) -> String {
        let m = Int(s / 60)
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }
    static func day(_ d: Date, year: Bool = false) -> String {
        let f = DateFormatter()
        f.calendar = Taste.calendar; f.locale = Locale(identifier: "es_ES"); f.timeZone = Taste.calendar.timeZone
        f.dateFormat = year ? "d 'de' MMMM 'de' y" : "d 'de' MMMM"
        return f.string(from: d)
    }
    /// «los lunes», «los sábados».
    static func weekdays(_ n: Int) -> String {
        let name = Taste.calendar.weekdaySymbols[(n - 1) % 7]
        return "los " + (name.hasSuffix("s") ? name : name + "s")
    }
    static func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }
}

/// Las cifras del periodo, debajo del top: tiempo, escuchas, racha, cuándo escuchas, descubrimientos, en bucle, tu nº1 y la ganadora de la semana.
struct StatsPanel: View {
    let period: Taste.Period, year: Int
    let first: Track?
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening

    var body: some View {
        let s = Taste.stats(library.tracks, listening.plays, period, year: year)
        let ever = period == .ever ? s : Taste.stats(library.tracks, listening.plays, .ever)
        let winner = Taste.winner(library.tracks, listening.plays)
        let past = Taste.winners(library.tracks, listening.plays)
        VStack(alignment: .leading, spacing: 18) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) { StatTiles(s: s, ever: ever, first: first, now: period != .year) }
            if period == .year, !s.artists.isEmpty || first != nil { YearCard(year: year, song: first, artists: s.artists) }
            if winner != nil || !past.isEmpty { Winners(winner: winner, past: past) }
        }
    }
}

/// Las tarjetas de cifras. `now`: si el periodo llega hasta hoy (la racha actual tiene sentido).
private struct StatTiles: View {
    let s: Taste.Stats, ever: Taste.Stats, first: Track?, now: Bool
    @EnvironmentObject private var listening: Listening

    var body: some View {
        StatTile(symbol: "clock", label: "Tiempo escuchando", value: Fmt.time(s.seconds), note: "En total, \(Fmt.time(ever.seconds))")
        StatTile(symbol: "play.circle", label: "Escuchas", value: "\(s.plays)", note: "\(ever.plays) en total")
        StatTile(symbol: "music.note.list", label: "Canciones distintas", value: "\(s.songs)", note: "Has escuchado \(Fmt.count(ever.songs, "canción", "canciones")) en total")
        StatTile(symbol: "flame", label: now ? "Racha" : "Mejor racha",
                 value: Fmt.count(now ? s.streak : s.bestStreak, "día seguido", "días seguidos"),
                 note: now ? "Récord: \(Fmt.count(max(s.bestStreak, s.streak), "día", "días"))" : "Días seguidos escuchando")
        if let part = s.part {
            StatTile(symbol: "sun.horizon", label: "Cuándo escuchas", value: part.rawValue, note: s.weekday.map { "Sobre todo \(Fmt.weekdays($0))" } ?? "")
        }
        if !s.discoveries.isEmpty {
            StatTile(symbol: "sparkles", label: "Descubrimientos", value: Fmt.count(s.discoveries.count, "canción nueva", "canciones nuevas"), note: "La última: \(s.discoveries[0].title)")
        }
        if let loop = s.loop {
            StatTile(symbol: "repeat", label: "En bucle", value: "\(loop.times) veces en un día", note: "\(loop.track.title), el \(Fmt.day(loop.day))")
        }
        if let first, let when = Taste.firstHeard(listening.plays[first.id]) {
            StatTile(symbol: "1.circle", label: "Tu nº1", value: first.title, note: "La escuchaste por primera vez el \(Fmt.day(when, year: true))")
        }
    }
}

struct StatTile: View {
    let symbol: String, label: String, value: String, note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: symbol).font(.caption.bold()).foregroundStyle(Theme.sky)
            Text(value).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.7)
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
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
                .frame(width: 240)
            }
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Theme.deep, Theme.navy], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// La ganadora de esta semana y las de las semanas anteriores.
private struct Winners: View {
    let winner: Taste.Winner?, past: [Taste.Winner]
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let winner {
                Button { model.play(winner.track, in: [winner.track]) } label: {
                    HStack(spacing: 14) {
                        Artwork(track: winner.track, pixels: 200, radius: 10).frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 2) {
                            Label("GANADORA DE LA SEMANA", systemImage: "trophy.fill").font(.caption.bold()).foregroundStyle(Theme.warning)
                            Text(winner.track.title).font(.title3.bold()).lineLimit(1)
                            Text("\(winner.track.artist.isEmpty ? "" : winner.track.artist + " · ")\(Fmt.count(winner.plays, "vez", "veces")) esta semana")
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !past.isEmpty {
                Text("Ganadoras de las semanas anteriores").font(.headline).padding(.top, 4)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                    ForEach(past) { w in
                        Button { model.play(w.track, in: past.map(\.track)) } label: {
                            HStack(spacing: 10) {
                                Artwork(track: w.track, pixels: 120, radius: 7).frame(width: 40, height: 40)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Semana del \(Fmt.day(w.week))").font(.caption).foregroundStyle(.secondary)
                                    Text(w.track.title).fontWeight(.medium).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(8)
                            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("\(w.track.title): \(Fmt.count(w.plays, "vez", "veces"))")
                    }
                }
            }
        }
    }
}

/// Todas tus estadísticas, año a año: lo que queda guardado para siempre.
struct AllStatsSheet: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ever = Taste.stats(library.tracks, listening.plays, .ever)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tus estadísticas").font(.title2.bold())
                    Text("Desde siempre: \(Fmt.count(ever.plays, "escucha", "escuchas")), \(Fmt.count(ever.songs, "canción", "canciones")) y \(Fmt.time(ever.seconds)) de música.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    ForEach(Taste.years(listening.plays), id: \.self) { year in YearSection(year: year) }
                }
                .padding(20)
            }
        }
        .frame(minWidth: 720, idealWidth: 820, minHeight: 560, idealHeight: 760)
    }
}

private struct YearSection: View {
    let year: Int
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening

    var body: some View {
        let s = Taste.stats(library.tracks, listening.plays, .year, year: year)
        let top = Taste.top(library.tracks, listening.plays, .year, year: year)
        VStack(alignment: .leading, spacing: 14) {
            Text(String(year)).font(.title.bold())
            if s.plays == 0 {
                Text("Aún no hay escuchas en \(String(year)).").foregroundStyle(.secondary)
            } else {
                YearCard(year: year, song: top.first?.track, artists: s.artists)
                if !top.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Tus canciones de \(String(year))").font(.headline)
                        ForEach(Array(top.enumerated()), id: \.element.id) { i, r in
                            HStack(spacing: 10) {
                                Text("\(i + 1)").font(.callout.bold()).monospacedDigit().foregroundStyle(Theme.sky).frame(width: 18, alignment: .trailing)
                                Artwork(track: r.track, pixels: 120, radius: 6).frame(width: 34, height: 34)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(r.track.title).fontWeight(.medium).lineLimit(1)
                                    if !r.track.artist.isEmpty { Text(r.track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                Spacer()
                                Text(Fmt.count(r.plays, "vez", "veces")).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                    StatTile(symbol: "clock", label: "Tiempo escuchando", value: Fmt.time(s.seconds), note: Fmt.count(s.plays, "escucha", "escuchas"))
                    StatTile(symbol: "music.note.list", label: "Canciones distintas", value: "\(s.songs)", note: Fmt.count(s.discoveries.count, "descubrimiento", "descubrimientos"))
                    StatTile(symbol: "flame", label: "Mejor racha", value: Fmt.count(s.bestStreak, "día seguido", "días seguidos"), note: "Escuchando sin fallar un día")
                    if let part = s.part { StatTile(symbol: "sun.horizon", label: "Cuándo escuchabas", value: part.rawValue, note: s.weekday.map { "Sobre todo \(Fmt.weekdays($0))" } ?? "") }
                    if let loop = s.loop { StatTile(symbol: "repeat", label: "En bucle", value: "\(loop.times) veces en un día", note: "\(loop.track.title), el \(Fmt.day(loop.day))") }
                }
            }
        }
    }
}
