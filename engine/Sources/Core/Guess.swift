import Foundation

/// Propone nombre, artista y grupo para lo que se acaba de bajar, con lo que dice YouTube y con cómo está ordenado lo demás.
/// Solo propone: quien decide es el usuario.
enum Guess {
    /// Lo que YouTube cuenta de un vídeo.
    struct Source: Codable, Equatable, Sendable {
        var title = "", channel = ""
        /// Solo los trae la música oficial.
        var track: String?, artist: String?, album: String?
        var tags: [String] = []
    }

    static func tags(_ s: Source, among library: [Track]) -> TagEditor.Tags {
        let old = library.filter { !$0.album.isEmpty }
        let channel = cleanChannel(s.channel)
        let split = s.track == nil ? TagEditor.split(strip(s.title)) : nil
        let group = known(s, Groups.all(in: old)) ?? fresh(s, channel)

        var title = strip(s.track ?? s.title), artist = s.artist ?? channel, sure = s.artist != nil
        func mentions(_ text: String) -> Bool { !group.isEmpty && spans(text).contains(Groups.key(group)) }
        // «Artista - Canción», salvo que uno de los dos lados sea el grupo o algo como «Main Theme».
        if let split, !mentions(split.artist), !mentions(split.title), !plain(split.title), !about(split.artist) {
            title = split.title
            if s.artist == nil { artist = split.artist; sure = true }
        }
        // «Test Drive (How to train your Dragon Theme)»: el grupo ya va en su sitio.
        if !group.isEmpty { title = without(title) { mentions($0) } }

        func same(_ name: String) -> String? { old.first { Groups.key($0.artist) == Groups.key(name) && !Groups.key(name).isEmpty }?.artist }
        if let spelled = same(artist) { artist = spelled }
        else if !sure, !group.isEmpty, !s.tags.contains(where: { Groups.key($0) == Groups.key(channel) }),
                s.title.range(of: "remix|cover|version|versión|mashup", options: [.regularExpression, .caseInsensitive]) == nil {
            // Un canal cualquiera que sube música de un grupo donde casi todo es del mismo: será de él.
            let mates = old.filter { Groups.belongs($0.album, to: group) && !$0.artist.isEmpty }
            let most = Dictionary(grouping: mates) { Groups.key($0.artist) }.values.max { $0.count < $1.count } ?? []
            if most.count >= 3, most.count * 10 >= mates.count * 6 { artist = most[0].artist }
        }
        return .init(title: title.isEmpty ? s.title : title, artist: artist, album: group)
    }

    // MARK: El grupo

    /// Uno de los que ya hay: en el título, en el disco o en las etiquetas del vídeo. Gana el más concreto.
    private static func known(_ s: Source, _ groups: [Groups.Item]) -> String? {
        let all = groups.map { ($0.name, Groups.key($0.name)) }.sorted { $0.1.count > $1.1.count }
        for text in [s.album ?? "", s.title] {
            let said = spans(text)
            if let g = all.first(where: { said.contains($0.1) }) { return g.0 }
        }
        let tags = s.tags.map(spans), loose = spans(s.tags.filter { !$0.contains(" ") }.joined(separator: " "))
        // Hay quien pone etiquetas que no vienen a cuento: una suelta entre muchas no vale.
        return all.first { _, k in
            let n = tags.filter { $0.contains(k) }.count
            return s.tags.contains { Groups.key($0) == k } || n * 4 >= max(tags.count, 1) || (n == 0 && loose.contains(k))
        }?.0
    }

    /// Uno nuevo, solo si hay buenas pistas. Si no, vacío: mejor nada que algo inventado.
    private static func fresh(_ s: Source, _ channel: String) -> String {
        if let album = s.album, album.range(of: "soundtrack|\\bost\\b|banda sonora|\\bscore\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            let name = without(album) { _ in true }.replacingOccurrences(of: "(?i)[\\s:,-]*(original|motion picture|official|game|series|soundtrack|ost|banda sonora( original)?|score)\\b.*$", with: "", options: .regularExpression)
            return tidy(name.components(separatedBy: ": ")[0])
        }
        // «Test Drive (How to train your Dragon Theme)».
        if let r = s.title.range(of: "(?i)(?<=[(\\[])[^()\\[\\]'’]{4,40}(?= (theme|ost|soundtrack)[)\\]])", options: .regularExpression), !plain(String(s.title[r])) { return tidy(String(s.title[r])) }
        // Una etiqueta que está en el título y se repite en las demás.
        let bare = strip(s.title), title = spans(bare), split = TagEditor.split(bare)
        var mine = [Groups.key(channel), Groups.key(s.artist ?? ""), Groups.key(s.track ?? "")]
        // En «Queen - Bohemian Rhapsody», ni el artista ni la canción son un grupo.
        if let split, !about(split.artist), !about(split.title), !plain(split.title) { mine += [Groups.key(split.artist), Groups.key(split.title)] }
        // Hay quien parte los nombres en palabras sueltas («star», «trek»): si van juntas en el título, se juntan.
        var joined: [String] = []
        for tag in s.tags {
            if let last = joined.last, !tag.contains(" "), Groups.plain(bare).contains(Groups.plain(last + " " + tag)), !plain(tag) { joined[joined.count - 1] = last + " " + tag } else { joined.append(tag) }
        }
        let tags = joined.map(spans)
        let best = joined.enumerated().compactMap { i, tag -> (String, Int, Int)? in
            let k = Groups.key(tag)
            guard k.count >= 4, title.contains(k), !mine.contains(k), !plain(tag), !k.allSatisfy(\.isNumber) else { return nil }
            let n = tags.filter { $0.contains(k) }.count
            // La primera etiqueta suele ser de lo que va: pide menos.
            let start = bare.range(of: tag, options: [.caseInsensitive, .diacriticInsensitive]).map { bare.distance(from: bare.startIndex, to: $0.lowerBound) } ?? 999
            let first = i == 0 && (tags.count <= 4 || tag.contains(" ") || joined.filter { Groups.key($0).contains(k) }.count >= 2)
            return first || (n >= 3 && n * 4 >= tags.count) ? (tag, n, -start) : nil
        }.max { ($0.1, $0.2) < ($1.1, $1.2) }
        if let best { return tidy(spelled(best.0, in: s.title)) }
        // «Dragon Ball GT: …», «Dragon Ball GT Opening», «… (from Shrek)».
        let flat = without(bare) { _ in true }
        for pattern in ["(?i)\\((?:from|de) [\"“«]([^\"”»():]{3,40})[^\"”»()]*[\"”»]\\)", "^([^:,|()\\-–—]{4,40})[^:|()\\-–—]{0,20}: ", "(?i)^([^:|()]{4,40}?) [-–—] .*\\b(?:theme|opening|ending|ost|soundtrack)$", "(?i)^([^:|()\\-–—]{4,40}?) (?:opening|ending|intro|main theme|theme|ost|soundtrack)\\b"] {
            let t = pattern.contains("from|de") ? s.title : flat
            guard let r = try? NSRegularExpression(pattern: pattern), let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let range = Range(m.range(at: 1), in: t) else { continue }
            let name = String(t[range])
            if !plain(name), !mine.contains(Groups.key(name)) { return tidy(name) }
        }
        return ""
    }

    // MARK: Limpiar

    /// Quita lo que no es parte del nombre: «(Official Video)», «[4K]», «| Letra»…
    static func strip(_ title: String) -> String {
        let noise = "official|oficial|lyrics?|letra|audio|video|vídeo|videoclip|visuali[sz]er|hd|hq|4k|1080p|60fps|m/?v|remaster(ed|izado)?|full|free|download|prod|copyright|subtitulad[oa]|sub español|with|and|con|en|in|music|musica|música|\\d{4}|[&+/,.-]"
        func junk(_ s: String) -> Bool { s.range(of: "^\\s*((\(noise))(\\s+|$))+$", options: [.regularExpression, .caseInsensitive]) != nil }
        var t = without(title) { junk($0) || $0.range(of: "^\\s*((feat|ft)\\b|(from|de) [\"“«])", options: [.regularExpression, .caseInsensitive]) != nil }
        t = t.replacingOccurrences(of: "(?i)^0\\d[ .)-]+|\\.(mpe?g|mp4|avi|wmv|mov|mp3)$", with: "", options: .regularExpression)
        for mark in [" | ", " - ", " – ", " — ", " // "] {
            var parts = t.components(separatedBy: mark)
            while parts.count > 1, junk(parts.last!) { parts.removeLast() }
            t = parts.joined(separator: mark)
        }
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? title : t
    }

    private static func without(_ text: String, where bad: (String) -> Bool) -> String {
        var t = text
        for m in (try? NSRegularExpression(pattern: "\\s*[(\\[【]([^()\\[\\]【】]*)[)\\]】]"))?.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() ?? [] {
            guard let whole = Range(m.range, in: text), let inside = Range(m.range(at: 1), in: text), bad(String(text[inside])) else { continue }
            t.removeSubrange(Range(m.range, in: t) ?? whole)
        }
        let left = t.trimmingCharacters(in: .whitespaces)
        return left.isEmpty ? text : left
    }

    /// «Secret Level Season 2 Trailer Song» habla de la canción: no es un artista.
    private static func about(_ s: String) -> Bool { s.range(of: "\\b(trailer|theme|opening|ending|season|temporada|ost|soundtrack|song)\\b", options: [.regularExpression, .caseInsensitive]) != nil }

    private static func cleanChannel(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "( - Topic|VEVO|\\s+(official|oficial)( channel)?)$", with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? s : t
    }

    /// Palabras que no dicen de qué es una canción.
    private static func plain(_ s: String) -> Bool {
        let common: Set<String> = ["the", "a", "el", "la", "de", "of", "epic", "version", "music", "musica", "orchestral", "orchestra", "orquestal", "cover", "theme", "themes", "main", "title", "soundtrack", "ost", "opening",
                                   "ending", "intro", "outro", "trailer", "song", "songs", "remix", "trap", "official", "full", "anime", "game", "games", "movie", "film", "video", "audio", "cinematic", "piano", "guitar",
                                   "rock", "metal", "pop", "live", "original", "extended", "battle", "intense", "lyrics", "letra", "cancion", "tema", "principal", "banda", "sonora", "instrumental", "score", "best", "hour", "netflix", "new", "spanish", "espanol", "castellano", "latino"]
        return Groups.plain(s).split { !$0.isLetter && !$0.isNumber }.allSatisfy { common.contains(String($0)) || $0.allSatisfy(\.isNumber) }
    }

    /// Todas las tiras de palabras seguidas, pegadas: «Star Wars Theme» tiene star, starwars, wars…
    private static func spans(_ s: String) -> Set<String> {
        let w = s.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map { Groups.key(String($0)) }
        var out = Set<String>()
        for i in w.indices { var k = ""; for j in i..<min(i + 7, w.count) { k += w[j]; out.insert(k) } }
        return out
    }

    /// Como está escrito en el título, que suele llevar bien las mayúsculas.
    private static func spelled(_ tag: String, in title: String) -> String { title.range(of: tag, options: [.caseInsensitive, .diacriticInsensitive]).map { String(title[$0]) } ?? tag }

    /// «STAR WARS» o «star wars» quedan como «Star Wars». Las siglas cortas se respetan.
    private static func tidy(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t == t.lowercased() || (t == t.uppercased() && t.count > 4) else { return t }
        return t.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: " ")
    }
}
