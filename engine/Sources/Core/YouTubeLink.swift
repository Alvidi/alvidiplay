import Foundation

/// Saca los vídeos de un texto pegado. Solo acepta YouTube y se queda con el identificador del vídeo,
/// así que al descargador nunca le llega lo que se haya pegado tal cual.
enum YouTubeLink {
    static func ids(in text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .compactMap { id(String($0)) }
            .filter { seen.insert($0).inserted }
    }

    static func id(_ raw: String) -> String? {
        let text = raw.contains("://") ? raw : "https://" + raw
        guard let c = URLComponents(string: text), ["http", "https"].contains(c.scheme?.lowercased() ?? ""),
              var host = c.host?.lowercased() else { return nil }
        for prefix in ["www.", "m.", "music."] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
        let parts = c.path.split(separator: "/").map(String.init)
        var found: String?
        if host == "youtu.be" {
            found = parts.first
        } else if host == "youtube.com" || host == "youtube-nocookie.com" {
            if parts.first == "watch" { found = c.queryItems?.first { $0.name == "v" }?.value }
            else if parts.count >= 2, ["shorts", "live", "embed", "v"].contains(parts[0]) { found = parts[1] }
        }
        guard let found, found.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return found
    }

    static func song(_ id: String) -> String { "https://music.youtube.com/watch?v=\(id)" }
    static func page(_ id: String) -> String { "https://www.youtube.com/watch?v=\(id)" }
}
