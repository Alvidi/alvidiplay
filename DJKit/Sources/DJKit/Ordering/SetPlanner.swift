import Foundation

/// Ordena una lista de canciones analizadas y planifica las transiciones del set.
public struct SetPlanner: Sendable {

    /// Forma de la curva de energía a lo largo del set.
    public enum EnergyArc: String, Codable, Hashable, Sendable, CaseIterable {
        case warmUpPeakCoolDown   // calentamiento, pico (~70 %) y bajada
        case steady               // energía estable
        case rising               // de menos a más
    }

    public struct Options: Hashable, Sendable {
        public var energyArc: EnergyArc
        /// Máximo estiramiento de tempo relativo (0.06 = ±6 %).
        public var maxTempoStretch: Double
        /// Longitud preferida de mezcla en beats (se ajusta a 8/16/32).
        public var preferredTransitionBeats: Int
        /// Canción fija para empezar (si está en la lista).
        public var startWith: URL?
        /// Semilla para variar el orden entre sesiones. nil = orden "óptimo" fijo.
        public var shuffleSeed: UInt64?

        public init(energyArc: EnergyArc = .warmUpPeakCoolDown,
                    maxTempoStretch: Double = 0.06,
                    preferredTransitionBeats: Int = 16,
                    startWith: URL? = nil,
                    shuffleSeed: UInt64? = nil) {
            self.energyArc = energyArc
            self.maxTempoStretch = maxTempoStretch
            self.preferredTransitionBeats = preferredTransitionBeats
            self.startWith = startWith
            self.shuffleSeed = shuffleSeed
        }
    }

    public init() {}

    /// Devuelve el set ordenado con sus transiciones (count == tracks.count - 1).
    public func plan(_ tracks: [TrackAnalysis], options: Options = .init()) -> DJSet {
        let n = tracks.count
        if n == 0 { return DJSet(tracks: [], transitions: []) }
        if n == 1 { return DJSet(tracks: tracks, transitions: []) }

        var fixed: Int? = nil
        if let start = options.startWith {
            let target = start.standardizedFileURL
            fixed = tracks.firstIndex { $0.fileURL.standardizedFileURL == target }
        }

        let model = CostModel(tracks: tracks, options: options)
        let order = model.solve(fixedFirst: fixed, seed: options.shuffleSeed)
        let ordered = order.map { tracks[$0] }
        let transitions = TransitionPlanner.plan(ordered, options: options)
        return DJSet(tracks: ordered, transitions: transitions)
    }

    // MARK: - Tempo (público para que Mixing calcule la velocidad)

    /// Factor (1, 2 o 0.5) por el que multiplicar el BPM entrante para acercarlo
    /// al saliente (detección de medio/doble tiempo). nil si falta algún BPM.
    public static func tempoFoldFactor(outgoing a: Double, incoming b: Double) -> Double? {
        guard a > 0, b > 0 else { return nil }
        var best = 1.0
        var bestErr = abs(log(a / b))
        for k in [2.0, 0.5] {
            let err = abs(log(a / (b * k)))
            if err < bestErr - 1e-12 { best = k; bestErr = err }
        }
        return best
    }

    /// Estiramiento relativo necesario tras plegar medio/doble tiempo (0.03 = 3 %).
    public static func foldedStretch(outgoing a: Double, incoming b: Double) -> Double? {
        guard let k = tempoFoldFactor(outgoing: a, incoming: b) else { return nil }
        return abs(a / (b * k) - 1)
    }

    /// Velocidad de reproducción de la entrante para cuadrar con la saliente.
    public static func playbackRate(outgoing a: Double, incoming b: Double) -> Double? {
        guard let k = tempoFoldFactor(outgoing: a, incoming: b) else { return nil }
        return a / (b * k)
    }

    /// true si ambas tienen BPM y el estiramiento cabe en el máximo.
    public static func canTempoMatch(_ a: TrackAnalysis, _ b: TrackAnalysis, maxStretch: Double) -> Bool {
        guard let s = foldedStretch(outgoing: a.bpm, incoming: b.bpm) else { return false }
        return s <= maxStretch + 1e-9
    }
}
