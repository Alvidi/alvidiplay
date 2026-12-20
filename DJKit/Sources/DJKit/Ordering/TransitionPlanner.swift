import Foundation

/// Calcula los puntos de mezcla entre canciones ya ordenadas.
enum TransitionPlanner {

    static let lengths = [8, 16, 32]

    static func plan(_ set: [TrackAnalysis], options: SetPlanner.Options) -> [PlannedTransition] {
        guard set.count > 1 else { return [] }
        var result: [PlannedTransition] = []
        result.reserveCapacity(set.count - 1)
        // hasta dónde llega la mezcla de entrada de la canción actual (no salir antes)
        var notBefore: TimeInterval = 0
        for i in 0..<(set.count - 1) {
            let a = set[i], b = set[i + 1]
            let t = transition(from: a, to: b, notBefore: notBefore, options: options)
            result.append(t)
            notBefore = t.inStart + Double(t.lengthBeats) * mixBeatSeconds(a, b)
        }
        return result
    }

    /// Segundos por beat durante la mezcla: manda la saliente; si no tiene BPM, la entrante; si no, 120 BPM.
    static func mixBeatSeconds(_ a: TrackAnalysis, _ b: TrackAnalysis) -> TimeInterval {
        if a.beatLength > 0 { return a.beatLength }
        if b.beatLength > 0 { return b.beatLength }
        return 0.5
    }

    static func transition(from a: TrackAnalysis, to b: TrackAnalysis,
                           notBefore: TimeInterval, options: SetPlanner.Options) -> PlannedTransition {
        let beat = mixBeatSeconds(a, b)
        let match = SetPlanner.canTempoMatch(a, b, maxStretch: options.maxTempoStretch)

        // Punto de salida (inicio del outro), con respaldo si el análisis no es válido
        var outRaw = a.mixOutPoint
        if !(outRaw > 0 && outRaw < a.duration) {
            outRaw = max(0, a.duration - 32 * beat)
        }
        outRaw = max(outRaw, notBefore)
        var outStart = snap(outRaw, a, rounding: .toNearestOrAwayFromZero)

        // Punto de entrada
        var inRaw = b.mixInPoint
        if !(inRaw >= 0 && inRaw < b.duration) { inRaw = 0 }
        let inStart = snap(inRaw, b, rounding: .toNearestOrAwayFromZero)

        // Longitud: preferida, ajustada por energía y por compatibilidad de tempo
        var step = nearestStep(options.preferredTransitionBeats)
        let avgEnergy = (a.energy + b.energy) / 2
        // alta energía: mezclas cortas; tranquilas: mezclas largas
        if avgEnergy > 0.75 {
            step -= 1
        } else if avgEnergy < 0.35 && match {
            step += 1
        }
        if !match { step = min(step, 1) }                     // crossfade simple: máx 16
        step = min(max(step, 0), lengths.count - 1)

        // Ajustar al espacio disponible (outro de la saliente, resto de la entrante)
        let outRoom = a.duration - outStart
        let inRoom = b.duration - inStart
        while step > 0 {
            let secs = Double(lengths[step]) * beat
            if secs <= outRoom && secs <= inRoom * 0.5 { break }
            step -= 1
        }
        let lengthBeats = lengths[step]

        // Si ni 8 beats caben, adelantar la salida
        let need = Double(lengthBeats) * beat
        if outStart + need > a.duration {
            outStart = snap(max(0, a.duration - need), a, rounding: .down)
        }
        outStart = max(0, outStart)

        return PlannedTransition(outStart: outStart, inStart: inStart,
                                 lengthBeats: lengthBeats, tempoMatch: match)
    }

    /// Índice en `lengths` más cercano al valor pedido.
    static func nearestStep(_ beats: Int) -> Int {
        var best = 0
        for (i, l) in lengths.enumerated() where abs(l - beats) < abs(lengths[best] - beats) {
            best = i
        }
        return best
    }

    /// Ajusta t a la rejilla firstBeat + n * beatLength (sin BPM, lo deja igual).
    static func snap(_ t: TimeInterval, _ track: TrackAnalysis,
                     rounding: FloatingPointRoundingRule) -> TimeInterval {
        let bl = track.beatLength
        guard bl > 0 else { return min(max(t, 0), max(track.duration, 0)) }
        let n = ((t - track.firstBeat) / bl).rounded(rounding)
        var v = track.firstBeat + n * bl
        if v < 0 { v += (-v / bl).rounded(.up) * bl }        // primer beat no negativo
        if v > track.duration && v - bl >= 0 { v -= bl }
        return v
    }
}
