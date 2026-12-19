import AVFoundation

/// Qué se guarda de un vídeo de YouTube.
enum DownloadMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case audio, videoAudio, videoOnly
    var id: String { rawValue }
    var label: String {
        switch self {
        case .audio: "Solo sonido"
        case .videoAudio: "Vídeo + sonido"
        case .videoOnly: "Vídeo sin sonido"
        }
    }
    var kind: Track.Kind { self == .audio ? .music : .video }
}

/// Une las pistas descargadas y escribe título, autor y carátula, sin recomprimir (no se pierde calidad).
/// Lo hace el propio macOS con AVFoundation, así que no hace falta ffmpeg. Vale igual para iPhone.
enum MediaFinisher {
    struct Info: Sendable {
        var title: String
        var artist: String
        var album = ""
        var source: String
        var artwork: Data?
    }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func finish(_ files: [URL], mode: DownloadMode, info: Info, into folder: URL) async throws -> URL {
        let composition = AVMutableComposition()
        var wanted: [AVMediaType] = []
        if mode != .audio { wanted.append(.video) }
        if mode != .videoOnly { wanted.append(.audio) }

        for type in wanted {
            var done = false
            for file in files where !done {
                let asset = AVURLAsset(url: file)
                guard let track = try? await asset.loadTracks(withMediaType: type).first else { continue }
                let range = try await realRange(of: track, in: asset)
                guard let target = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try target.insertTimeRange(range, of: track, at: .zero)
                if type == .video { target.preferredTransform = try await track.load(.preferredTransform) }
                done = true
            }
            if !done { throw Failure(type == .audio ? "La descarga no trae sonido." : "La descarga no trae imagen.") }
        }

        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure("macOS no ha podido preparar el archivo.")
        }
        let partial = files[0].deletingLastPathComponent().appendingPathComponent("listo-\(UUID().uuidString)")
        export.outputURL = partial
        export.outputFileType = mode == .audio ? .m4a : .m4v // mismo contenedor que mp4, con etiquetas completas
        export.metadata = metadata(info)
        await export.export()
        guard export.status == .completed else {
            throw Failure("No se ha podido guardar el archivo: \(export.error?.localizedDescription ?? "error desconocido")")
        }
        let name = TagEditor.fileName(.init(title: info.title, artist: info.artist, album: info.album), old: mode == .videoOnly ? " (sin sonido)" : "")
        let final = freeURL(folder: folder, name: name, ext: mode == .audio ? "m4a" : "mp4")
        try FileManager.default.moveItem(at: partial, to: final)
        return final
    }

    /// Los archivos de YouTube vienen a trozos y macOS les calcula el doble de duración: se quedaría la mitad en negro.
    /// Se mira dónde acaba de verdad la última muestra.
    private static func realRange(of track: AVAssetTrack, in asset: AVAsset) async throws -> CMTimeRange {
        let claimed = try await track.load(.timeRange)
        let start = try await track.load(.segments).first { !$0.isEmpty }?.timeMapping.source.start ?? .zero
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return claimed }
        var end = CMTime.zero
        while let buffer = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(buffer) > 0 else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(buffer), length = CMSampleBufferGetDuration(buffer)
            end = CMTimeMaximum(end, length.isNumeric ? time + length : time)
        }
        let real = end - start
        guard reader.status == .completed, real > .zero else { return claimed }
        return CMTimeRange(start: claimed.start, duration: CMTimeMinimum(claimed.duration, real))
    }

    private static func metadata(_ info: Info) -> [AVMetadataItem] {
        let comment = AVMutableMetadataItem()
        comment.identifier = .iTunesMetadataUserComment
        comment.value = info.source as NSString
        comment.extendedLanguageTag = "und"
        return TagEditor.items(.init(title: info.title, artist: info.artist, album: info.album), picture: info.artwork) + [comment]
    }

    static func safeName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        var name = title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        // El límite de macOS son 255 bytes por nombre; se deja sitio para el añadido y la extensión.
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Sin título" : name
    }

    static func freeURL(folder: URL, name: String, ext: String) -> URL {
        var url = folder.appendingPathComponent("\(name).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(n).\(ext)")
            n += 1
        }
        return url
    }
}
