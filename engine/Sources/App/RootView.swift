import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var tool: DownloadTool
    @State private var filesOver = false

    var body: some View {
        ZStack {
            Backdrop()
            if library.ready { main.accessibilityHidden(model.nowPlayingOpen) } else { Welcome() }
            if model.nowPlayingOpen, player.current != nil {
                NowPlaying().transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.4), value: model.nowPlayingOpen)
        .onChange(of: player.current == nil) { _, empty in if empty { model.nowPlayingOpen = false } }
        .alert("AlvidiPlay", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("Vale") {}
        } message: { Text(model.alert ?? "") }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .edit(let track, let idea): EditSheet(track: track, idea: idea)
            case .newPlaylist(let ids): NameSheet(heading: "Lista nueva", button: "Crear", name: "") { model.search = ""; model.screen = .playlist(library.addPlaylist($0, items: ids)) }
            case .rename(let name, let done): NameSheet(heading: "Cambiar nombre", button: "Guardar", name: name, done: done)
            }
        }
        .confirmationDialog("¿Borrar la lista «\(model.deleting?.name ?? "")»?", isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }),
                            presenting: model.deleting) { list in
            Button("Borrar lista", role: .destructive) {
                if model.screen == .playlist(list.id) { model.screen = .music }
                library.removePlaylist(list.id)
            }
        } message: { _ in Text("Las canciones no se borran, solo la lista.") }
        .confirmationDialog(model.trashing.count == 1 ? "¿Borrar «\(model.trashing[0].title)»?" : "¿Borrar \(model.trashing.count) elementos?",
                            isPresented: Binding(get: { !model.trashing.isEmpty }, set: { if !$0 { model.trashing = []; model.keeping = nil } }), presenting: model.trashing) { tracks in
            let keep = model.keeping
            Button("Borrar", role: .destructive) { tracks.forEach { model.trash($0, keeping: keep) } }
        } message: { tracks in
            Text("Se va de AlvidiPlay y \(tracks.count == 1 ? "el archivo pasa" : "los archivos pasan") a la Papelera del Mac."
                 + (model.keeping.map { " En tus listas, su sitio lo ocupa «\($0.title)»." } ?? ""))
        }
        .onChange(of: library.saveError) { _, error in if let error { model.alert = "No he podido guardar tus listas: \(error)"; library.saveError = nil } }
        .task {
            // Mientras la app está abierta, mira cada hora si toca la revisión diaria del descargador.
            while !Task.isCancelled {
                await tool.checkForUpdate()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// YouTube ocupa todo el sitio: sin reproductor ni márgenes.
    private var wide: Bool { model.screen == .browse && model.search.isEmpty }

    private var main: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 206)
            VStack(spacing: wide ? 0 : 10) {
                UpdateBanner().padding(.horizontal, 14).padding(.top, wide ? 12 : 0)
                Group {
                    if !model.search.isEmpty { SearchScreen() } else {
                    switch model.screen {
                    case .home: HomeScreen()
                    case .music: LibraryScreen(kind: .music).id(Track.Kind.music)
                    case .videos: LibraryScreen(kind: .video).id(Track.Kind.video)
                    case .playlist(let id): PlaylistScreen(id: id).id(id)
                    case .smart(let list): SmartScreen(list: list).id(list)
                    case .browse: BrowserScreen(browser: model.browser)
                    case .download: DownloadScreen().padding(.horizontal, 14)
                    case .appleMusic: AppleMusicSheet().padding(.horizontal, 14)
                    case .options: OptionsScreen().padding(.horizontal, 14)
                    case .repeats: RepeatsScreen(repeats: model.repeats)
                    case .stats(let page): StatsScreen(page: page).id(page)
                    }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .acceptsFiles($filesOver) { urls in Task { await model.importFiles(urls) } }
                .overlay {
                    if filesOver || model.importing {
                        Label(model.importing ? "Copiando…" : "Suelta para añadir", systemImage: "plus.circle.fill").font(.title2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 24).padding(.vertical, 16).background(Theme.blue, in: Capsule()).shadow(radius: 14).allowsHitTesting(false)
                    }
                }
                DJBar()
                if !wide { PlayerBar() }
            }
            .padding(.vertical, wide ? 0 : 12)
        }
        .ignoresSafeArea(edges: .top)
        // Aquí y no en la barra del DJ: esa barra no existe hasta que el DJ arranca, y la hoja con ella tampoco.
        .background(DJSetupHost())
    }
}

/// Primera vez: pregunta dónde va la carpeta. También sale si la carpeta ha desaparecido.
struct Welcome: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library

    var body: some View {
        VStack(spacing: 18) {
            if library.folderMissing {
                Image(systemName: "externaldrive.badge.questionmark").font(.system(size: 58)).foregroundStyle(Theme.gradient)
            } else {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 128, height: 128).accessibilityHidden(true)
            }
            Text(library.folderMissing ? "No encuentro tu carpeta" : "Bienvenido a AlvidiPlay").font(.largeTitle.bold())
            Text(library.folderMissing
                 ? "Debería estar en \(library.root?.path ?? ""). Si está en un disco externo, conéctalo."
                 : "¿Dónde quieres guardar tu música y tus vídeos? Dentro crearé dos carpetas: «Música» y «Vídeo».")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
            HStack {
                if library.folderMissing { Button("Volver a mirar") { library.retry() }.controlSize(.large) }
                Button(library.folderMissing ? "Elegir otra…" : "Elegir carpeta…") { model.chooseFolder() }
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }
        .padding(44)
        .glass(28)
    }
}

struct Sidebar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var downloader: Downloader
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Buscar en todo", text: $model.search).textFieldStyle(.plain).focused($searching)
                    .onExitCommand { model.search = "" }
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Borrar búsqueda")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.primary.opacity(0.07), in: Capsule())
            .padding(.bottom, 12)
            // ⌘F va al buscador de la pantalla; donde no hay, a este.
            .onChange(of: model.findPressed) { _, _ in
                if case .stats = model.screen { searching = true; return }
                if !model.search.isEmpty || [.home, .browse, .download, .appleMusic, .options, .repeats].contains(model.screen) { searching = true }
            }

            SidebarRow(screen: .home, title: "Inicio", symbol: "house")
            heading("Biblioteca").padding(.top, 14)
            SidebarRow(screen: .music, title: "Música", symbol: "music.note", count: library.music.count)
            SidebarRow(screen: .videos, title: "Vídeos", symbol: "play.rectangle", count: library.videos.count)
            RepeatsRow(repeats: model.repeats)
            heading("YouTube").padding(.top, 14)
            SidebarRow(screen: .browse, title: "YouTube Music", symbol: "play.circle")
            SidebarRow(screen: .download, title: "Descargar", symbol: "arrow.down.circle", count: downloader.jobs.filter(\.active).count)
            AppleMusicProgress().padding(.top, 2)
            HStack {
                heading("Listas")
                Spacer()
                IconButton(symbol: "plus", label: "Lista nueva", size: 11) { model.sheet = .newPlaylist([]) }
            }
            .padding(.top, 8)
            ScrollView {
                VStack(spacing: 4) {
                    SmartRows()
                    PlaylistStack()
                }
            }
            .frame(maxHeight: .infinity)
            SidebarRow(screen: .options, title: "Opciones", symbol: "gearshape")
            // Como en AlvidiNote: quién la hace y qué versión es.
            VStack(alignment: .leading, spacing: 1) {
                Text("AlvidiPlay " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                Text("Made by Alvidi")
            }
            .font(.system(size: 10)).foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.top, 4)
            .accessibilityElement(children: .combine)
        }
        .padding(12)
        .padding(.top, 34) // sitio para los botones de la ventana
        .frame(maxHeight: .infinity)
        .background(alignment: .top) { WindowBar().frame(height: 40) }
        // Pegada al borde y sin marco: los botones de la ventana quedan dentro del cristal.
        .background(.ultraThinMaterial)
        .overlay(alignment: .trailing) { Rectangle().fill(.white.opacity(0.07)).frame(width: 1) }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal, 10)
    }
}

/// Solo sale si hay repetidas (o si se está mirando esa pantalla).
private struct RepeatsRow: View {
    @ObservedObject var repeats: Repeats
    @EnvironmentObject private var model: AppModel
    var body: some View {
        if !repeats.groups.isEmpty || model.screen == .repeats {
            SidebarRow(screen: .repeats, title: "Repetidas", symbol: "square.on.square", count: repeats.groups.count)
        }
    }
}

private struct SidebarRow: View {
    let screen: AppModel.Screen
    let title: String, symbol: String
    var count = 0
    /// En las listas con algo dentro, la carátula de la primera canción en vez del icono.
    var cover: Track?
    @EnvironmentObject private var model: AppModel
    @State private var hover = false

    var body: some View {
        // Las estadísticas son parte del Inicio; Apple Music, de Descargar.
        let here: Bool = {
            if case .stats = model.screen { return screen == .home }
            if model.screen == .appleMusic { return screen == .download }
            return model.screen == screen
        }()
        let on = here && model.search.isEmpty
        Button { model.search = ""; model.screen = screen } label: {
            HStack(spacing: 10) {
                if let cover { Artwork(track: cover, pixels: 120, radius: 5).frame(width: 20, height: 20).padding(.vertical, -2) }
                else { Image(systemName: symbol).foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.sky)).frame(width: 20) }
                Text(title).fontWeight(on ? .semibold : .regular).lineLimit(1)
                Spacer()
                if count > 0 { Text("\(count)").font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(on ? AnyShapeStyle(LinearGradient(colors: [Theme.blue.opacity(0.75), Theme.blue.opacity(0.35)], startPoint: .leading, endPoint: .trailing))
                          : AnyShapeStyle(.primary.opacity(hover ? 0.07 : 0)))
            }
            .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Las listas automáticas, encima de las propias. El número dice cuántas tiene cada una.
private struct SmartRows: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var listening: Listening
    var body: some View {
        ForEach(Taste.Smart.allCases) { list in
            SidebarRow(screen: .smart(list), title: list.rawValue, symbol: list.symbol,
                       count: Taste.smart(list, library.tracks, listening.plays).count)
        }
    }
}

/// Las listas, que se suben y bajan arrastrándolas: la que llevas sigue al ratón y las demás se apartan.
private struct PlaylistStack: View {
    @EnvironmentObject private var library: Library
    @State private var held: UUID?
    @State private var shift: CGFloat = 0
    @State private var rowHeight: CGFloat = 34
    private let gap: CGFloat = 4

    var body: some View {
        let lists = library.playlists, step = rowHeight + gap
        let from = lists.firstIndex { $0.id == held }
        let to = from.map { target($0, shift, lists.count) }
        VStack(spacing: gap) {
            ForEach(Array(lists.enumerated()), id: \.element.id) { n, list in
                let mine = list.id == held
                PlaylistRow(playlist: list)
                    .background { GeometryReader { g in Color.clear.onAppear { rowHeight = g.size.height } } }
                    .offset(y: mine ? shift : aside(n, from, to) * step)
                    .animation(mine ? nil : .snappy(duration: 0.2), value: to)
                    .scaleEffect(mine ? 1.03 : 1).shadow(color: .black.opacity(mine ? 0.4 : 0), radius: 8, y: 3)
                    .zIndex(mine ? 1 : 0)
                    .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                        .onChanged { held = list.id; shift = $0.translation.height }
                        .onEnded { drop(list.id, $0.translation.height) })
            }
        }
    }

    private func target(_ from: Int, _ shift: CGFloat, _ count: Int) -> Int {
        min(max(from + Int((shift / (rowHeight + gap)).rounded()), 0), count - 1)
    }

    /// Cuántos puestos se aparta la fila `n` para dejar el hueco.
    private func aside(_ n: Int, _ from: Int?, _ to: Int?) -> CGFloat {
        guard let from, let to else { return 0 }
        if n > from, n <= to { return -1 }
        if n < from, n >= to { return 1 }
        return 0
    }

    private func drop(_ id: UUID, _ moved: CGFloat) {
        guard let from = library.playlists.firstIndex(where: { $0.id == id }) else { held = nil; shift = 0; return }
        let to = target(from, moved, library.playlists.count)
        // El cambio de puesto no se nota: cada fila ya está dibujada donde va a quedar.
        var still = Transaction(); still.disablesAnimations = true
        withTransaction(still) {
            library.movePlaylist(id, to: to)
            shift = moved - CGFloat(to - from) * (rowHeight + gap)
        }
        withAnimation(.snappy(duration: 0.2)) { shift = 0 } completion: { if shift == 0 { held = nil } }
    }
}

/// Una lista en la barra lateral: se le sueltan canciones encima y un visto confirma que han entrado.
private struct PlaylistRow: View {
    let playlist: Library.Playlist
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @State private var over = false
    @State private var added = 0
    @State private var editing = false
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        if editing { editor } else { row }
    }

    /// Doble clic en la lista: se cambia el nombre ahí mismo. Intro o pulsar fuera guarda; Esc lo deja como estaba.
    private var editor: some View {
        HStack(spacing: 10) {
            Image(systemName: "music.note.list").foregroundStyle(Theme.blue).frame(width: 20)
            TextField("Nombre", text: $name).textFieldStyle(.plain).focused($focused)
                .onSubmit(finish)
                .onExitCommand { editing = false }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.sky, lineWidth: 1.5) }
        .onAppear { focused = true }
        .onChange(of: focused) { _, now in if !now { finish() } }
    }

    private func finish() {
        guard editing else { return }
        editing = false
        let clean = name.trimmingCharacters(in: .whitespaces)
        if !clean.isEmpty, clean != playlist.name { library.update(playlist.id) { $0.name = clean } }
    }

    private var row: some View {
        let inside = library.tracks(in: playlist)
        return SidebarRow(screen: .playlist(playlist.id), title: playlist.name, symbol: added > 0 ? "checkmark.circle.fill" : "music.note.list",
                   count: inside.count, cover: added > 0 ? nil : inside.first)
            .overlay {
                if over {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.blue.opacity(0.45))
                        .strokeBorder(Theme.sky, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .scaleEffect(over ? 1.04 : 1)
            .animation(.snappy(duration: 0.12), value: over)
            .simultaneousGesture(TapGesture(count: 2).onEnded { name = playlist.name; editing = true })
            .contextMenu { PlaylistMenu(playlist: playlist) }
            .acceptsTracks($over) { ids in if model.add(ids, to: playlist) { added += 1 } }
            .task(id: added) {
                guard added > 0 else { return }
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { added = 0 }
            }
    }
}

/// El aviso de «oiga, que YouTube ha cambiado»: franja amarilla cuando las descargas han dejado de ir.
/// Si solo hay versión nueva y todo funciona, sale discreto, sin amarillo.
struct UpdateBanner: View {
    @EnvironmentObject private var downloader: Downloader
    @EnvironmentObject private var tool: DownloadTool

    var body: some View {
        if downloader.youtubeChanged {
            content(symbol: "exclamationmark.triangle.fill", tint: .black)
                .foregroundStyle(.black)
                .background(Theme.warning, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        } else if tool.updateAvailable {
            content(symbol: "arrow.triangle.2.circlepath", tint: Theme.blue).glass(16)
        }
    }

    private func content(symbol: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(message).font(.callout).opacity(0.75)
            }
            Spacer()
            if case .working(let what) = tool.status {
                ProgressView().controlSize(.small)
                Text(what).font(.callout)
            } else if tool.updateAvailable {
                BannerButton(title: "Actualizar ahora") { Task { await downloader.updateAndRetry() } }
            } else {
                CopyReportButton()
            }
        }
        .padding(14)
    }

    private var title: String {
        if !downloader.youtubeChanged { return "Hay una versión nueva del descargador" }
        return tool.updateAvailable ? "Necesitas la última versión" : "YouTube ha cambiado algo"
    }

    private var message: String {
        if let error = tool.lastError { return error }
        let versions = "Tienes la \(tool.version ?? "?") y ya está la \(tool.latest ?? "?")."
        if downloader.youtubeChanged, tool.updateAvailable { return "YouTube ha cambiado y las descargas han dejado de ir. " + versions }
        if tool.updateAvailable { return versions }
        return "No encuentro una versión más nueva, así que quizá el arreglo aún no ha salido. Copia el informe y consúltalo con tu asistente."
    }
}

/// Botón oscuro: se lee igual de bien sobre el amarillo que sobre el cristal.
struct BannerButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).fontWeight(.semibold).foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Theme.navy, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct CopyReportButton: View {
    @EnvironmentObject private var downloader: Downloader
    @State private var copied = false
    var body: some View {
        BannerButton(title: copied ? "Copiado" : "Copiar informe") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(downloader.report, forType: .string)
            copied = true
        }
    }
}
