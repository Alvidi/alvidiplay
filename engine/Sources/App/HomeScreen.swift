import SwiftUI

/// Lo primero que se ve: destacados, ideas de YouTube Music, tu top con tus estadísticas, lo nuevo y tus listas.
struct HomeScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @State private var turn = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
    @AppStorage("inicio.periodo") private var period: Taste.Period = .month
    @AppStorage("inicio.año") private var year = Taste.calendar.component(.year, from: Date())
    @State private var width: CGFloat = 1040

    var body: some View {
        // Todo sale de las cuentas guardadas: al cambiar el ancho de la ventana no se rehace nada.
        let cache = StatsCache.shared, years = cache.years(library, listening)
        let new = cache.newest(library, listening)
        let ideas = cache.ideas(library, listening, turn: turn)
        let mix = cache.weekMix(library, listening)
        let year = StatsScreen.year(self.year, years)
        let top = cache.top(library, listening, period, year: year)
        let summary = cache.summary(library, listening, period, year: year)
        // El ancho del contenido: en una pantalla panorámica cada bloque se reparte mejor.
        let w = max(width - 40, 300), wide = w >= wideScreen
        VStack(alignment: .leading, spacing: 10) {
            ScreenHeader(title: "Inicio") { EmptyView() }
            if library.tracks.isEmpty {
                EmptyState(symbol: "music.note.house", title: "Aquí verás tu música", text: "Busca algo en «YouTube Music» y descárgalo, o arrastra aquí tus archivos desde el Finder.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        section("Destacado para ti") {
                            HStack(spacing: 16) { MixCard(tracks: mix, covers: wide ? max(0, min(8, Int(((w - 16) / 2 - 640) / 116))) : 0); ChartsCard() }.frame(height: wide ? 260 : 230)
                        }
                        if !ideas.isEmpty { section("Para descubrir en YouTube Music", more: { turn += 1 }) {
                            // En una panorámica, todas las ideas en una sola fila en vez de media fila vacía.
                            LazyVGrid(columns: wide ? Array(repeating: GridItem(.flexible(), spacing: 14), count: min(ideas.count, max(1, Int((w + 14) / 264)))) : [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) { ForEach(ideas) { IdeaCard(idea: $0) } }
                        } }
                        if !listening.plays.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Text("Tu top").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                                    Spacer()
                                    if period == .year { Chips(items: years, selection: Binding(get: { year }, set: { self.year = $0 })) { String($0) } }
                                    Chips(items: Taste.Period.allCases, selection: $period) { $0.rawValue }
                                }
                                TopList(rows: top, summary: summary, period: period, year: year, wide: wide)
                                // Las demás cifras van en su propia pantalla: el Inicio queda ordenado. En una panorámica va al lado del top.
                                if !wide { StatsEntry() }
                            }
                        }
                        section("Recién añadido") { TileRow(tracks: new) }
                        if !library.playlists.isEmpty { section("Tus listas") { PlaylistRow(width: w) } }
                    }
                    .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 16)
                }
                .measureWidth($width)
            }
        }
    }

    private func section(_ title: String, more: (() -> Void)? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                if let more { IconButton(symbol: "arrow.clockwise", label: "Otras ideas", size: 12, action: more) }
            }
            content()
        }
    }
}

/// Cuántas carátulas caben en una fila: en una pantalla panorámica, algo más grandes para que no queden diminutas.
private func tileCount(_ width: CGFloat) -> Int {
    max(2, Int((width + 16) / ((width >= wideScreen ? 190 : 140) + 16)))
}

/// Una sola fila con las que quepan, sin desplazar a los lados: ese gesto ya es ir atrás y adelante.
private struct TileRow: View {
    let tracks: [Track]
    @State private var width: CGFloat = 800
    var body: some View {
        let n = tileCount(width), side = max((width - CGFloat(n - 1) * 16) / CGFloat(n), 10)
        // La fila va encima de un hueco que no depende de ella: si contara para el ancho, al encoger la ventana empujaría todo hacia fuera.
        Color.clear.frame(maxWidth: .infinity).frame(height: side + 48)
            .background { GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, new in width = new } } }
            .overlay(alignment: .topLeading) {
                HStack(alignment: .top, spacing: 16) { ForEach(tracks.prefix(n)) { Tile(track: $0, list: tracks).frame(width: side) } }.fixedSize()
            }
    }
}

private struct Tile: View {
    let track: Track
    let list: [Track]
    @EnvironmentObject private var model: AppModel
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Artwork(track: track, pixels: 400, radius: 12).aspectRatio(1, contentMode: .fit)
                .overlay {
                    Image(systemName: "play.fill").foregroundStyle(.white).padding(13)
                        .background(Theme.gradient, in: Circle()).shadow(color: .black.opacity(0.4), radius: 10, y: 3)
                        .scaleEffect(hover ? 1 : 0.7).opacity(hover ? 1 : 0)
                }
                .shadow(color: .black.opacity(hover ? 0.45 : 0.25), radius: hover ? 14 : 8, y: hover ? 7 : 4)
                .scaleEffect(hover ? 1.025 : 1)
                .animation(.snappy(duration: 0.2), value: hover)
            Text(track.title).fontWeight(.medium).lineLimit(1).padding(.top, 2)
            Text(track.artist.isEmpty ? track.album : track.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.play(track, in: list) }
        .background(DragArea(tracks: { [track] }, enabled: { !model.nowPlayingOpen }))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.play(track, in: list) }
        .contextMenu { TrackMenu(tracks: [track]) }
        .help(track.title)
    }
}

private struct IdeaCard: View {
    let idea: Taste.Idea
    @EnvironmentObject private var model: AppModel
    @State private var hover = false
    var body: some View {
        Button { model.openYouTube(idea.url) } label: {
            HStack(spacing: 12) {
                Artwork(track: idea.track, pixels: 200, radius: 9).frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 2) {
                    Text(idea.text).font(.caption).foregroundStyle(.secondary)
                    Text(idea.title).fontWeight(.semibold).lineLimit(1)
                    Text(idea.why).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.callout.bold()).foregroundStyle(Theme.sky).opacity(hover ? 1 : 0.5)
            }
            .padding(10).frame(height: 80)
            .background(.primary.opacity(hover ? 0.13 : 0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

/// «Por ordenar», en Descargar: lo recién bajado con el nombre y el artista que propone AlvidiPlay.
struct TidySection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var downloader: Downloader
    @State private var saving = false
    @State private var more = false

    var body: some View {
        let all = downloader.proposals
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Por ordenar").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                    if all.count > 1 { Button("Usar todas") { use(all) } }
                }
                ForEach(all.prefix(4)) { row($0) }
                // Las demás se despliegan debajo, en una zona con su propio scroll, para que no ocupen toda la pantalla.
                if all.count > 4 {
                    if more {
                        ScrollView { LazyVStack(alignment: .leading, spacing: 8) { ForEach(all.dropFirst(4)) { row($0) } } }
                            .frame(height: CGFloat(min(all.count - 4, 6)) * 50)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    Button(more ? "Ver menos" : "Ver más (\(all.count - 4))") { withAnimation(.snappy) { more.toggle() } }
                        .buttonStyle(.link)
                }
            }
            .padding(14).glass(18).disabled(saving)
        }
    }

    private func row(_ p: Downloader.Proposal) -> some View {
        HStack(spacing: 12) {
            Artwork(track: p.track, pixels: 120, radius: 7).frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.tags.title).fontWeight(.medium).lineLimit(1).help("Ahora: \(p.track.title)")
                if !p.tags.artist.isEmpty { Text(p.tags.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if let id = p.track.youtube, let url = URL(string: YouTubeLink.page(id)) {
                Link(destination: url) { Image(systemName: "link") }.help("De dónde salió: \(url.absoluteString)")
                    .contextMenu { Button("Copiar el enlace") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString, forType: .string) } }
                    .accessibilityLabel("Abrir el vídeo de YouTube del que salió")
            }
            Button("Usar") { use([p]) }.buttonStyle(.borderedProminent)
            Button("Cambiar…") { model.sheet = .edit(p.track, p.tags) }
            IconButton(symbol: "xmark", label: "Dejarla como está", size: 11) { downloader.settle(p.job) }
        }
    }

    private func use(_ all: [Downloader.Proposal]) {
        saving = true
        Task { await model.tidy(all); saving = false }
    }
}

/// «Tu mezcla de la semana»: lo que más escuchas con lo que tenías olvidado.
private struct MixCard: View {
    let tracks: [Track]
    /// En una pantalla panorámica, carátulas de la mezcla al lado para llenar la tarjeta.
    var covers = 0
    @EnvironmentObject private var model: AppModel
    var body: some View {
        let big = covers > 0
        HStack(spacing: 20) {
            Mosaic(tracks: tracks, radius: 12, pixels: 300).frame(width: big ? 200 : 170, height: big ? 200 : 170).shadow(color: .black.opacity(0.35), radius: 12, y: 5)
            VStack(alignment: .leading, spacing: 6) {
                Text("TU BIBLIOTECA").font(.caption.bold()).foregroundStyle(Theme.sky)
                Text("Tu mezcla de la semana").font(.title2.bold()).lineLimit(2)
                Text("Lo que más escuchas, mezclado con canciones que tenías olvidadas.").foregroundStyle(.secondary).lineLimit(3)
                Button { if let first = tracks.first { model.play(first, in: tracks) } } label: {
                    Label("Reproducir", systemImage: "play.fill").padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(tracks.isEmpty).padding(.top, 6)
            }
            .frame(maxWidth: big ? 340 : nil, alignment: .leading)
            Spacer(minLength: 0)
            if big {
                HStack(spacing: 12) {
                    ForEach(Array(tracks.dropFirst(4).prefix(covers))) { t in
                        Artwork(track: t, pixels: 240, radius: 10).frame(width: 104, height: 104).shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                            .onTapGesture { model.play(t, in: tracks) }.help(t.title)
                    }
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Theme.deep, Theme.navy], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Puerta a las listas oficiales de YouTube Music, que se abren en la pestaña de dentro de la app.
private struct ChartsCard: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("YOUTUBE MUSIC · LISTAS OFICIALES").font(.caption.bold()).foregroundStyle(Color(red: 1, green: 0.72, blue: 0.68))
            Spacer(minLength: 0)
            Text("Lo más escuchado").font(.title.bold())
            Text("Los tops de YouTube Music: escucha y descarga lo que te guste.").foregroundStyle(.white.opacity(0.8)).lineLimit(2)
            HStack(spacing: 10) {
                Button("Ver el top") { open("https://music.youtube.com/charts") }.buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                Button("Novedades") { open("https://music.youtube.com/new_releases") }.buttonStyle(.bordered)
            }
            .controlSize(.large).padding(.top, 4)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(red: 0.36, green: 0.11, blue: 0.15), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    private func open(_ address: String) { if let url = URL(string: address) { model.openYouTube(url) } }
}

/// Tu top: tus canciones más escuchadas y, al lado, el resumen del periodo.
private struct TopList: View {
    let rows: [Taste.Ranked]
    let summary: Taste.Summary
    let period: Taste.Period
    let year: Int
    var wide = false
    var body: some View {
        if wide {
            // Panorámica: al lado del top, el resumen y la entrada a tus estadísticas.
            HStack(alignment: .top, spacing: 20) {
                list
                VStack(spacing: 14) { SummaryCard(summary: summary, period: period, year: year); StatsEntry() }.frame(width: 520)
            }
        } else {
            // Con la ventana estrecha, el resumen pasa debajo en vez de empujar hacia fuera.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) { list.frame(minWidth: 460); SummaryCard(summary: summary, period: period, year: year).frame(width: 230) }
                VStack(alignment: .leading, spacing: 14) { list; SummaryCard(summary: summary, period: period, year: year).frame(maxWidth: 360) }
            }
        }
    }

    private var list: some View {
            VStack(spacing: 0) {
                if rows.isEmpty {
                    Text(period == .week ? "Esta semana aún no has escuchado nada." : period == .month ? "Este mes aún no has escuchado nada." : period == .ever ? "Aún no has escuchado ninguna canción." : "En \(String(year)) no escuchaste nada.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
                }
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    TopRow(rank: i + 1, row: row, best: rows.first?.plays ?? 1, list: rows.map(\.track))
                    if i < rows.count - 1 { Divider() }
                }
            }
            .frame(maxWidth: .infinity)
    }
}

private struct TopRow: View {
    let rank: Int, row: Taste.Ranked, best: Int, list: [Track]
    @EnvironmentObject private var model: AppModel
    @State private var hover = false
    var body: some View {
        HStack(spacing: 14) {
            Text("\(rank)").font(.title3.bold()).monospacedDigit().foregroundStyle(Theme.sky).frame(width: 26, alignment: .trailing)
            Artwork(track: row.track, pixels: 120, radius: 7).frame(width: 44, height: 44)
                .overlay {
                    // Como en el resto de listas: al pasar el ratón, el play encima de la carátula.
                    if hover {
                        Button { model.play(row.track, in: list) } label: {
                            Image(systemName: "play.fill").font(.system(size: 17)).foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain).accessibilityLabel("Reproducir \(row.track.title)")
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.track.title).fontWeight(.medium).lineLimit(1)
                Text(row.track.artist.isEmpty ? row.track.album : row.track.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 120, idealWidth: 260, maxWidth: 420, alignment: .leading)
            ProgressView(value: Double(row.plays), total: Double(max(best, 1))).tint(Theme.sky).frame(minWidth: 40, maxWidth: .infinity)
            Text(row.plays == 1 ? "1 vez" : "\(row.plays) veces").font(.callout).foregroundStyle(.secondary).monospacedDigit().frame(width: 70, alignment: .trailing)
            move.frame(width: 60, alignment: .trailing)
        }
        .padding(.vertical, 8).padding(.horizontal, 6)
        .background(.primary.opacity(hover ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.play(row.track, in: list) }
        .background(DragArea(tracks: { [row.track] }, enabled: { !model.nowPlayingOpen }))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.play(row.track, in: list) }
        .contextMenu { TrackMenu(tracks: [row.track]) }
    }

    @ViewBuilder private var move: some View {
        switch row.move {
        case .up(let n): Label("\(n)", systemImage: "arrow.up").font(.caption.bold()).foregroundStyle(.green).accessibilityLabel("Sube \(n)")
        case .down(let n): Label("\(n)", systemImage: "arrow.down").font(.caption.bold()).foregroundStyle(.orange).accessibilityLabel("Baja \(n)")
        case .same: Text("=").font(.caption.bold()).foregroundStyle(.secondary).accessibilityLabel("Igual")
        case .new: Text("NUEVA").font(.caption2.bold()).foregroundStyle(Theme.sky)
        }
    }
}

private struct SummaryCard: View {
    let summary: Taste.Summary, period: Taste.Period, year: Int
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(period == .week ? "TU SEMANA" : period == .month ? "TU MES" : period == .year ? "TU \(String(year))" : "DESDE EL PRINCIPIO").font(.caption.bold()).foregroundStyle(Theme.sky)
            item("Artista favorito", summary.artist ?? "—")
            if let list = summary.playlist {
                Button { model.screen = .playlist(list.id) } label: { item("Lista más puesta", list.name) }.buttonStyle(.plain)
            } else { item("Lista más puesta", "—") }
            item("Tiempo escuchando", Fmt.time(summary.seconds))
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    private func item(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Tus listas, con su portada de cuatro carátulas.
private struct PlaylistRow: View {
    let width: CGFloat
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    var body: some View {
        let byID = Dictionary(library.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Las mismas columnas que «Recién añadido»: llenan todo el ancho, sin huecos entre portadas.
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: tileCount(width)), alignment: .leading, spacing: 16) {
            ForEach(library.playlists) { list in
                let items = list.items.compactMap { byID[$0] }
                Button { model.screen = .playlist(list.id) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Mosaic(tracks: items, radius: 12).aspectRatio(1, contentMode: .fit)
                        Text(list.name).fontWeight(.medium).lineLimit(1).padding(.top, 2)
                        Text(items.count == 1 ? "1 canción" : "\(items.count) canciones").font(.callout).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
