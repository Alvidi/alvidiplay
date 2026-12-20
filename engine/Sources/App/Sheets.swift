import SwiftUI
import UniformTypeIdentifiers

/// Editar una canción o un vídeo.
struct EditSheet: View {
    let track: Track
    /// Con qué rellenar la ficha, si hay una propuesta.
    var idea: TagEditor.Tags?
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var art: TagEditor.Art = .keep
    @State private var preview: CGImage?
    @State private var saving = false
    @State private var error: String?

    private var tags: TagEditor.Tags {
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        return .init(title: clean(title), artist: clean(artist), album: clean(album))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(track.kind == .music ? "Editar canción" : "Editar vídeo").font(.title2.bold())
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 10) {
                    Rectangle().fill(Theme.gradient)
                        .overlay {
                            if let preview { Image(decorative: preview, scale: 1).resizable().scaledToFill() }
                            else { Image(systemName: "music.note").font(.system(size: 54)).foregroundStyle(.white) }
                        }
                        .frame(width: 170, height: track.kind == .music ? 170 : 96)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel("Carátula")
                    if track.writable {
                        HStack {
                            Button("Cambiar…") { if let image = pickImage() { art = .replace(image); preview = ArtworkStore.thumbnail(image, pixels: 400) } }
                            Button("Quitar") { art = .remove; preview = nil }.disabled(preview == nil)
                        }
                    }
                }
                Form {
                    TextField("Grupo", text: $album, prompt: Text("Dragon Ball, Arcane…"))
                    let ideas = Groups.suggestions(album, hint: track.title + " " + title + " " + artist, from: Groups.all(in: library.tracks))
                    if !ideas.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(ideas, id: \.self) { name in
                                    Button { album = name } label: {
                                        Text(name).font(.callout).padding(.horizontal, 10).padding(.vertical, 3)
                                            .background(Theme.blue.opacity(0.28), in: Capsule()).contentShape(Capsule())
                                    }
                                    .buttonStyle(.plain).accessibilityLabel("Usar el grupo \(name)")
                                }
                            }
                        }
                    }
                    TextField(track.kind == .music ? "Canción" : "Título", text: $title)
                    TextField("Artista", text: $artist)
                    if let guess = TagEditor.split(title) {
                        Button("Separar en «\(guess.artist)» y «\(guess.title)»") { artist = guess.artist; title = guess.title }
                            .lineLimit(1)
                    }
                }
                .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("El archivo se llamará").font(.caption).foregroundStyle(.secondary)
                Text(TagEditor.fileName(tags, old: track.url.deletingPathExtension().lastPathComponent) + "." + track.url.pathExtension)
                    .font(.callout.monospaced()).lineLimit(2).textSelection(.enabled)
                if !track.writable {
                    Text("Los archivos .\(track.url.pathExtension) no guardan estos datos dentro: los recuerda AlvidiPlay. La carátula no se puede cambiar.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar", action: save).keyboardShortcut(.defaultAction).disabled(tags.title.isEmpty)
            }
            .disabled(saving)
        }
        .padding(24)
        .frame(width: 600)
        .interactiveDismissDisabled(saving)
        .task {
            let start = idea ?? track.tags
            title = start.title; artist = start.artist; album = start.album
            preview = await ArtworkStore.shared.image(for: track, pixels: 480)
        }
    }

    private func save() {
        saving = true; error = nil
        Task {
            do {
                let new = try await library.edit(track, tags: tags, art: art)
                player.replace(track.id, with: new)
                dismiss()
            } catch { self.error = error.localizedDescription; saving = false }
        }
    }
}

/// Elige una imagen y la deja en JPEG, que es lo que va dentro de los archivos.
@MainActor
func pickImage() -> Data? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.prompt = "Usar esta imagen"
    guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return nil }
    return ArtworkStore.jpeg(data)
}

struct NameSheet: View {
    let heading: String, button: String
    @State var name: String
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(heading).font(.title3.bold())
            TextField("Nombre", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(button, action: finish).keyboardShortcut(.defaultAction).disabled(clean.isEmpty)
            }
        }
        .padding(22).frame(width: 360)
    }

    private var clean: String { name.trimmingCharacters(in: .whitespaces) }

    /// El nombre se lee al pulsar. Si el botón se lo lleva apuntado, Intro usa el de la primera letra («V» por «videogames»).
    private func finish() {
        let final = clean
        guard !final.isEmpty else { return }
        dismiss()
        done(final)
    }
}

/// Zona vacía de arriba: se arrastra la ventana y, con doble clic, se agranda, como en cualquier programa de Mac.
struct WindowBar: NSViewRepresentable {
    final class Bar: NSView {
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else { window.performDrag(with: event) }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> Bar { Bar() }
    func updateNSView(_ view: Bar, context: Context) {}
}
