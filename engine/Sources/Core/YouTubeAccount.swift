#if os(macOS)
import AppKit
import CryptoKit
import Foundation

/// La cuenta de YouTube, por la vía oficial de Google: el permiso lo da el usuario en su navegador y lo puede quitar cuando quiera.
/// La contraseña no pasa nunca por aquí. El permiso se guarda en un archivo que solo puede leer este usuario del Mac, fuera del proyecto.
@MainActor
final class YouTubeAccount: ObservableObject {
    private struct Saved: Codable { var client: String, secret: String, refresh: String? }
    struct Problem: LocalizedError, Equatable { let reason: String, text: String; var errorDescription: String? { text } }
    typealias Sender = (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// Hay credenciales de Google (el archivo que se baja de su web).
    @Published private(set) var ready = false
    @Published private(set) var connected = false
    @Published private(set) var waiting = false

    private let file: URL?
    private let send: Sender
    private var saved: Saved?
    private var token: (text: String, until: Date)?
    private var door: LoopbackDoor?

    /// `send` y `file` se cambian en las pruebas: así no salen a internet.
    init(file: URL? = YouTubeAccount.usual, send: @escaping Sender = YouTubeAccount.internet) {
        self.file = file; self.send = send
        saved = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        refresh()
    }

    nonisolated static var usual: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AlvidiPlay/cuenta-youtube.json")
    }
    nonisolated static func internet(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: r)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private func refresh() { ready = saved != nil; connected = saved?.refresh != nil }
    private func store() throws {
        refresh()
        guard let file else { return }
        guard let saved else { try? FileManager.default.removeItem(at: file); return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = file.deletingLastPathComponent().appendingPathComponent(".cuenta-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: try JSONEncoder().encode(saved), attributes: [.posixPermissions: 0o600]),
              rename(temp.path, file.path) == 0 else { try? FileManager.default.removeItem(at: temp); throw Problem(reason: "disco", text: "No he podido guardar el permiso.") }
    }

    /// Lee el archivo que da Google al crear el cliente de «Aplicación de escritorio».
    func use(_ json: Data) throws {
        struct File: Decodable { struct App: Decodable { let client_id: String, client_secret: String }; let installed: App? }
        guard let app = (try? JSONDecoder().decode(File.self, from: json))?.installed, app.client_id.hasSuffix(".apps.googleusercontent.com") else {
            throw Problem(reason: "archivo", text: "Ese archivo no es el de Google. Tiene que ser de un cliente de tipo «Aplicación de escritorio».")
        }
        saved = Saved(client: app.client_id, secret: app.client_secret, refresh: nil)
        token = nil
        try store()
    }

    // MARK: Permiso

    private static func code(_ n: Int) -> String { Data((0..<n).map { _ in UInt8.random(in: 0...255) }).url64 }

    /// Abre el navegador para que el usuario diga que sí y espera la respuesta en una dirección que solo existe dentro del Mac.
    func connect(open: (URL) -> Void = { _ = NSWorkspace.shared.open($0) }) async throws {
        guard var mine = saved else { return }
        door?.close()
        guard let door = LoopbackDoor() else { throw Problem(reason: "puerto", text: "El Mac no me deja esperar la respuesta de Google.") }
        self.door = door; waiting = true
        defer { door.close(); if self.door === door { self.door = nil; waiting = false } }
        let state = Self.code(24), verifier = Self.code(48), back = "http://127.0.0.1:\(door.port)"
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = ["client_id": mine.client, "redirect_uri": back, "response_type": "code", "scope": "https://www.googleapis.com/auth/youtube", "state": state,
                        "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).url64, "code_challenge_method": "S256", "access_type": "offline", "prompt": "consent"]
            .map { URLQueryItem(name: $0, value: $1) }
        open(c.url!)
        guard let answer = await door.answer(state: state) else { throw Problem(reason: "cancelado", text: "No ha llegado el permiso de Google.") }
        guard let code = answer["code"] else { throw Problem(reason: "no", text: "No le has dado permiso a AlvidiPlay.") }
        let got = try await ask(["code": code, "client_id": mine.client, "client_secret": mine.secret, "redirect_uri": back, "grant_type": "authorization_code", "code_verifier": verifier])
        guard let refresh = got.refresh_token else { throw Problem(reason: "permiso", text: "Google no ha dado un permiso duradero. Prueba otra vez.") }
        // En la ventana de Google se puede dejar sin marcar la casilla de YouTube.
        guard got.scope?.contains("auth/youtube") ?? true else { throw Problem(reason: "casilla", text: "Falta marcar la casilla de YouTube al dar el permiso. Prueba otra vez.") }
        mine.refresh = refresh
        saved = mine
        token = (got.access_token, Date().addingTimeInterval(got.expires_in - 60))
        try store()
    }
    func stopWaiting() { door?.close() }

    /// Devuelve el permiso a Google y lo olvida. Las listas que ya están en YouTube se quedan.
    func disconnect() async {
        if let refresh = saved?.refresh { _ = try? await send(Self.form("https://oauth2.googleapis.com/revoke", ["token": refresh])) }
        saved?.refresh = nil; token = nil
        try? store()
    }

    private struct Token: Decodable { let access_token: String, expires_in: Double, refresh_token: String?, scope: String? }
    private static func form(_ url: String, _ fields: [String: String]) -> URLRequest {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        r.httpBody = Data(fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&").utf8)
        return r
    }
    private func ask(_ fields: [String: String]) async throws -> Token {
        let (data, http) = try await send(Self.form("https://oauth2.googleapis.com/token", fields))
        if http.statusCode == 200, let t = try? JSONDecoder().decode(Token.self, from: data) { return t }
        struct Wrong: Decodable { let error: String? }
        let why = (try? JSONDecoder().decode(Wrong.self, from: data))?.error ?? "\(http.statusCode)"
        if why == "invalid_grant" {
            saved?.refresh = nil; token = nil; try? store()
            throw Problem(reason: why, text: "El permiso de Google ha caducado. Vuelve a conectar tu cuenta.")
        }
        throw Problem(reason: why, text: "Google no acepta las credenciales (\(why)).")
    }

    // MARK: Pedir cosas a YouTube

    func call(_ method: String, _ what: String, _ query: [String: String], body: [String: Any]? = nil) async throws -> Data {
        guard let mine = saved, let refresh = mine.refresh else { throw Problem(reason: "sin cuenta", text: "Conecta antes tu cuenta de YouTube.") }
        for attempt in 0..<2 {
            if token == nil || token!.until < Date() {
                let t = try await ask(["client_id": mine.client, "client_secret": mine.secret, "refresh_token": refresh, "grant_type": "refresh_token"])
                token = (t.access_token, Date().addingTimeInterval(t.expires_in - 60))
            }
            var c = URLComponents(string: "https://www.googleapis.com/youtube/v3/" + what)!
            c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            var r = URLRequest(url: c.url!)
            r.httpMethod = method
            r.setValue("Bearer " + token!.text, forHTTPHeaderField: "Authorization")
            if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            let (data, http) = try await send(r)
            if (200..<300).contains(http.statusCode) { return data }
            if http.statusCode == 401, attempt == 0 { token = nil; continue }
            throw Self.problem(data, http.statusCode)
        }
        throw Problem(reason: "401", text: "Google no reconoce el permiso. Vuelve a conectar tu cuenta.")
    }

    private static func problem(_ data: Data, _ status: Int) -> Problem {
        struct Wrong: Decodable { struct E: Decodable { struct One: Decodable { let reason: String? }; let message: String?, errors: [One]? }; let error: E? }
        let e = (try? JSONDecoder().decode(Wrong.self, from: data))?.error
        let reason = e?.errors?.first?.reason ?? "\(status)"
        switch reason {
        case "quotaExceeded", "dailyLimitExceeded": return .init(reason: "cupo", text: "YouTube no deja hacer más cambios por hoy. Lo hecho se queda; mañana sigue donde lo ha dejado.")
        case "rateLimitExceeded", "userRateLimitExceeded": return .init(reason: "cupo", text: "YouTube pide ir más despacio. Espera un rato y vuelve a darle.")
        case "youtubeSignupRequired", "channelNotFound": return .init(reason: reason, text: "Esa cuenta aún no tiene canal de YouTube. Entra en YouTube y crea uno: hace falta para tener listas.")
        case "accessNotConfigured": return .init(reason: reason, text: "Falta activar «YouTube Data API v3» en tu proyecto de Google.")
        default: return .init(reason: reason, text: "YouTube ha contestado: \(e?.message?.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).prefix(160) ?? "error \(status)")")
        }
    }
}

private extension Data {
    var url64: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

/// Espera una sola visita del navegador en 127.0.0.1. Nadie de fuera del Mac puede llegar, y solo vale la que trae la clave de esta vez.
final class LoopbackDoor: @unchecked Sendable {
    let port: UInt16
    private let s: Int32
    private let lock = NSLock()
    private var shut = false

    init?() {
        s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let s = s
        let ok = withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(s, $0, size) == 0 && Darwin.listen(s, 4) == 0 && getsockname(s, $0, &size) == 0 }
        }
        guard ok else { Darwin.close(s); return nil }
        port = UInt16(bigEndian: a.sin_port)
    }

    private var closed: Bool { lock.lock(); defer { lock.unlock() }; return shut }
    func close() { lock.lock(); shut = true; lock.unlock() }
    deinit { Darwin.close(s) }

    /// Como mucho cinco minutos. nil si se cierra antes.
    func answer(state: String) async -> [String: String]? {
        await withCheckedContinuation { done in
            DispatchQueue.global().async { [self] in
                let end = Date().addingTimeInterval(300)
                while !closed, Date() < end {
                    var p = pollfd(fd: s, events: Int16(POLLIN), revents: 0)
                    guard poll(&p, 1, 200) > 0 else { continue }
                    let c = accept(s, nil, nil)
                    guard c >= 0 else { continue }
                    let got = serve(c, state)
                    Darwin.close(c)
                    if let got { done.resume(returning: got); return }
                }
                done.resume(returning: nil)
            }
        }
    }

    private func serve(_ c: Int32, _ state: String) -> [String: String]? {
        var on: Int32 = 1, limit = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var all = Data(), piece = [UInt8](repeating: 0, count: 8192)
        while all.count < 32_768, all.range(of: Data("\r\n\r\n".utf8)) == nil {
            let n = read(c, &piece, piece.count)
            guard n > 0 else { break }
            all.append(contentsOf: piece[..<n])
        }
        let words = String(decoding: all, as: UTF8.self).components(separatedBy: "\r\n")[0].split(separator: " ")
        let items = words.count > 1 && words[0] == "GET" ? URLComponents(string: "http://127.0.0.1" + words[1])?.queryItems ?? [] : []
        let found = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let good = found["state"] == state && (found["code"] != nil || found["error"] != nil)
        let text = !good ? "" : found["code"] != nil ? "Listo. Ya puedes cerrar esta pestaña y volver a AlvidiPlay." : "No has dado permiso. Puedes cerrar esta pestaña."
        let page = good ? "<!doctype html><meta charset=utf-8><title>AlvidiPlay</title><body style=\"font:20px -apple-system;background:#0b1430;color:#fff;display:grid;place-items:center;height:90vh\">\(text)" : ""
        let reply = "HTTP/1.1 \(good ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(page)"
        _ = reply.withCString { write(c, $0, strlen($0)) }
        return good ? found : nil
    }
}
#endif
