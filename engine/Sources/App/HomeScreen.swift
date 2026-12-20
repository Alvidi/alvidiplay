import SwiftUI

/// Lo primero que se ve: lo tuyo a mano y puertas a música nueva.
struct HomeScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @State private var turn = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0

    var body: some View {
        let recent = Taste.recent(library.tracks, listening.plays), top = Taste.favorites(library.music, listening.plays)
        let new = library.tracks.sorted { $0.added > $1.added }
        let ideas = Taste.ideas(library.tracks, listening.plays, turn: turn)
        VStack(alignment: .leading, spacing: 10) {
            ScreenHeader(title: "Inicio") { EmptyView() }
            if library.tracks.isEmpty {
                EmptyState(symbol: "music.note.house", title: "Aquí verás tu música", text: "Busca algo en «YouTube Music» y descárgalo, o arrastra aquí tus archivos desde el Finder.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        TidySection()
                        part("YouTube Music") {
                            Button("Sincronizar listas…") { model.sheet = .sync }
                            Button("Abrir") { model.screen = .browse }
                        }
                        if !ideas.isEmpty { section("Para descubrir", more: { turn += 1 }) {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) { ForEach(ideas) { IdeaCard(idea: $0) } }
                        } }
                        part("Tu biblioteca") { Button("Abrir") { model.screen = .music } }.padding(.top, 10)
                        if !recent.isEmpty { section("Volver a escuchar") { TileRow(tracks: recent) } }
                        if top.count > 2 { section("Lo que más escuchas") { TileRow(tracks: top) } }
                        section("Recién añadido") { TileRow(tracks: new) }
                    }
                    .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 16)
                }
            }
        }
    }

    private func part(_ title: String, @ViewBuilder _ actions: () -> some View) -> some View {
        HStack { Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader); Spacer(); actions() }.padding(.bottom, -12)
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

/// Una sola fila con las que quepan, sin desplazar a los lados: ese gesto ya es ir atrás y adelante.
private struct TileRow: View {
    let tracks: [Track]
    @State private var width: CGFloat = 800
    var body: some View {
        let n = max(2, Int((width + 16) / (140 + 16))), side = max((width - CGFloat(n - 1) * 16) / CGFloat(n), 10)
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

/// «Por ordenar»: lo recién bajado con el nombre, el artista y el grupo que propone AlvidiPlay.
struct TidySection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var downloader: Downloader
    @State private var saving = false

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
                // Con muchas de golpe, las demás van saliendo al resolver estas.
                ForEach(all.prefix(4)) { row($0) }
                if all.count > 4 { Text("Y \(all.count - 4) más").font(.callout).foregroundStyle(.secondary) }
            }
            .padding(14).glass(18).disabled(saving)
        }
    }

    private func row(_ p: Downloader.Proposal) -> some View {
        HStack(spacing: 12) {
            Artwork(track: p.track, pixels: 120, radius: 7).frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.tags.title).fontWeight(.medium).lineLimit(1).help("Ahora: \(p.track.title)")
                HStack(spacing: 8) {
                    if !p.tags.artist.isEmpty { Text(p.tags.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                    Text(p.tags.album.isEmpty ? "Sin grupo" : p.tags.album).font(.caption.weight(.medium)).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Theme.blue.opacity(p.tags.album.isEmpty ? 0.1 : 0.35), in: Capsule())
                }
            }
            Spacer()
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
