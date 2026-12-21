import AVFoundation

/// Cambia título, artista, grupo y carátula dentro del archivo, sin recomprimir el sonido ni la imagen.
enum TagEditor {
    /// `album` es lo que en la app se llama «Grupo» (ver Groups.swift).
    struct Tags: Sendable, Equatable { var title: String, artist: String, album: String }
    enum Art: Sendable { case keep, remove, replace(Data) }

    /// Formatos en los que macOS sabe escribir. En el resto (mp3, wav, flac…) los datos se guardan aparte.
    static func fileType(_ ext: String) -> AVFileType? {
        switch ext.lowercased() {
        case "m4a": .m4a
        // «m4v» es el mismo contenedor que mp4, pero con etiquetas completas (artista, álbum, comentario).
        case "mp4", "m4v": .m4v
        case "mov": .mov
        default: nil
        }
    }

    /// Escribe una copia con los datos nuevos en `output`. El original no se toca.
    static func rewrite(_ url: URL, tags: Tags, art: Art, to output: URL) async throws {
        guard let type = fileType(url.pathExtension) else { throw MediaFinisher.Failure("Este formato no guarda datos dentro.") }
        let asset = AVURLAsset(url: url)
        let common = try await asset.load(.commonMetadata)
        var picture: Data?
        switch art {
        case .remove: break
        case .replace(let data): picture = data
        case .keep:
            if let item = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork).first {
                picture = try await item.load(.dataValue)
            }
        }
        let mine: Set<AVMetadataKey> = [.commonKeyTitle, .commonKeyArtist, .commonKeyAlbumName, .commonKeyArtwork]
        let rest = try await asset.load(.metadata).filter { item in
            if let key = item.commonKey, mine.contains(key) { return false }
            return !["uiso/perf", "uiso/albm", "uiso/titl", "uiso/thmb"].contains(item.identifier?.rawValue ?? "")
        }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw MediaFinisher.Failure("macOS no ha podido abrir el archivo para cambiarlo.")
        }
        export.outputURL = output
        export.outputFileType = type
        export.metadata = rest + items(tags, picture: picture)
        await export.export()
        guard export.status == .completed else {
            throw MediaFinisher.Failure("No se ha podido guardar: \(export.error?.localizedDescription ?? "error desconocido")")
        }
    }

    static func items(_ tags: Tags, picture: Data?) -> [AVMetadataItem] {
        func item(_ id: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol) -> AVMutableMetadataItem {
            let i = AVMutableMetadataItem()
            i.identifier = id
            i.value = value
            i.extendedLanguageTag = "und"
            return i
        }
        var all = [item(.iTunesMetadataSongName, tags.title as NSString)]
        if !tags.artist.isEmpty { all.append(item(.iTunesMetadataArtist, tags.artist as NSString)) }
        if !tags.album.isEmpty { all.append(item(.iTunesMetadataAlbum, tags.album as NSString)) }
        if let picture {
            let i = item(.iTunesMetadataCoverArt, picture as NSData)
            i.dataType = kCMMetadataBaseDataType_JPEG as String
            all.append(i)
        }
        return all
    }

    /// «Canción - Artista», en el mismo orden que se ve en la lista. Lo que falte se salta. El grupo ya no va en el nombre.
    static func fileName(_ tags: Tags, old: String) -> String {
        let mute = " (sin sonido)"
        let name = [tags.title, tags.artist].filter { !$0.isEmpty }.joined(separator: " - ")
        return MediaFinisher.safeName(name) + (old.hasSuffix(mute) ? mute : "")
    }

    /// Cómo las nombraba AlvidiPlay antes al editar: «Artista - Canción». Recién bajadas llevaban solo el título.
    static func oldFileName(_ tags: Tags, old: String) -> String {
        fileName(.init(title: tags.artist.isEmpty ? tags.title : tags.artist + " - " + tags.title, artist: "", album: ""), old: old)
    }
    /// Como las nombraba con grupo: «Canción - Artista - Grupo».
    static func groupFileName(_ tags: Tags, old: String) -> String {
        let mute = " (sin sonido)"
        return MediaFinisher.safeName([tags.title, tags.artist, tags.album].filter { !$0.isEmpty }.joined(separator: " - ")) + (old.hasSuffix(mute) ? mute : "")
    }

    /// Los títulos de YouTube suelen ser «Artista - Canción (Official Video)». Los separa y quita la coletilla.
    static func split(_ title: String) -> (artist: String, title: String)? {
        for dash in [" - ", " – ", " — "] {
            guard let cut = title.range(of: dash) else { continue }
            let artist = title[..<cut.lowerBound].trimmingCharacters(in: .whitespaces)
            let noise = #"\s*[\(\[][^\)\]]*\b(official|oficial|video|vídeo|lyrics?|letra|audio|visualizer|hd|hq|4k|remaster(ed)?|mix|version)\b[^\)\]]*[\)\]]"#
            var song = String(title[cut.upperBound...]).replacingOccurrences(of: noise, with: "", options: [.regularExpression, .caseInsensitive])
            if let bar = song.range(of: " | ") { song = String(song[..<bar.lowerBound]) }
            song = song.trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty, !song.isEmpty { return (artist, song) }
        }
        return nil
    }
}
