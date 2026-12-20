import CryptoKit
import Foundation

/// Un YouTube de mentira, en memoria, para probar la copia de listas sin cuenta ni internet.
@MainActor
final class FakeYouTube {
    struct Item { let id: String, video: String }
    struct List { var title: String, about: String, privacy: String, items: [Item] }
    var lists: [String: List] = [:]
    /// Cada cambio que se pide, para comprobar que no se toca nada de más.
    var writes: [String] = []
    var gone: Set<String> = [], quota = Int.max, busy = 0, expired = false, challenge = "", next = 0

    func answer(_ r: URLRequest) -> (Data, HTTPURLResponse) {
        func say(_ code: Int, _ body: Any = [String: Any]()) -> (Data, HTTPURLResponse) {
            (try! JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        func wrong(_ code: Int, _ reason: String) -> (Data, HTTPURLResponse) { say(code, ["error": ["message": reason, "errors": [["reason": reason]]]]) }
        let c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!
        let q = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        if c.host == "oauth2.googleapis.com" {
            let f = URLComponents(string: "x:?" + String(decoding: r.httpBody ?? Data(), as: UTF8.self))!.queryItems!.reduce(into: [String: String]()) { $0[$1.name] = $1.value }
            if expired { return say(400, ["error": "invalid_grant"]) }
            if f["grant_type"] == "authorization_code" {
                let sum = Data(SHA256.hash(data: Data((f["code_verifier"] ?? "").utf8))).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
                guard f["code"] == "bueno", sum == challenge else { return say(400, ["error": "invalid_grant"]) }
            }
            return say(200, ["access_token": "llave", "expires_in": 3600, "refresh_token": "larga", "scope": "https://www.googleapis.com/auth/youtube"])
        }
        guard r.value(forHTTPHeaderField: "Authorization") == "Bearer llave" else { return wrong(401, "authError") }
        let body = r.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:], snippet = body["snippet"] as? [String: Any] ?? [:]
        let method = r.httpMethod!, what = c.url!.lastPathComponent
        if method != "GET" {
            if quota <= 0 { return wrong(403, "quotaExceeded") }
            if busy > 0 { busy -= 1; return wrong(409, "SERVICE_UNAVAILABLE") }
            quota -= 1; next += 1
        }
        switch (method, what) {
        case ("GET", "playlists"): return say(200, ["items": lists.sorted { $0.key < $1.key }.map { ["id": $0.key, "snippet": ["title": $0.value.title, "description": $0.value.about]] }])
        case ("GET", "playlistItems"):
            guard let l = lists[q["playlistId"] ?? ""] else { return wrong(404, "playlistNotFound") }
            // De dos en dos, para probar que se leen todas las páginas.
            let at = Int(q["pageToken"] ?? "") ?? 0
            var page: [String: Any] = ["items": l.items.dropFirst(at).prefix(2).map { ["id": $0.id, "contentDetails": ["videoId": $0.video]] }]
            if at + 2 < l.items.count { page["nextPageToken"] = "\(at + 2)" }
            return say(200, page)
        case ("POST", "playlists"):
            let id = "PL\(next)"
            lists[id] = List(title: snippet["title"] as! String, about: snippet["description"] as! String, privacy: (body["status"] as! [String: String])["privacyStatus"]!, items: [])
            writes.append("crear \(id)"); return say(200, ["id": id])
        case ("PUT", "playlists"):
            let id = body["id"] as! String
            lists[id]!.title = snippet["title"] as! String; lists[id]!.about = snippet["description"] as! String
            writes.append("nombre \(id)"); return say(200)
        case ("POST", "playlistItems"):
            let id = snippet["playlistId"] as! String, video = (snippet["resourceId"] as! [String: String])["videoId"]!
            if gone.contains(video) { return wrong(404, "videoNotFound") }
            lists[id]!.items.append(Item(id: "i\(next)", video: video)); writes.append("añadir \(id) \(video)"); return say(200, ["id": "i\(next)"])
        case ("DELETE", "playlistItems"):
            for id in lists.keys { if let i = lists[id]!.items.firstIndex(where: { $0.id == q["id"] }) { writes.append("quitar \(id) \(lists[id]!.items[i].video)"); lists[id]!.items.remove(at: i) } }
            return say(204)
        default: writes.append("raro \(method) \(what)"); return wrong(400, "badRequest")
        }
    }
}

extension FakeYouTube {
    /// Para retratar las ventanas: una cuenta de mentira, sin guardar nada.
    static func account(ready: Bool, connected: Bool = false) -> YouTubeAccount {
        let fake = FakeYouTube(), file = FileManager.default.temporaryDirectory.appendingPathComponent("alvidiplay-\(UUID().uuidString).json")
        if ready { try? Data("{\"client\":\"x\",\"secret\":\"y\"\(connected ? ",\"refresh\":\"z\"" : "")}".utf8).write(to: file) }
        defer { try? FileManager.default.removeItem(at: file) }
        return YouTubeAccount(file: file) { await fake.answer($0) }
    }
}

extension SelfTest {
    static func syncing(_ box: URL, _ samples: URL) async throws {
        let fm = FileManager.default, root = box.appendingPathComponent("sincronizar"), library = Library(fixedRoot: root)
        // Cuatro canciones con enlace y una sin él.
        let videos = ["aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc", "ddddddddddd"]
        for v in videos {
            _ = try await MediaFinisher.finish([samples.appendingPathComponent("a.m4a")], mode: .audio, info: .init(title: v, artist: "", source: YouTubeLink.page(v), artwork: nil), into: root.appendingPathComponent("Música"))
        }
        try fm.copyItem(at: samples.appendingPathComponent("a.m4a"), to: root.appendingPathComponent("Música/suelta.m4a"))
        library.rescan()
        guard await wait(until: { library.tracks.count == 5 && library.scanned }) else { return check(false, "faltan canciones") }
        func id(_ v: String) -> String { library.tracks.first { $0.youtube == v }?.id ?? "?" }
        let one = library.addPlaylist("Mi <lista>", items: [id(videos[0]), id(videos[1]), id(videos[2]), library.tracks.first { $0.youtube == nil }!.id])
        library.addPlaylist("Vacía")

        let fake = FakeYouTube()
        fake.lists["SUYA"] = .init(title: "Mi lista", about: "de siempre", privacy: "public", items: [.init(id: "s1", video: "zzzzzzzzzzz")])
        let keys = box.appendingPathComponent("cuenta/permiso.json")
        let account = YouTubeAccount(file: keys) { await fake.answer($0) }
        check((try? account.use(Data("{\"web\":{\"client_id\":\"a\",\"client_secret\":\"b\"}}".utf8))) == nil && !account.ready, "no acepta un archivo que no es")
        try account.use(Data("{\"installed\":{\"client_id\":\"x.apps.googleusercontent.com\",\"client_secret\":\"s\",\"token_uri\":\"https://malo.example\"}}".utf8))
        do {
            try await account.connect { url in
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.reduce(into: [String: String]()) { $0[$1.name] = $1.value }
                check(url.host == "accounts.google.com" && q["scope"] == "https://www.googleapis.com/auth/youtube" && q["redirect_uri"]!.hasPrefix("http://127.0.0.1:"), "pide el permiso a Google")
                fake.challenge = q["code_challenge"]!
                Task {
                    _ = try? await URLSession.shared.data(from: URL(string: q["redirect_uri"]! + "/?state=otra&code=malo")!)
                    _ = try? await URLSession.shared.data(from: URL(string: q["redirect_uri"]! + "/?state=\(q["state"]!)&code=bueno")!)
                }
            }
        } catch { check(false, "conectar: \(error)") }
        let rights = try fm.attributesOfItem(atPath: keys.path)[.posixPermissions] as? Int
        check(account.connected && rights == 0o600, "conecta y guarda el permiso solo para este usuario")
        check(YouTubeAccount(file: keys) { await fake.answer($0) }.connected, "y lo recuerda")

        let sync = ListSync(library: library, account: account)
        sync.pause = 0.001
        func plan() async -> [ListSync.Step] { await sync.look(); if case .plan(let s) = sync.state { return s }; check(false, "mirar: \(sync.state)"); return [] }
        func ours() -> FakeYouTube.List? { fake.lists.first { $0.key != "SUYA" }?.value }

        var p = await plan()
        check(p.count == 1 && p[0].remote == nil && p[0].add == Array(videos[0...2]) && p[0].unknown == 1 && fake.writes.isEmpty, "enseña lo que hará sin hacer nada")
        fake.busy = 1; fake.gone = [videos[2]]
        // El primer «ocupado» es al crear la lista: se para sin insistir, para no crearla dos veces.
        await sync.copy()
        if case .failed = sync.state {} else { check(false, "ocupado al crear: \(sync.state)") }
        check(fake.lists.count == 1, "si falla al crear, no insiste")
        p = await plan(); await sync.copy()
        check(ours()?.title == "Mi lista" && ours()?.privacy == "private" && ours()?.items.map(\.video) == Array(videos[0...1]), "crea la lista privada, en orden")
        if case .done(let t) = sync.state { check(t.contains("Una canción"), "avisa de la que ya no existe") } else { check(false, "acabar: \(sync.state)") }
        fake.gone = []
        p = await plan(); fake.busy = 2; await sync.copy()
        check(ours()?.items.map(\.video) == Array(videos[0...2]), "si YouTube está ocupado, insiste")
        p = await plan()
        check(p.allSatisfy { $0.changes == 0 }, "la segunda vez no hay nada que hacer")

        // Cambios: él añade una en YouTube; en AlvidiPlay se quita otra, se pone otra y cambia el nombre.
        let mine = fake.lists.keys.first { $0 != "SUYA" }!
        fake.lists[mine]!.items.append(.init(id: "x9", video: "eeeeeeeeeee"))
        library.update(one) { $0.name = "Otra"; $0.items = [id(videos[1]), id(videos[2]), id(videos[3])] }
        fake.writes = []
        p = await plan()
        check(p.count == 1 && p[0].rename == "Otra" && p[0].add == [videos[3]] && p[0].remove.map(\.video) == [videos[0]] && fake.writes.isEmpty, "ve los cambios")
        await sync.copy()
        check(Set(ours()?.items.map(\.video) ?? []) == Set([videos[1], videos[2], videos[3], "eeeeeeeeeee"]) && ours()?.title == "Otra", "los copia y respeta lo que él añadió en YouTube")

        // Un archivo que falta no es una canción quitada de la lista.
        let file = library.tracks.first { $0.youtube == videos[1] }!.url, aside = box.appendingPathComponent("aparte.m4a")
        try fm.moveItem(at: file, to: aside); library.rescan()
        _ = await wait(until: { library.tracks.count == 4 })
        p = await plan()
        check(p.allSatisfy { $0.remove.isEmpty }, "si falta el archivo, no la quita de YouTube")
        try fm.moveItem(at: aside, to: file); library.rescan()
        _ = await wait(until: { library.tracks.count == 5 })

        // Cupo: se para, y otro día sigue sin repetir.
        let two = library.addPlaylist("Dos", items: videos.map(id))
        fake.quota = 3
        _ = await plan(); await sync.copy()
        if case .failed(let t) = sync.state { check(t.contains("por hoy"), "se para al acabarse el cupo") } else { check(false, "cupo: \(sync.state)") }
        fake.quota = .max
        _ = await plan(); await sync.copy()
        let copies = fake.lists.filter { $0.value.about.contains(ListSync.mark(two)) }
        check(copies.count == 1 && copies.first?.value.items.map(\.video) == videos, "y luego sigue donde lo dejó")

        // Borrar la lista en AlvidiPlay no borra la de YouTube.
        library.removePlaylist(two); fake.writes = []
        _ = await plan(); await sync.copy()
        check(fake.writes.isEmpty && fake.lists.count == 3, "nunca borra una lista")
        check(fake.lists["SUYA"]?.title == "Mi lista" && fake.lists["SUYA"]?.about == "de siempre" && fake.lists["SUYA"]?.items.map(\.id) == ["s1"], "las suyas ni se tocan")
        fake.expired = true
        let late = YouTubeAccount(file: keys) { await fake.answer($0) }, again = ListSync(library: library, account: late)
        await again.look()
        if case .failed(let t) = again.state { check(t.contains("caducado") && !late.connected && late.ready, "si el permiso caduca, pide conectar otra vez") } else { check(false, "caducado: \(again.state)") }
    }
}
