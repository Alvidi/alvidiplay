import Foundation

/// Una canción o un vídeo de la biblioteca. Hoy es siempre un archivo de verdad dentro de la carpeta del usuario.
struct Track: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case music, video }

    /// De dónde sale lo que suena. Lo bajado de YouTube es local: ya es un archivo en el Mac.
    enum Source: Sendable { case local, cloud }
    var source: Source { url.isFileURL ? .local : .cloud }

    /// Ruta dentro de la carpeta de la biblioteca («Música/Canción.m4a»).
    let id: String
    let url: URL
    let kind: Kind
    var title: String
    var artist: String
    /// En la app se llama «Grupo»: el mundo al que pertenece (ver Groups.swift).
    var album: String = ""
    /// El vídeo de YouTube del que salió (su identificador), si se sabe: va en el comentario del archivo.
    var youtube: String?
    var duration: Double
    var added: Date
    /// Cuándo cambió el archivo: así una carátula nueva no se confunde con la vieja.
    var modified: Date = .distantPast

    var tags: TagEditor.Tags { .init(title: title, artist: artist, album: album) }
    var writable: Bool { TagEditor.fileType(url.pathExtension) != nil }

    static let audioExtensions: Set<String> = ["m4a", "mp3", "aac", "wav", "aif", "aiff", "flac", "caf"]
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov"]

    static func kind(forExtension ext: String) -> Kind? {
        let e = ext.lowercased()
        if audioExtensions.contains(e) { return .music }
        if videoExtensions.contains(e) { return .video }
        return nil
    }
}

func clockText(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds.rounded(.down))
    return s >= 3600
        ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        : String(format: "%d:%02d", s / 60, s % 60)
}
