import SwiftUI
import UniformTypeIdentifiers

/// Filtra por lo escrito en «Buscar»: cualquier trozo de la canción, el artista, el grupo o el nombre del archivo.
/// Da igual mayúsculas, acentos, orden y signos: «acdc» encuentra AC/DC y «park linkin», Linkin Park.
/// Si así no sale nada, perdona una letra mal («linkn» o «likin»), dos en las palabras largas.
func matching(_ text: String, _ tracks: [Track]) -> [Track] {
    let plain = Groups.plain, letters = Groups.key
    let words = plain(text).split(whereSeparator: \.isWhitespace).map(String.init)
    guard !words.isEmpty else { return tracks }
    let all = tracks.map { t in (t, [t.title, t.artist, t.album, t.url.deletingPathExtension().lastPathComponent].map(plain)) }
    let exact = all.filter { _, fields in
        let bare = fields.map(letters)
        return words.allSatisfy { w in
            let l = letters(w)
            return fields.contains { $0.contains(w) } || (!l.isEmpty && bare.contains { $0.contains(l) })
        }
    }
    if !exact.isEmpty { return exact.map(\.0) }
    let wanted = words.map(letters).filter { !$0.isEmpty }.map(Array.init)
    guard !wanted.isEmpty else { return [] }
    return all.filter { _, fields in
        let parts = fields.flatMap { $0.split { !$0.isLetter && !$0.isNumber } }.map(Array.init)
        return wanted.allSatisfy { w in parts.contains { resembles(w, $0) } }
    }.map(\.0)
}

/// Por qué columna se ordena y hacia dónde.
struct SortOrder: Equatable {
    enum Column: String, CaseIterable { case title = "Nombre", added = "Fecha", duration = "Duración" }
    var column: Column, up: Bool

    /// Pulsar otra columna la elige; pulsar la misma le da la vuelta. La fecha empieza por lo más nuevo.
    func pressed(_ new: Column) -> SortOrder { new == column ? .init(column: column, up: !up) : .init(column: new, up: new != .added) }

    /// En las listas hay un tercer paso: volver al orden puesto a mano (nil).
    static func cycle(_ now: SortOrder?, _ column: Column) -> SortOrder? {
        let first = SortOrder(column: column, up: column != .added)
        guard let now, now.column == column else { return first }
        return now == first ? now.pressed(column) : nil
    }

    func sorted(_ tracks: [Track]) -> [Track] {
        tracks.sorted { a, b in
            let r: ComparisonResult
            switch column {
            case .title: r = a.title.localizedStandardCompare(b.title)
            case .added: r = a.added.compare(b.added)
            case .duration: r = a.duration == b.duration ? .orderedSame : a.duration < b.duration ? .orderedAscending : .orderedDescending
            }
            if r == .orderedSame { return a.id < b.id }
            return up ? r == .orderedAscending : r == .orderedDescending
        }
    }
}

extension SortOrder: RawRepresentable {
    init?(rawValue: String) {
        let parts = rawValue.split(separator: "|")
        guard parts.count == 2, let column = Column(rawValue: String(parts[0])) else { return nil }
        self.init(column: column, up: parts[1] == "sube")
    }
    var rawValue: String { column.rawValue + (up ? "|sube" : "|baja") }
}

/// Los títulos de arriba de la lista: se pulsan para ordenar y la flecha dice hacia dónde.
struct SortBar: View {
    let order: SortOrder?
    let press: (SortOrder.Column) -> Void
    /// Dónde empiezan los nombres y dónde acaban los tiempos, contando desde los bordes.
    var leading: CGFloat = 20
    var trailing: CGFloat = 20
    /// Ancho de la columna «Listas»; nil si no se enseña.
    var lists: CGFloat?

    var body: some View {
        HStack(spacing: 12) {
            button(.title)
            Spacer()
            if let lists { Text("Listas").font(.callout).foregroundStyle(.secondary).frame(width: lists, alignment: .leading) }
            button(.added).frame(width: 84, alignment: .trailing)
            button(.duration).frame(width: 78, alignment: .trailing)
        }
        .padding(.leading, leading).padding(.trailing, trailing)
    }

    private func button(_ column: SortOrder.Column) -> some View {
        let on = order?.column == column
        return Button { press(column) } label: {
            HStack(spacing: 4) {
                // La flecha va por el lado de dentro: así el título no se mueve de su columna.
                let arrow = Image(systemName: order?.up == true ? "chevron.up" : "chevron.down").font(.caption2.bold())
                if on, column != .title { arrow }
                Text(column.rawValue).fontWeight(on ? .semibold : .regular)
                if on, column == .title { arrow }
            }
            .font(.callout).foregroundStyle(on ? AnyShapeStyle(Theme.sky) : AnyShapeStyle(.secondary))
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityLabel("Ordenar por \(column.rawValue)")
        .accessibilityValue(on ? (order?.up == true ? "de menor a mayor" : "de mayor a menor") : "")
    }
}

/// Buscador de dentro de cada pantalla: filtra solo lo que se está viendo. ⌘F lleva hasta él.
struct FilterField: View {
    let prompt: String
    @Binding var text: String
    @EnvironmentObject private var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).focused($focused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Borrar búsqueda")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.primary.opacity(0.08), in: Capsule())
        .frame(minWidth: 130, maxWidth: 220)
        .onChange(of: model.findPressed) { _, _ in focused = true }
    }
}

func dayText(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "dd/MM/yyyy"
    return f.string(from: date)
}

struct ScreenHeader<Actions: View>: View {
    let title: String
    var subtitle: String?
    var rename: (() -> Void)?
    /// En las listas, su portada.
    var cover: [Track]?
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(spacing: 10) {
            if let cover {
                Mosaic(tracks: cover).frame(width: 84, height: 84).shadow(color: .black.opacity(0.35), radius: 12, y: 5).padding(.trailing, 6).allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 34, weight: .heavy)).lineLimit(1).allowsHitTesting(false)
                    if let rename { IconButton(symbol: "pencil", label: "Cambiar nombre", size: 14, action: rename) }
                }
                if let subtitle { Text(subtitle).foregroundStyle(.secondary).allowsHitTesting(false) }
            }
            Spacer()
            actions
        }
        .controlSize(.large)
        .padding(.top, 18).padding(.horizontal, 20).padding(.bottom, 4)
        .background(WindowBar())
    }
}

func countText(_ tracks: [Track]) -> String {
    let n = tracks.count, total = tracks.reduce(0) { $0 + $1.duration }
    return "\(n) \(n == 1 ? "elemento" : "elementos") · \(clockText(total))"
}

struct LibraryScreen: View {
    let kind: Track.Kind
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @AppStorage("ordenBiblioteca") private var order = SortOrder(column: .added, up: false)
    @State private var filter = ""

    var body: some View {
        let all = kind == .music ? library.music : library.videos
        let list = order.sorted(matching(filter, model.inGroup(all)))
        let name = kind == .music ? "Música" : "Vídeos"
        VStack(alignment: .leading, spacing: 10) {
            ScreenHeader(title: name, subtitle: all.isEmpty ? nil : countText(list)) {
                FilterField(prompt: "Buscar en \(name)", text: $filter)
            }
            if all.isEmpty {
                EmptyState(symbol: kind == .music ? "music.note.list" : "film.stack",
                           title: kind == .music ? "Aún no hay música" : "Aún no hay vídeos",
                           text: "Pega un enlace en «Descargar» o arrastra aquí tus archivos desde el Finder.")
            } else if list.isEmpty {
                NothingFound(text: filter)
            } else if kind == .music {
                TrackList(tracks: list, order: order) { order = order.pressed($0) }
            } else {
                VStack(spacing: 6) {
                    SortBar(order: order) { order = order.pressed($0) }
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 18)], spacing: 20) {
                            ForEach(list) { VideoCard(track: $0, list: list) }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 8)
                    }
                }
            }
        }
    }
}

/// No está aquí: si aparece en otra parte de la biblioteca, un botón lleva hasta ello.
struct NothingFound: View {
    var text = ""
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    var body: some View {
        let others = text.isEmpty ? 0 : matching(text, library.tracks).count
        VStack(spacing: 0) {
            EmptyState(symbol: "magnifyingglass", title: others > 0 ? "Aquí no está" : "Nada con ese nombre",
                       text: others > 0 ? "Pero hay \(others) en el resto de tu biblioteca." : "Prueba con otra palabra.")
            if others > 0 { Button("Buscar en todo") { model.search = text }.buttonStyle(.borderedProminent).controlSize(.large).padding(.bottom, 60) }
        }
    }
}

/// Lo que sale al escribir en el buscador de la izquierda: música y vídeos juntos.
struct SearchScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @AppStorage("ordenBiblioteca") private var order = SortOrder(column: .added, up: false)

    var body: some View {
        let list = order.sorted(matching(model.search, library.tracks))
        VStack(alignment: .leading, spacing: 10) {
            ScreenHeader(title: "Resultados", subtitle: list.isEmpty ? nil : countText(list)) { EmptyView() }
            if list.isEmpty { NothingFound() } else { TrackList(tracks: list, order: order) { order = order.pressed($0) } }
        }
    }
}

/// Lista como la de Apple Music: un clic selecciona (⌘ y ⇧ para varias), doble clic o Intro reproduce.
struct TrackList: View {
    let tracks: [Track]
    var playlist: UUID?
    /// Solo se puede mover a mano si se ve entera y en el orden de la lista.
    var movable = false
    var order: SortOrder?
    let press: (SortOrder.Column) -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var selection = Set<String>()
    /// Márgenes que macOS pone a las filas. Se miden, porque cambian con el tipo de barra de desplazamiento.
    private struct Edges: Equatable {
        var left: CGFloat = 8, right: CGFloat = 8
        init() {}
        init(_ row: CGRect, _ list: CGRect) { left = max(0, row.minX - list.minX); right = max(0, list.maxX - row.maxX) }
    }
    @State private var edges = Edges()

    var body: some View { GeometryReader { g in content(g.frame(in: .global)) } }

    private func content(_ list: CGRect) -> some View {
        // En qué listas está cada una, también la que se está viendo. La columna sale siempre que haya listas, para que no aparezca y desaparezca.
        var homes: [String: [Library.Playlist]] = [:]
        for p in library.playlists { for id in Set(p.items) { homes[id, default: []].append(p) } }
        let column: CGFloat? = library.playlists.isEmpty ? nil : min(260, max(96, list.width * 0.22))
        return VStack(spacing: 0) {
        // 100 y 44: lo que hay en la fila antes del nombre (altavoz y carátula) y después del tiempo (icono de origen).
        SortBar(order: order, press: press, leading: edges.left + 100, trailing: edges.right + 44, lists: column).padding(.top, 8)
        List(selection: $selection) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { n, track in
                TrackRow(track: track, on: player.current?.id == track.id, playing: player.playing, lists: homes[track.id] ?? [], column: column) { model.play(track, in: tracks) }
                    .background { GeometryReader { row in
                        let f = row.frame(in: .global)
                        Color.clear.onAppear { edges = Edges(f, list) }.onChange(of: f.width) { _, _ in edges = Edges(f, list) }
                    } }
                    // Si la fila está entre las seleccionadas, van todas.
                    .background(DragArea(tracks: { selection.contains(track.id) ? tracks.filter { selection.contains($0.id) } : [track] },
                                         enabled: { !model.nowPlayingOpen }).padding(.horizontal, -20).padding(.vertical, -4))
                    .listRowSeparator(.hidden)
                    // Lo que suena, en azul todo el rato. Las demás, una sí y otra no, con una franja muy suave.
                    .listRowBackground(Rectangle().fill(player.current?.id == track.id
                        ? AnyShapeStyle(LinearGradient(colors: [Theme.blue.opacity(0.62), Theme.blue.opacity(0.26)], startPoint: .leading, endPoint: .trailing))
                        : AnyShapeStyle(.white.opacity(selection.contains(track.id) ? 0.16 : n.isMultiple(of: 2) ? 0.04 : 0))))
            }
            .onInsert(of: movable ? [.alvidiTrack] : []) { place, _ in
                let ids = draggedTracks()
                Task { @MainActor in insert(ids, at: place) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: String.self) { ids in
            TrackMenu(tracks: tracks.filter { ids.contains($0.id) }, playlist: playlist)
        } primaryAction: { ids in
            if let track = tracks.first(where: { ids.contains($0.id) }) { model.play(track, in: tracks) }
        }
        // En una lista, la tecla de borrar las saca de ella sin tocar los archivos. En la biblioteca los borra, preguntando antes.
        .onDeleteCommand(perform: selection.isEmpty ? nil : {
            if playlist == nil { model.trashing = tracks.filter { selection.contains($0.id) } }
            if let playlist { library.update(playlist) { $0.items.removeAll(where: selection.contains) } }
        })
        }
    }

    /// Coloca lo arrastrado en ese hueco de la lista. Lo que ya estaba se mueve; lo que no, entra ahí.
    private func insert(_ ids: [String], at place: Int) {
        guard let playlist, !ids.isEmpty else { return }
        let old = tracks.map(\.id), moved = Set(ids)
        var new = old.filter { !moved.contains($0) }
        new.insert(contentsOf: ids, at: old.prefix(place).filter { !moved.contains($0) }.count)
        withAnimation(.snappy(duration: 0.22)) {
            library.update(playlist) { p in
                // Los que ahora no se encuentran (disco desconectado, borrados) se conservan al final.
                p.items = new + p.items.filter { !new.contains($0) }
            }
        }
    }
}

private struct TrackRow: View {
    let track: Track
    let on: Bool, playing: Bool
    let lists: [Library.Playlist], column: CGFloat?
    let play: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: playing ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(Theme.sky)
                .frame(width: 20).opacity(on ? 1 : 0).accessibilityLabel("Sonando").accessibilityHidden(!on)
            Artwork(track: track, pixels: 120, radius: 7).frame(width: 44, height: 44)
                .overlay {
                    if hover {
                        Button(action: play) {
                            Image(systemName: "play.fill").font(.system(size: 17)).foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain).accessibilityLabel("Reproducir \(track.title)")
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).fontWeight(on ? .bold : .medium).foregroundStyle(on ? AnyShapeStyle(Theme.sky) : AnyShapeStyle(.primary)).lineLimit(1)
                HStack(spacing: 5) {
                    if !track.artist.isEmpty { Text(track.artist) }
                }
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if track.kind == .video { Image(systemName: "film").foregroundStyle(.secondary).accessibilityLabel("Vídeo") }
            if let column { ListLinks(lists: lists).frame(width: column, alignment: .leading) }
            Text(dayText(track.added)).font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(width: 84, alignment: .trailing).help("Fecha en que se añadió")
            Text(clockText(track.duration)).font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(width: 78, alignment: .trailing)
            SourceIcon(source: track.source).frame(width: 20)
        }
        .padding(.vertical, 3).padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

/// El grupo de la canción: pulsarlo enseña todo lo de ese grupo.
private struct GroupLink: View {
    let track: Track
    @EnvironmentObject private var model: AppModel
    @State private var hover = false
    var body: some View {
        Button { model.show(group: track.album, like: track) } label: {
            Text(track.album).foregroundStyle(hover ? AnyShapeStyle(Theme.sky) : AnyShapeStyle(Theme.sky.opacity(0.75))).underline(hover)
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help("Ver todo lo de «\(track.album)»").accessibilityLabel("Grupo \(track.album)")
    }
}

/// Las listas en las que está una canción. Pulsar una la abre; si no caben todas, «+2».
private struct ListLinks: View {
    let lists: [Library.Playlist]
    var body: some View {
        if !lists.isEmpty {
            ViewThatFits(in: .horizontal) {
                ForEach(Array((1...min(3, lists.count)).reversed()), id: \.self) { row($0).fixedSize() }
                row(1) // ni una entera: se corta el nombre
            }
            .font(.callout).lineLimit(1)
            .help("Está en: " + lists.map(\.name).joined(separator: ", "))
        }
    }

    private func row(_ n: Int) -> some View {
        HStack(spacing: 10) {
            ForEach(lists.prefix(n)) { ListLink(list: $0) }
            if lists.count > n { MoreLists(lists: lists) { "+\(lists.count - n)" } }
        }
    }
}

/// «+3»: al pulsarlo salen todas las listas en las que está, y cada una se abre.
private struct MoreLists: View {
    let lists: [Library.Playlist]
    let label: () -> String
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Menu {
            Section("Está en \(lists.count) listas") {
                ForEach(lists) { list in Button(list.name) { model.search = ""; model.screen = .playlist(list.id) } }
            }
        } label: { Text(label()) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
        .accessibilityLabel("Ver las \(lists.count) listas")
    }
}

private struct ListLink: View {
    let list: Library.Playlist
    @EnvironmentObject private var model: AppModel
    @State private var hover = false
    var body: some View {
        Button { model.search = ""; model.screen = .playlist(list.id) } label: {
            HStack(spacing: 4) {
                Image(systemName: "music.note.list").font(.caption)
                Text(list.name).underline(hover)
            }
            .foregroundStyle(hover ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.accessibilityLabel("Lista \(list.name)")
    }
}

/// Solo sale mientras se mira un grupo: dice cuál es y se pulsa para volver a verlo todo.
struct GroupBar: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        if let group = model.group {
            Button { model.group = nil } label: {
                HStack(spacing: 7) { Text(group).fontWeight(.semibold).lineLimit(1); Image(systemName: "xmark").font(.caption.bold()).opacity(0.75) }
                    .font(.callout).foregroundStyle(.white).padding(.horizontal, 11).padding(.vertical, 4)
                    .background(Theme.blue.opacity(0.75), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).padding(.horizontal, 18).help("Volver a verlo todo").accessibilityLabel("Dejar de ver solo el grupo \(group)")
        }
    }
}

/// Disco: archivo guardado en el Mac. Nube: viene de fuera.
struct SourceIcon: View {
    let source: Track.Source
    var body: some View {
        let text = source == .local ? "Local: está guardado en tu Mac" : "En la nube"
        Image(systemName: source == .local ? "internaldrive" : "cloud").font(.callout).foregroundStyle(.secondary)
            .help(text).accessibilityLabel(text)
    }
}

struct VideoCard: View {
    let track: Track
    let list: [Track]
    @EnvironmentObject private var model: AppModel
    @State private var hover = false
    var body: some View {
        // No es un Button porque en el Mac los botones no se dejan arrastrar.
        Group {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(track: track, pixels: 640, radius: 14).aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) {
                        Text(clockText(track.duration)).font(.caption.bold()).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.6), in: Capsule()).padding(8)
                    }
                    .overlay {
                        Image(systemName: "play.fill").font(.title2).foregroundStyle(.white).padding(16)
                            .background(Theme.gradient, in: Circle()).shadow(color: .black.opacity(0.4), radius: 10, y: 3)
                            .scaleEffect(hover ? 1 : 0.7).opacity(hover ? 1 : 0)
                    }
                    .shadow(color: .black.opacity(hover ? 0.45 : 0.2), radius: hover ? 16 : 8, y: hover ? 8 : 4)
                    .scaleEffect(hover ? 1.025 : 1)
                    .animation(.snappy(duration: 0.2), value: hover)
                Text(track.title).fontWeight(.medium).lineLimit(2, reservesSpace: true)
                HStack {
                    Text([track.artist, track.album, dayText(track.added)].filter { !$0.isEmpty }.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    SourceIcon(source: track.source)
                }
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .onHover { hover = $0 }
        .onTapGesture { model.play(track, in: list) }
        .background(DragArea(tracks: { [track] }, enabled: { !model.nowPlayingOpen }))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.play(track, in: list) }
        .contextMenu { TrackMenu(tracks: [track]) }
    }
}

/// Menú del botón derecho, para una o varias.
struct TrackMenu: View {
    let tracks: [Track]
    var playlist: UUID?
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player

    var body: some View {
        if !tracks.isEmpty {
            let ids = tracks.map(\.id)
            if tracks.count == 1 {
                Button("Editar…") { model.sheet = .edit(tracks[0]) }
            }
            Button("Reproducir a continuación") { tracks.reversed().forEach { player.playNext($0) } }
            Divider()
            Menu("Añadir a una lista") {
                Button("Lista nueva…") { model.sheet = .newPlaylist(ids) }
                if !library.playlists.isEmpty { Divider() }
                ForEach(library.playlists) { p in Button(p.name) { model.add(ids, to: p) } }
            }
            if let playlist { Button("Quitar de esta lista") { library.update(playlist) { $0.items.removeAll { ids.contains($0) } } } }
            Divider()
            if tracks.count == 1, let video = tracks[0].youtube {
                Button(tracks[0].kind == .music ? "Abrir en YouTube Music" : "Abrir en YouTube") { model.openYouTube(tracks[0]) }
                Button("Copiar el enlace") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(YouTubeLink.page(video), forType: .string) }
            }
            Button("Enseñar en el Finder") { NSWorkspace.shared.activateFileViewerSelecting(tracks.map(\.url)) }
            Button("Borrar…", role: .destructive) { model.trashing = tracks }
        }
    }
}

struct PlaylistScreen: View {
    let id: UUID
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    /// Cada lista recuerda su orden, también al cerrar la app.
    @AppStorage("ordenListas") private var orders: Data = Data()
    @State private var filter = ""
    /// nil: el orden puesto a mano.
    private var order: SortOrder? {
        get { ((try? JSONDecoder().decode([String: String].self, from: orders)) ?? [:])[id.uuidString].flatMap(SortOrder.init) }
        nonmutating set {
            var all = (try? JSONDecoder().decode([String: String].self, from: orders)) ?? [:]
            all[id.uuidString] = newValue?.rawValue
            orders = (try? JSONEncoder().encode(all)) ?? orders
        }
    }

    var body: some View {
        if let playlist = library.playlists.first(where: { $0.id == id }) {
            let all = library.tracks(in: playlist)
            let found = matching(filter, model.inGroup(all))
            let list = order?.sorted(found) ?? found
            VStack(alignment: .leading, spacing: 10) {
                ScreenHeader(title: playlist.name, subtitle: countText(list), rename: { model.rename(playlist) }, cover: all) {
                    FilterField(prompt: "Buscar en la lista", text: $filter)
                    Button {
                        DJMode.shared.start(playlist.name, tracks: all, player: player)
                    } label: { Label("Modo DJ", systemImage: "opticaldisc.fill") }
                        .disabled(!all.contains { $0.kind == .music })
                        .help("Ordena la lista por ritmo y tono y la mezcla sola, sin cortes")
                    Menu {
                        PlaylistMenu(playlist: playlist)
                    } label: { Image(systemName: "ellipsis") }.menuIndicator(.hidden).fixedSize().accessibilityLabel("Más")
                }
                if all.isEmpty {
                    EmptyState(symbol: "music.note.list", title: "Lista vacía",
                               text: "Ve a Música o a Vídeos y arrastra lo que quieras hasta el nombre de la lista, a la izquierda.")
                } else if list.isEmpty { NothingFound(text: filter) } else {
                    TrackList(tracks: list, playlist: id, movable: order == nil && filter.isEmpty && model.group == nil, order: order) {
                        // Primer clic ordena, el segundo da la vuelta y el tercero deja el orden puesto a mano.
                        order = SortOrder.cycle(order, $0)
                    }
                }
            }
        }
    }
}

/// Una lista automática: no se edita a mano, se rehace sola con lo que se escucha.
struct SmartScreen: View {
    let list: Taste.Smart
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    @EnvironmentObject private var player: Player
    @State private var filter = ""
    /// nil: el orden de la propia lista.
    @State private var order: SortOrder?

    var body: some View {
        let all = Taste.smart(list, library.tracks, listening.plays)
        let found = matching(filter, all)
        let shown = order?.sorted(found) ?? found
        VStack(alignment: .leading, spacing: 10) {
            ScreenHeader(title: list.rawValue, subtitle: countText(shown), cover: all) {
                FilterField(prompt: "Buscar en la lista", text: $filter)
                Button {
                    DJMode.shared.start(list.rawValue, tracks: all, player: player)
                } label: { Label("Modo DJ", systemImage: "opticaldisc.fill") }
                    .disabled(all.isEmpty)
                    .help("Ordena la lista por ritmo y tono y la mezcla sola, sin cortes")
            }
            if all.isEmpty {
                EmptyState(symbol: list.symbol, title: "Aún no hay nada", text: list.empty)
            } else if shown.isEmpty { NothingFound(text: filter) } else {
                TrackList(tracks: shown, order: order) { order = SortOrder.cycle(order, $0) }
            }
        }
    }
}

/// Lo mismo en el menú de la lista y con el botón derecho en la barra lateral.
struct PlaylistMenu: View {
    let playlist: Library.Playlist
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Button("Cambiar nombre…") { model.rename(playlist) }
        Button("Borrar lista…", role: .destructive) { model.deleting = playlist }
    }
}
