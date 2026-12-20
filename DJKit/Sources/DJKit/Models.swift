import Foundation

// Contrato compartido de DJKit. Los tres módulos (Analysis, Ordering, Mixing)
// solo se comunican a través de estos tipos. No cambiar sin avisar a los demás.

/// Tonalidad en notación Camelot (1A...12B). A = menor, B = mayor.
public struct CamelotKey: Codable, Hashable, Sendable, CustomStringConvertible {
    public var number: Int      // 1...12
    public var isMajor: Bool    // true = B, false = A
    public init(number: Int, isMajor: Bool) { self.number = number; self.isMajor = isMajor }
    public var description: String { "\(number)\(isMajor ? "B" : "A")" }
}

/// Resultado del análisis de una canción. Se guarda en caché (JSON) por archivo.
public struct TrackAnalysis: Codable, Hashable, Sendable {
    public var fileURL: URL
    public var fileModified: Date          // para invalidar la caché
    public var duration: TimeInterval      // segundos
    public var bpm: Double                 // 0 si no se pudo detectar
    public var bpmConfidence: Double       // 0...1
    public var firstBeat: TimeInterval     // segundos hasta el primer beat (rejilla)
    public var key: CamelotKey?            // nil si no se pudo detectar
    public var keyConfidence: Double       // 0...1
    public var energy: Double              // 0...1 (loudness + densidad de onsets)
    public var energyCurve: [Float]        // energía por ventana de 1 s, normalizada 0...1
    public var mixInPoint: TimeInterval    // donde empieza la parte "buena" tras la intro silenciosa
    public var mixOutPoint: TimeInterval   // donde empezar a salir (inicio del outro), alineado a beat

    public init(fileURL: URL, fileModified: Date, duration: TimeInterval, bpm: Double,
                bpmConfidence: Double, firstBeat: TimeInterval, key: CamelotKey?,
                keyConfidence: Double, energy: Double, energyCurve: [Float],
                mixInPoint: TimeInterval, mixOutPoint: TimeInterval) {
        self.fileURL = fileURL; self.fileModified = fileModified; self.duration = duration
        self.bpm = bpm; self.bpmConfidence = bpmConfidence; self.firstBeat = firstBeat
        self.key = key; self.keyConfidence = keyConfidence; self.energy = energy
        self.energyCurve = energyCurve; self.mixInPoint = mixInPoint; self.mixOutPoint = mixOutPoint
    }

    /// Duración de un beat en segundos (0 si no hay BPM).
    public var beatLength: TimeInterval { bpm > 0 ? 60.0 / bpm : 0 }
}

/// Transición planificada entre la canción i y la i+1 del set.
public struct PlannedTransition: Codable, Hashable, Sendable {
    public var outStart: TimeInterval       // segundo de la canción saliente donde empieza la mezcla
    public var inStart: TimeInterval        // segundo de la canción entrante donde arranca
    public var lengthBeats: Int             // 8, 16 o 32
    public var tempoMatch: Bool             // false si los BPM están demasiado lejos (crossfade simple)
    public init(outStart: TimeInterval, inStart: TimeInterval, lengthBeats: Int, tempoMatch: Bool) {
        self.outStart = outStart; self.inStart = inStart; self.lengthBeats = lengthBeats; self.tempoMatch = tempoMatch
    }
}

/// Sesión de DJ ya ordenada y planificada, lista para el motor de mezcla.
public struct DJSet: Codable, Hashable, Sendable {
    public var tracks: [TrackAnalysis]               // en orden de reproducción
    public var transitions: [PlannedTransition]      // count == tracks.count - 1
    public init(tracks: [TrackAnalysis], transitions: [PlannedTransition]) {
        self.tracks = tracks; self.transitions = transitions
    }
}
