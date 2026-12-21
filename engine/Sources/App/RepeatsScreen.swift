import SwiftUI

/// Las canciones que parecen la misma. Se escucha cada una, se elige con cuál quedarse y las otras van a la Papelera, preguntando antes.
struct RepeatsScreen: View {
    @ObservedObject var repeats: Repeats

    var body: some View {
        let groups = repeats.groups
        VStack(alignment: .leading, spacing: 10) {
            ScreenHeader(title: "Repetidas", subtitle: groups.isEmpty ? nil
                         : groups.count == 1 ? "Un grupo que parece la misma canción" : "\(groups.count) grupos que parecen la misma canción") { EmptyView() }
            if groups.isEmpty {
                EmptyState(symbol: "checkmark.circle", title: "No hay repetidas",
                           text: "Ninguna canción se parece a otra en nombre, artista y duración, ni salen del mismo vídeo de YouTube.")
            } else {
                // Una columna en un portátil; en pantallas anchas, varias, para no estirar cada tarjeta de lado a lado.
                // Se cuentan a mano: con «adaptive» de 760, en una ventana estrecha la tarjeta no cabía y se salía por los lados.
                GeometryReader { g in
                    let n = max(1, Int((g.size.width - 40 + 14) / (760 + 14)))
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: n), spacing: 14) {
                            ForEach(groups) { RepeatCard(group: $0, repeats: repeats) }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 8)
                    }
                }
            }
        }
    }
}

private struct RepeatCard: View {
    let group: Duplicates.Group
    let repeats: Repeats
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(group.reason, systemImage: group.reason.hasPrefix("Del") ? "play.rectangle" : "equal.circle")
                    .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("No son repetidas") { withAnimation(.snappy) { repeats.notRepeated(group) } }
                    .help("No vuelven a salir aquí")
            }
            ForEach(group.tracks) { track in row(track) }
        }
        .padding(14)
        .glass(18)
    }

    private func row(_ track: Track) -> some View {
        let on = player.current?.id == track.id
        let lists = library.playlists.filter { $0.items.contains(track.id) }.map(\.name)
        return HStack(spacing: 12) {
            Button {
                on ? player.toggle() : model.play(track, in: group.tracks)
            } label: {
                Artwork(track: track, pixels: 120, radius: 7).frame(width: 44, height: 44)
                    .overlay {
                        Image(systemName: on && player.playing ? "pause.fill" : "play.fill").font(.system(size: 16)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(on && player.playing ? "Pausar \(track.title)" : "Escuchar \(track.title)")
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).fontWeight(.medium).foregroundStyle(on ? AnyShapeStyle(Theme.sky) : AnyShapeStyle(.primary)).lineLimit(1)
                Text([track.artist, track.url.lastPathComponent].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if !lists.isEmpty { Text("En: " + lists.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Text(dayText(track.added)).font(.callout).monospacedDigit().foregroundStyle(.secondary).help("Fecha en que se añadió")
            Text(clockText(track.duration)).font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
            Button("Quedarme con esta") { model.keep(track, of: group) }
                .help(group.tracks.count == 2 ? "La otra va a la Papelera; antes te pregunto" : "Las demás van a la Papelera; antes te pregunto")
        }
        .contextMenu { TrackMenu(tracks: [track]) }
    }
}
