import Foundation

/// Los grupos juntan lo que es del mismo mundo: Dragon Ball, Dragon Ball Z, Dragon Ball GT…
/// El grupo va escrito en el campo «álbum» del archivo, que es el que leen los demás programas.
/// Da igual cómo se escriba: «dragonball gt» y «Dragon Ball GT» son el mismo.
enum Groups {
    struct Item: Identifiable, Equatable { let name: String, count: Int; var id: String { Groups.key(name) } }

    static func plain(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
    static func key(_ s: String) -> String { plain(s).filter { $0.isLetter || $0.isNumber } }
    private static func split(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map(String.init) }
    private static func words(_ s: String) -> [String] { split(s).map(key) }

    /// Por dónde empieza: «Dragon Ball GT» da dragon, dragonball y dragonballgt.
    private static func starts(_ words: [String]) -> [String] { words.indices.map { words[...$0].joined() } }

    /// ¿Es de ese grupo o de uno de su mundo? Dragon Ball GT entra en Dragon Ball, pero no al revés.
    static func belongs(_ name: String, to group: String) -> Bool {
        let k = key(group)
        return !k.isEmpty && (key(name) == k || starts(words(name)).contains(k))
    }

    /// Los grupos que hay. Si dos comparten al menos dos palabras del principio, también su mundo, aunque nadie lo haya escrito.
    static func all(in tracks: [Track]) -> [Item] {
        var spellings: [String: [String: Int]] = [:]
        for t in tracks where !key(t.album).isEmpty { spellings[key(t.album), default: [:]][t.album, default: 0] += 1 }
        var names = spellings.mapValues { $0.max { ($0.value, $1.key) < ($1.value, $0.key) }!.key }
        let written = names.values.sorted()
        for (i, a) in written.enumerated() {
            for b in written[(i + 1)...] {
                var shared = zip(words(a), words(b)).prefix { $0 == $1 }.count
                let parts = split(a)
                while shared > 0, parts[shared - 1].count < 3 { shared -= 1 } // que no acabe en «de» u «of»
                guard shared >= 2 else { continue }
                let world = parts.prefix(shared).joined(separator: " ")
                if names[key(world)] == nil { names[key(world)] = world }
            }
        }
        return names.values.map { name in Item(name: name, count: tracks.filter { belongs($0.album, to: name) }.count) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Los que no están dentro de otro.
    static func worlds(_ items: [Item]) -> [Item] { items.filter { i in !items.contains { $0 != i && belongs(i.name, to: $0.name) } } }

    /// Cómo queda un grupo al cambiar el nombre de su mundo: de Dragon Ball a Bola de Dragón, «Dragon Ball GT» pasa a «Bola de Dragón GT».
    static func renamed(_ name: String, from group: String, to new: String) -> String {
        guard belongs(name, to: group) else { return name }
        let k = key(group)
        var i = name.startIndex
        while i < name.endIndex, key(String(name[..<i])) != k { i = name.index(after: i) }
        return new + name[i...]
    }

    /// Qué recomendar mientras se escribe. Con el campo vacío, se guía por el título de la canción.
    static func suggestions(_ typed: String, hint: String, from items: [Item], limit: Int = 5) -> [String] {
        let t = key(typed)
        func joined(_ s: String) -> Set<String> {
            let w = words(s)
            return Set(w.indices.flatMap { starts(Array(w[$0...])) })
        }
        let said = joined(typed.isEmpty ? hint : typed)
        func rank(_ name: String) -> Int? {
            let w = words(name), k = key(name)
            // El mundo de la canción: «Dragon Ball Opening» recomienda Dragon Ball Z y GT.
            let sameWorld = starts(w).dropFirst().contains(where: said.contains)
            if t.isEmpty { return said.contains(k) ? 0 : sameWorld ? 1 : nil }
            if k.hasPrefix(t) { return 0 }
            if w.indices.contains(where: { w[$0...].joined().hasPrefix(t) }) { return 1 }
            if sameWorld || said.contains(k) { return 2 }
            return t.count >= 4 && resembles(Array(t), Array(k)) ? 3 : nil
        }
        return items.filter { $0.name != typed }
            .compactMap { i in rank(i.name).map { (i.name, $0) } }
            .enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }
            .prefix(limit).map(\.element.0)
    }
}

/// ¿Se parece lo escrito al principio de la palabra? Cuenta letras de más, de menos, cambiadas o bailadas.
func resembles(_ typed: [Character], _ word: [Character]) -> Bool {
    let allowed = typed.count < 4 ? 0 : typed.count < 8 ? 1 : 2
    guard word.count + allowed >= typed.count else { return false }
    var before: [Int] = [], last = Array(0...word.count)
    for i in 1...typed.count {
        var row = [i]
        for j in 1...max(1, word.count) where j <= word.count {
            var best = min(row[j - 1] + 1, last[j] + 1, last[j - 1] + (typed[i - 1] == word[j - 1] ? 0 : 1))
            if i > 1, j > 1, typed[i - 1] == word[j - 2], typed[i - 2] == word[j - 1] { best = min(best, before[j - 2] + 1) }
            row.append(best)
        }
        before = last; last = row
    }
    return last.min()! <= allowed // el mínimo permite escribir solo el comienzo
}
