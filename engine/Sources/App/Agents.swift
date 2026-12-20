import SwiftUI

/// Hace en la app lo que pide un agente. Es la única puerta: con la app abierta no hay dos escribiendo a la vez.
@MainActor
final class AgentDesk {
    struct Refusal: LocalizedError { let errorDescription: String?; init(_ t: String) { errorDescription = t } }
    private unowned let model: AppModel
    private var stop: (() -> Void)?
    init(_ model: AppModel) { self.model = model }

    func open(_ on: Bool) {
        stop?(); stop = nil
        guard on else { return }
        stop = AgentPort.listen { [weak self] data in await self?.answer(data) ?? Data("{}".utf8) }
    }

    private func answer(_ data: Data) async -> Data {
        let asked = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        var reply: [String: Any]
        do { reply = ["text": try await handle(asked["tool"] as? String ?? "", asked["arguments"] as? [String: Any] ?? [:])] }
        catch { reply = ["text": error.localizedDescription, "error": true] }
        return (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    }

    func handle(_ name: String, _ a: [String: Any]) async throws -> String {
        let library = model.library
        guard library.ready else { throw Refusal("AlvidiPlay no tiene carpeta de música: el usuario tiene que elegirla en la app.") }
        for _ in 0..<100 where !library.scanned { try? await Task.sleep(for: .milliseconds(100)) }
        guard library.scanned else { throw Refusal("AlvidiPlay todavía está leyendo la biblioteca. Prueba en un momento.") }
        switch name {
        case "library_overview": return overview()
        case "search_tracks": return try search(a)
        case "edit_tracks": return try await edit(a)
        case "rename_group":
            let from = try string(a, "from"), to = try string(a, "to")
            let n = library.tracks.filter { Groups.belongs($0.album, to: from) }.count
            guard n > 0 else { throw Refusal("No hay ningún grupo «\(from)».") }
            let failed = await model.rename(group: from, to: to)
            note("rename_group «\(from)» → «\(to)» (\(n))")
            return failed.isEmpty ? "Hecho: \(n) pasan de «\(from)» a «\(to)»." : "No se ha podido en: \(failed.joined(separator: ", ")). El resto, sí."
        case "create_playlist":
            let name = try string(a, "name")
            guard !library.playlists.contains(where: { same($0.name, name) }) else { throw Refusal("Ya hay una lista «\(name)». Usa edit_playlist.") }
            let ids = unique(try tracks(a["tracks"]).map(\.id))
            library.addPlaylist(name, items: ids)
            note("create_playlist «\(name)» (\(ids.count))")
            return "Lista «\(name)» creada con \(ids.count)."
        case "edit_playlist": return try editPlaylist(a)
        case "download": return try download(a)
        case "downloads_status": return status()
        case "ask_delete": return try askDelete(a)
        default: throw Refusal("No hay ninguna herramienta «\(name)».")
        }
    }

    // MARK: Leer

    private func overview() -> String {
        let l = model.library, groups = Groups.all(in: l.tracks)
        return """
        \(l.music.count) canciones y \(l.videos.count) vídeos. Sin grupo: \(l.tracks.filter { $0.album.isEmpty }.count). Sin artista: \(l.tracks.filter { $0.artist.isEmpty }.count). Con enlace de YouTube: \(l.tracks.filter { $0.youtube != nil }.count).
        GRUPOS: \(groups.isEmpty ? "ninguno" : groups.map { "\($0.name) (\($0.count))" }.joined(separator: ", "))
        LISTAS: \(l.playlists.isEmpty ? "ninguna" : l.playlists.map { "\($0.name) (\(l.tracks(in: $0).count))" }.joined(separator: ", "))
        """
    }

    private func search(_ a: [String: Any]) throws -> String {
        let l = model.library
        var found = l.tracks
        if let p = a["playlist"] as? String, !p.isEmpty { found = l.tracks(in: try playlist(p)) }
        if let k = a["kind"] as? String { found = found.filter { $0.kind.rawValue == k } }
        if let g = a["group"] as? String, !g.isEmpty { found = found.filter { Groups.belongs($0.album, to: g) } }
        if let m = a["missing"] as? String { found = found.filter { m == "artist" ? $0.artist.isEmpty : $0.album.isEmpty } }
        if let t = a["text"] as? String { found = matching(t, found) }
        let from = max(0, a["offset"] as? Int ?? 0), limit = min(max(1, a["limit"] as? Int ?? 100), 500)
        let page = found.dropFirst(from).prefix(limit)
        guard !page.isEmpty else { return "Nada." }
        func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
        let rows = page.map { t in
            "| \(cell(t.id)) | \(cell(t.title)) | \(cell(t.artist)) | \(cell(t.album)) | \(clockText(t.duration)) | \(t.youtube ?? "") | \(cell(l.playlists.filter { $0.items.contains(t.id) }.map(\.name).joined(separator: ", "))) |"
        }
        let left = found.count - from - page.count
        return "\(found.count) en total.\(left > 0 ? " Quedan \(left): sigue con offset \(from + page.count)." : "") En los ids, «\\|» es «|».\n\n| id | canción | artista | grupo | dura | youtube | listas |\n|---|---|---|---|---|---|---|\n" + rows.joined(separator: "\n")
    }

    private func status() -> String {
        let d = model.downloader
        guard !d.jobs.isEmpty else { return "No hay descargas." }
        let wait = d.pausedUntil.map { "YouTube pide ir más despacio: sigue sola a las \($0.formatted(date: .omitted, time: .shortened)).\n" } ?? ""
        return wait + d.jobs.prefix(30).map { j in
            let s: String
            switch j.state {
            case .waiting: s = "en cola"
            case .downloading: s = "bajando, \(Int(j.progress * 100)) %"
            case .finishing: s = "guardando"
            case .done: s = "lista"
            case .cancelled: s = "cancelada"
            case .failed(let p): s = "ha fallado: \(p.text)"
            }
            return "- \(j.title) (\(j.mode.label.lowercased())): \(s)"
        }.joined(separator: "\n")
    }

    // MARK: Cambiar

    private func edit(_ a: [String: Any]) async throws -> String {
        guard let changes = a["changes"] as? [[String: Any]], !changes.isEmpty else { throw Refusal("Falta `changes`.") }
        guard changes.count <= 200 else { throw Refusal("Como mucho 200 de una vez.") }
        // Primero se comprueban todas: si una está mal, no se queda a medias.
        var plan: [(Track, TagEditor.Tags)] = []
        for c in changes {
            let t = try track(c["id"] as? String ?? "")
            guard !plan.contains(where: { $0.0.id == t.id }) else { throw Refusal("«\(t.id)» sale dos veces.") }
            var tags = t.tags
            func clean(_ key: String) -> String? { (c[key] as? String)?.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
            if let v = clean("title") { tags.title = v }
            if let v = clean("artist") { tags.artist = v }
            if let v = clean("group") { tags.album = v }
            guard !tags.title.isEmpty else { throw Refusal("«\(t.id)» se quedaría sin título.") }
            plan.append((t, tags))
        }
        var lines: [String] = []
        for (t, tags) in plan {
            guard tags != t.tags else { lines.append("- sin cambios: \(t.id)"); continue }
            do {
                let new = try await model.library.edit(t, tags: tags)
                model.player.replace(t.id, with: new)
                note("edit_tracks \(t.id) [\(t.title) | \(t.artist) | \(t.album)] → \(new.id) [\(new.title) | \(new.artist) | \(new.album)]")
                lines.append("- \(new.id)")
            } catch { lines.append("- NO se ha podido \(t.id): \(error.localizedDescription)") }
        }
        return "Ids de ahora:\n" + lines.joined(separator: "\n")
    }

    private func editPlaylist(_ a: [String: Any]) throws -> String {
        let p = try playlist(try string(a, "playlist"))
        let add = try tracks(a["add"]).map(\.id), order = try tracks(a["order"]).map(\.id), remove = Set(try tracks(a["remove"]).map(\.id))
        let name = (a["name"] as? String)?.trimmingCharacters(in: .whitespaces)
        if let name, name.isEmpty || model.library.playlists.contains(where: { $0.id != p.id && same($0.name, name) }) { throw Refusal("Ese nombre no vale: está vacío o ya lo tiene otra lista.") }
        model.library.update(p.id) { l in
            if let name { l.name = name }
            l.items.removeAll(where: remove.contains)
            l.items = unique(l.items + add)
            if !order.isEmpty { let there = Set(l.items); l.items = unique(order.filter(there.contains) + l.items) }
        }
        let now = model.library.playlists.first { $0.id == p.id } ?? p
        note("edit_playlist «\(p.name)» [\(p.items.joined(separator: " ; "))] → «\(now.name)» [\(now.items.joined(separator: " ; "))]")
        return "«\(now.name)» tiene ahora \(model.library.tracks(in: now).count):\n" + model.library.tracks(in: now).map { "- \($0.title)" }.joined(separator: "\n")
    }

    private func download(_ a: [String: Any]) throws -> String {
        guard model.tool.status == .ready else { throw Refusal("Falta instalar el descargador: el usuario lo hace en «Descargar», con un botón.") }
        let modes: [String: DownloadMode] = ["audio": .audio, "video": .videoAudio, "video_muted": .videoOnly]
        guard let mode = modes[a["mode"] as? String ?? "audio"] else { throw Refusal("`mode` es audio, video o video_muted.") }
        let wanted = a["quality"] as? Int ?? 1080
        guard Downloader.qualities.contains(where: { $0.0 == wanted }) else { throw Refusal("`quality` es 720, 1080, 1440 o 2160.") }
        let ids = YouTubeLink.ids(in: (a["links"] as? [String] ?? []).joined(separator: "\n"))
        guard !ids.isEmpty else { throw Refusal("No veo ningún vídeo de YouTube en `links`.") }
        guard ids.count <= 50 else { throw Refusal("Como mucho 50 de una vez, para no forzar a YouTube.") }
        let busy = Set(model.downloader.jobs.filter { $0.active || $0.state == .done }.filter { $0.mode == mode }.map(\.video))
        let new = ids.filter { !busy.contains($0) }
        if !new.isEmpty { model.downloader.add(new.map(YouTubeLink.page).joined(separator: "\n"), mode: mode, quality: wanted) }
        note("download \(new.joined(separator: " ")) \(mode.rawValue)")
        return "En cola: \(new.count)." + (new.count < ids.count ? " Las otras \(ids.count - new.count) ya estaban bajadas o en cola." : "")
    }

    private func askDelete(_ a: [String: Any]) throws -> String {
        guard model.trashing.isEmpty, model.deleting == nil, model.sheet == nil else { throw Refusal("El usuario tiene otra pregunta abierta en la app. Espera a que conteste.") }
        let list = try (a["playlist"] as? String).flatMap { $0.isEmpty ? nil : $0 }.map(playlist), files = try tracks(a["tracks"])
        guard (list == nil) != files.isEmpty else { throw Refusal("Di o bien `tracks` o bien `playlist`.") }
        if let list { model.deleting = list } else { model.trashing = files }
        NSApp.requestUserAttention(.informationalRequest)
        note("ask_delete \(list?.name ?? files.map(\.id).joined(separator: " ; "))")
        return "Todavía NO se ha borrado nada. La pregunta está abierta en AlvidiPlay y decide el usuario. Díselo."
    }

    // MARK: Encontrar

    private func string(_ a: [String: Any], _ key: String) throws -> String {
        guard let s = (a[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { throw Refusal("Falta `\(key)`.") }
        return s
    }
    private func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    private func unique(_ ids: [String]) -> [String] { var seen = Set<String>(); return ids.filter { seen.insert($0).inserted } }

    private func playlist(_ name: String) throws -> Library.Playlist {
        let all = model.library.playlists
        if let p = all.first(where: { $0.name == name }) ?? all.first(where: { same($0.name, name) }) { return p }
        throw Refusal("No hay ninguna lista «\(name)». Hay: \(all.map(\.name).joined(separator: ", ")).")
    }
    private func tracks(_ raw: Any?) throws -> [Track] { try (raw as? [String] ?? []).map(track) }
    private func track(_ id: String) throws -> Track {
        let wanted = id.replacingOccurrences(of: "\\|", with: "|").precomposedStringWithCanonicalMapping
        guard let t = model.library.tracks.first(where: { $0.id.precomposedStringWithCanonicalMapping == wanted }) else {
            throw Refusal("No encuentro «\(id)». Puede que haya cambiado de nombre: búscala otra vez con search_tracks.")
        }
        return t
    }

    /// Todo lo que cambia un agente queda apuntado, con lo que había antes, por si hay que deshacerlo.
    private func note(_ text: String) {
        guard let file = model.library.dataFile("agentes.txt") else { return }
        let line = Data("\(Date().formatted(.iso8601)) \(text)\n".utf8)
        if let h = try? FileHandle(forWritingTo: file) { _ = try? h.seekToEnd(); try? h.write(contentsOf: line); try? h.close() }
        else { try? line.write(to: file) }
    }
}

/// Conectar un agente sin escribir nada: lo pulsa el usuario en Opciones.
enum AgentSetup {
    static var program: String { Bundle.main.executablePath ?? "" }
    static var command: String { "claude mcp add --scope user alvidiplay -- \"\(program)\" mcp" }
    private static var config: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json") }

    private static func read() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: config.path) else { return [:] }
        let data = try Data(contentsOf: config)
        if data.isEmpty { return [:] }
        guard let all = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MediaFinisher.Failure("No entiendo la configuración de Claude, así que no la he tocado.") }
        return all
    }
    static var connected: Bool { (((try? read())?["mcpServers"] as? [String: Any])?["alvidiplay"] as? [String: Any])?["command"] as? String == program }

    /// Añade o quita AlvidiPlay de la app de Claude, sin tocar lo demás y guardando antes una copia.
    static func set(_ on: Bool) throws {
        var all = try read()
        if let old = try? Data(contentsOf: config) { try old.write(to: config.appendingPathExtension("antes-de-alvidiplay")) }
        var servers = all["mcpServers"] as? [String: Any] ?? [:]
        servers["alvidiplay"] = on ? ["command": program, "args": ["mcp"]] as [String: Any] : nil
        all["mcpServers"] = servers
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: config, options: .atomic)
    }
}
