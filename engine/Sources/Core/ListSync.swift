#if os(macOS)
import Foundation

/// Copia las listas de AlvidiPlay a YouTube (se ven también en YouTube Music). Solo en ese sentido.
/// Reglas para no estropear nada en la cuenta:
/// - solo toca listas que ha creado ella, que llevan su marca en la descripción;
/// - de esas, solo quita canciones que puso ella misma: lo que añada el usuario en YouTube se queda;
/// - nunca borra una lista entera;
/// - no cambia nada hasta que el usuario ha visto qué va a hacer y dice que sí.
@MainActor
final class ListSync: ObservableObject {
    struct Step: Identifiable, Equatable {
        let list: UUID, name: String
        /// La lista de YouTube; nil si hay que crearla.
        var remote: String?
        var rename: String?
        var about = ""
        var add: [String] = []
        var remove: [Removal] = []
        /// Canciones que no se pueden copiar porque no se sabe de qué vídeo salieron.
        var unknown = 0
        var id: UUID { list }
        var changes: Int { (remote == nil ? 1 : 0) + (rename == nil ? 0 : 1) + add.count + remove.count }
    }
    struct Removal: Equatable { let item: String, video: String }
    enum State: Equatable { case idle, looking, plan([Step]), copying(Int, Int), done(String), failed(String) }

    /// Lo que ha puesto AlvidiPlay en cada lista: el vídeo y de qué archivo salió.
    private struct Memory: Codable { var playlist: String, added: [String: String] }

    @Published private(set) var state = State.idle
    let account: YouTubeAccount
    private let library: Library
    var pause = 0.25

    init(library: Library, account: YouTubeAccount) { self.library = library; self.account = account }

    private var file: URL? { library.dataFile("listas-youtube.json") }
    private var memory: [String: Memory] {
        get { file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Memory].self, from: $0) } ?? [:] }
        set { if let file { try? Library.write(newValue, to: file) } }
    }

    static func mark(_ id: UUID) -> String { "[alvidiplay:\(id.uuidString)]" }
    /// YouTube no admite < ni > y corta en 150 letras.
    static func title(_ name: String) -> String {
        let t = String(name.filter { $0 != "<" && $0 != ">" }.prefix(150)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Lista" : t
    }

    func reset() { if case .copying = state { return }; if state != .looking { state = .idle } }

    // MARK: Mirar

    private struct Page<T: Decodable>: Decodable { let items: [T]?, nextPageToken: String? }
    private struct RemoteList: Decodable { struct S: Decodable { let title: String?, description: String? }; let id: String, snippet: S }
    private struct RemoteItem: Decodable { struct C: Decodable { let videoId: String? }; let id: String, contentDetails: C }

    private func all<T: Decodable>(_ what: String, _ query: [String: String]) async throws -> [T] {
        var out: [T] = [], next: String?
        repeat {
            var q = query
            q["maxResults"] = "50"; q["pageToken"] = next
            let page = try JSONDecoder().decode(Page<T>.self, from: try await account.call("GET", what, q))
            out += page.items ?? []; next = page.nextPageToken
        } while next != nil && out.count < 10_000
        return out
    }

    /// Compara y prepara los cambios, sin hacer ninguno.
    func look() async {
        if case .copying = state { return }
        guard state != .looking else { return }
        state = .looking
        do { state = .plan(try await steps()) } catch { state = .failed(error.localizedDescription) }
    }

    private func steps() async throws -> [Step] {
        guard library.ready, library.scanned else { throw YouTubeAccount.Problem(reason: "carpeta", text: "Aún estoy leyendo tu biblioteca. Prueba en unos segundos.") }
        let theirs: [RemoteList] = try await all("playlists", ["part": "snippet", "mine": "true"])
        var out: [Step] = []
        for list in library.playlists {
            let tracks = library.tracks(in: list)
            var seen = Set<String>()
            let wanted = tracks.compactMap(\.youtube).filter { seen.insert($0).inserted }
            var step = Step(list: list.id, name: list.name)
            step.unknown = tracks.filter { $0.youtube == nil }.count
            if let remote = theirs.first(where: { $0.snippet.description?.contains(Self.mark(list.id)) == true }) {
                step.remote = remote.id
                step.about = remote.snippet.description ?? ""
                if remote.snippet.title != Self.title(list.name) { step.rename = Self.title(list.name) }
                let items: [RemoteItem] = try await all("playlistItems", ["part": "contentDetails", "playlistId": remote.id])
                let there = Set(items.compactMap(\.contentDetails.videoId))
                step.add = wanted.filter { !there.contains($0) }
                // Si la canción sigue en la lista y lo que falta es su archivo (un disco sin conectar), no se quita.
                if let m = memory[list.id.uuidString], m.playlist == remote.id {
                    step.remove = items.compactMap { i in
                        guard let v = i.contentDetails.videoId, let from = m.added[v], !seen.contains(v), !list.items.contains(from) || tracks.contains(where: { $0.id == from }) else { return nil }
                        return Removal(item: i.id, video: v)
                    }
                }
            } else if wanted.isEmpty { continue } else { step.add = wanted }
            if step.changes > 0 || step.unknown > 0 { out.append(step) }
        }
        return out
    }

    // MARK: Copiar

    /// Hace justo lo que se ha enseñado.
    func copy() async {
        guard case .plan(let plan) = state else { return }
        let total = plan.reduce(0) { $0 + $1.changes }
        var n = 0, skipped = 0
        state = .copying(0, total)
        func step() async { n += 1; state = .copying(n, total); try? await Task.sleep(nanoseconds: UInt64(pause * 1e9)) }
        do {
            for s in plan where s.changes > 0 {
                let key = s.list.uuidString
                let id: String
                if let remote = s.remote { id = remote } else {
                    struct New: Decodable { let id: String }
                    let body: [String: Any] = ["snippet": ["title": Self.title(s.name), "description": "Copia de mi lista de AlvidiPlay. \(Self.mark(s.list))"], "status": ["privacyStatus": "private"]]
                    id = try JSONDecoder().decode(New.self, from: try await account.call("POST", "playlists", ["part": "snippet,status"], body: body)).id
                    await step()
                }
                if memory[key]?.playlist != id { memory[key] = Memory(playlist: id, added: [:]) }
                if let name = s.rename {
                    _ = try await account.call("PUT", "playlists", ["part": "snippet"], body: ["id": id, "snippet": ["title": name, "description": s.about]])
                    await step()
                }
                for video in s.add {
                    if try await add(video, to: id) { memory[key]?.added[video] = source(video, s.list) } else { skipped += 1 }
                    await step()
                }
                for gone in s.remove {
                    do { _ = try await account.call("DELETE", "playlistItems", ["id": gone.item]) }
                    catch let p as YouTubeAccount.Problem where p.reason == "playlistItemNotFound" {}
                    memory[key]?.added[gone.video] = nil
                    await step()
                }
            }
            state = .done(skipped == 0 ? "Listo. Tus listas están en YouTube." : "Listo. \(skipped == 1 ? "Una canción no se ha podido copiar" : "\(skipped) canciones no se han podido copiar"): el vídeo ya no está o no deja añadirse a listas.")
        } catch { state = .failed(error.localizedDescription) }
    }

    private func source(_ video: String, _ list: UUID) -> String {
        library.playlists.first { $0.id == list }.flatMap { library.tracks(in: $0).first { $0.youtube == video }?.id } ?? ""
    }

    /// false si YouTube no deja añadir ese vídeo. Lo demás que falle para la copia.
    private func add(_ video: String, to playlist: String) async throws -> Bool {
        let body: [String: Any] = ["snippet": ["playlistId": playlist, "resourceId": ["kind": "youtube#video", "videoId": video]]]
        for wait in [1.0, 3, 0] {
            do { _ = try await account.call("POST", "playlistItems", ["part": "snippet"], body: body); return true }
            catch let p as YouTubeAccount.Problem {
                if ["videoNotFound", "playlistItemsNotAccessible", "invalidResourceType"].contains(p.reason) { return false }
                // Cuando van muchas seguidas contesta «409»: no la ha añadido y hay que insistir.
                guard ["SERVICE_UNAVAILABLE", "409", "aborted"].contains(p.reason), wait > 0 else { throw p }
                try await Task.sleep(nanoseconds: UInt64(wait * pause * 4e9))
            }
        }
        return false
    }
}
#endif
