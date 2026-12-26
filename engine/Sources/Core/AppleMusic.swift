import Foundation

/// Lo que se exporta desde la app Música («Archivo › Biblioteca › Exportar biblioteca…» o una sola lista).
/// Solo se lee ese archivo: la app Música no se toca y no hace falta ningún permiso.
enum AppleMusic {
    struct Song: Hashable, Sendable, Codable { var name: String, artist: String, album = "", seconds: Double? }
    struct Export { var songs: [Song] = [], playlists: [(name: String, songs: [Song])] = [] }

    /// Lo que sale al buscar en YouTube Music.
    struct Candidate: Sendable, Equatable, Codable { var id: String, title: String, artist: String, album = "", seconds: Double? }
    enum Verdict: Equatable, Codable {
        case sure(Candidate), doubtful([Candidate]), missing
        var isSure: Bool { if case .sure = self { true } else { false } }
    }

    static func read(_ data: Data, name: String = "") throws -> Export {
        guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any], let all = root["Tracks"] as? [String: [String: Any]] else {
            // «Exportar lista…» en texto: tabulado, en UTF-16, con los títulos en el idioma del Mac.
            if let songs = text(data), !songs.isEmpty { return Export(songs: songs, playlists: name.isEmpty ? [] : [(name, songs)]) }
            throw NSError(domain: "AlvidiPlay", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ese archivo no es una exportación de la app Música."])
        }
        var byID: [Int: Song] = [:], order: [(Int, Song)] = []
        for (_, t) in all {
            // Fuera vídeos, pódcasts y lo que no tiene nombre.
            guard let name = (t["Name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty, t["Has Video"] as? Bool != true, t["Podcast"] as? Bool != true,
                  t["Movie"] as? Bool != true, t["TV Show"] as? Bool != true, let id = t["Track ID"] as? Int else { continue }
            let ms = (t["Total Time"] as? Int).map { Double($0) / 1000 }
            let song = Song(name: name, artist: (t["Artist"] as? String) ?? (t["Album Artist"] as? String) ?? "", album: (t["Album"] as? String) ?? "", seconds: ms)
            byID[id] = song; order.append((id, song))
        }
        var out = Export()
        out.songs = order.sorted { $0.0 < $1.0 }.map(\.1)
        for p in root["Playlists"] as? [[String: Any]] ?? [] {
            // Las que hace Música sola (Biblioteca, Música, Comprado…) no son listas suyas.
            guard p["Master"] as? Bool != true, p["Distinguished Kind"] == nil, p["Visible"] as? Bool != false, p["Folder"] as? Bool != true, p["Smart Info"] == nil,
                  let name = p["Name"] as? String else { continue }
            let songs = (p["Playlist Items"] as? [[String: Any]] ?? []).compactMap { ($0["Track ID"] as? Int).flatMap { byID[$0] } }
            if !songs.isEmpty { out.playlists.append((name, songs)) }
        }
        // Si es una sola lista exportada, sus canciones son todas.
        return out
    }

    /// El texto de «Exportar lista…»: la primera fila dice qué es cada columna.
    static func text(_ data: Data) -> [Song]? {
        let raw = [String.Encoding.utf16, .utf8, .macOSRoman].lazy.compactMap { String(data: data, encoding: $0) }.first { $0.contains("\t") }
        guard let raw else { return nil }
        let lines = raw.split(whereSeparator: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }).map { $0.components(separatedBy: "\t") }
        guard let head = lines.first?.map({ Groups.plain($0.trimmingCharacters(in: .whitespaces)) }) else { return nil }
        func column(_ names: [String]) -> Int? { head.firstIndex { names.contains($0) } }
        guard let name = column(["nombre", "name", "nom", "titel", "nome"]) else { return nil }
        let artist = column(["artista", "artist", "artiste", "interpret"]), album = column(["album"])
        let time = column(["duracion", "time", "duration", "duree", "dauer", "durata"]), kind = column(["tipo", "kind", "type", "art"])
        return lines.dropFirst().compactMap { f in
            func at(_ i: Int?) -> String { i.flatMap { $0 < f.count ? f[$0].trimmingCharacters(in: .whitespaces) : nil } ?? "" }
            let title = at(name)
            guard !title.isEmpty, !Groups.plain(at(kind)).contains("video") else { return nil }
            return Song(name: title, artist: at(artist), album: at(album), seconds: Double(at(time)))
        }
    }

    static func query(_ s: Song) -> String { [s.artist, s.name].filter { !$0.isEmpty }.joined(separator: " ") }
    static func searchPage(_ s: Song) -> URL {
        var c = URLComponents(string: "https://music.youtube.com/search")!
        c.queryItems = [.init(name: "q", value: query(s))]
        return URL(string: c.url!.absoluteString + "#songs")!
    }

    /// Palabras sin acentos ni signos, y sin lo que añaden los nombres («Remastered», «feat.»…).
    static func words(_ text: String) -> Set<String> {
        let noise: Set<String> = ["feat", "ft", "remaster", "remastered", "version", "versión", "official", "audio", "video", "lyrics", "the", "a", "el", "la", "los", "las", "de", "of", "and", "y", "from", "with", "con"]
        let plain = Groups.plain(text)
        return Set(plain.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !noise.contains($0) && !($0.count == 4 && Int($0).map { 1900...2099 ~= $0 } == true) })
    }
    private static func overlap(_ a: Set<String>, _ b: Set<String>) -> Double { a.isEmpty || b.isEmpty ? 0 : Double(a.intersection(b).count) / Double(min(a.count, b.count)) }

    /// De 0 a 1: cuánto se parece lo encontrado a la canción.
    static func score(_ s: Song, _ c: Candidate) -> Double {
        let title = overlap(words(s.name), words(c.title))
        let artist = s.artist.isEmpty ? 0.5 : max(overlap(words(s.artist), words(c.artist)), overlap(words(s.artist), words(c.title)))
        var time = 0.5
        if let a = s.seconds, let b = c.seconds { let d = abs(a - b); time = d <= 3 ? 1 : d <= 8 ? 0.7 : d <= 20 ? 0.3 : 0 }
        return title * 0.45 + artist * 0.3 + time * 0.25
    }

    /// Lo que delata otra versión: si el nombre de Apple Music no lo dice, no es la misma canción.
    static let otherVersion: Set<String> = ["tribute", "tributo", "homenaje", "cover", "covers", "karaoke", "instrumental", "remix", "remixed", "live", "directo", "vivo",
        "acoustic", "acustica", "acustico", "sped", "slowed", "reverb", "nightcore", "8d", "piano", "orchestral", "orquestal", "lofi", "mashup", "parody", "parodia", "rendition", "made", "famous", "style"]
    private static func all(_ text: String) -> Set<String> { Set(Groups.plain(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)) }

    /// La misma canción, sin dudas: mismo artista, mismo nombre, duración casi igual y nada de versiones.
    static func exact(_ s: Song, _ c: Candidate) -> Bool {
        let name = words(s.name), title = words(c.title)
        let sameName = !name.isEmpty && name == title
        let artist = words(s.artist), theirs = words(c.artist)
        let sameArtist = !artist.isEmpty && artist.isSubset(of: theirs.union(words(c.title)))
        let time = s.seconds.flatMap { a in c.seconds.map { abs(a - $0) <= 6 } } ?? false
        return sameName && sameArtist && time && !imitation(s, c)
    }
    /// Tributo, versión, karaoke…, que el original no dice ser.
    static func imitation(_ s: Song, _ c: Candidate) -> Bool {
        let theirs = all(c.title + " " + c.artist + " " + c.album).intersection(otherVersion)
        return !theirs.subtracting(all(s.name + " " + s.album)).isEmpty
    }

    static func judge(_ s: Song, _ found: [Candidate]) -> Verdict {
        if let best = found.first(where: { exact(s, $0) }) { return .sure(best) }
        // Lo demás nunca se marca solo: se enseña para que lo decida él.
        let ranked = found.map { ($0, score(s, $0) - (imitation(s, $0) ? 0.3 : 0)) }.sorted { $0.1 > $1.1 }
        // Sin la oficial, lo más parecido que haya, para que él escuche y decida. Solo «no encontrada» si no sale nada.
        guard !ranked.isEmpty else { return .missing }
        return .doubtful(ranked.prefix(3).map(\.0))
    }

    /// ¿Ya está en la biblioteca? Por nombre y artista, sin fijarse en mayúsculas ni signos.
    static func have(_ s: Song, in tracks: [Track]) -> Bool {
        let name = words(s.name), artist = words(s.artist)
        return tracks.contains { t in name == words(t.title) && (artist.isEmpty || sameArtist(artist, t)) }
    }
    private static func sameArtist(_ artist: Set<String>, _ t: Track) -> Bool { max(overlap(artist, words(t.artist)), overlap(artist, words(t.album))) >= 0.5 }

    /// Una que se le parece mucho: mismo nombre de otro artista, o casi el mismo nombre del mismo artista.
    static func similar(_ s: Song, in tracks: [Track]) -> Track? {
        let name = words(s.name), artist = words(s.artist)
        guard !name.isEmpty else { return nil }
        return tracks.first { t in
            let theirs = words(t.title)
            return name == theirs || overlap(name, theirs) >= 0.75 && (artist.isEmpty || sameArtist(artist, t))
        }
    }

    /// Lo que se guarda en la carpeta de la biblioteca, para no volver a preguntar a YouTube al abrir la app otra vez.
    struct Found: Codable { var song: Song, verdict: Verdict }

    /// Busca en YouTube Music sin cuenta, con el descargador, que espera un segundo entre consulta y consulta.
    /// Si falla (sin red, respuesta rara) lanza error: [] es solo «YouTube no tiene nada».
    static func search(_ s: Song, tool: URL, run: (URL, [String]) async throws -> Data) async throws -> [Candidate] {
        let data = try await run(tool, ["-J", "--playlist-items", "1-3", "--skip-download", "--no-warnings", "--sleep-requests", "1", searchPage(s).absoluteString])
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MediaFinisher.Failure("YouTube Music no ha contestado bien.") }
        return (root["entries"] as? [[String: Any]] ?? []).compactMap { e in
            guard let id = e["id"] as? String, id.count == 11 else { return nil }
            let artists = (e["artists"] as? [String])?.joined(separator: ", ") ?? (e["artist"] as? String) ?? (e["channel"] as? String) ?? ""
            return Candidate(id: id, title: (e["track"] as? String) ?? (e["title"] as? String) ?? "", artist: artists, album: (e["album"] as? String) ?? "", seconds: e["duration"] as? Double)
        }
    }
}
