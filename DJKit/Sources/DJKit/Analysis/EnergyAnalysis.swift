import Foundation
import Accelerate

extension AnalysisDSP {

    struct EnergyProfile: Sendable {
        var energy: Double      // 0...1 global
        var curve: [Float]      // 0...1 por ventana de 1 s
    }

    struct MixPoints: Sendable, Equatable {
        var mixIn: Double
        var mixOut: Double
    }

    // Mapeo perceptual fijo (igual para todas las pistas)
    static let silenceDB: Float = -50       // por debajo: silencio
    static let loudnessFloorDB: Float = -40 // -> 0
    static let loudnessCeilDB: Float = -8   // -> 1 (master muy comprimido)
    static let maxOnsetDensity: Float = 8   // onsets/s -> 1
    static let loudnessWeight: Float = 0.7

    /// RMS por ventana (por defecto 1 s). La última ventana parcial se incluye.
    static func windowRMS(_ samples: [Float], sampleRate: Double, window: Double = 1) -> [Float] {
        let size = Int((sampleRate * window).rounded())
        guard size > 0, !samples.isEmpty else { return [] }
        let count = (samples.count + size - 1) / size
        var out = [Float](repeating: 0, count: count)
        samples.withUnsafeBufferPointer { sp in
            guard let base = sp.baseAddress else { return }
            for w in 0..<count {
                let start = w * size
                let n = min(size, samples.count - start)
                var r: Float = 0
                vDSP_rmsqv(base + start, 1, &r, vDSP_Length(n))
                out[w] = r
            }
        }
        return out
    }

    static func decibels(_ rms: Float) -> Float { 20 * log10f(max(rms, 1e-9)) }

    static func loudnessUnit(db: Float) -> Float {
        min(1, max(0, (db - loudnessFloorDB) / (loudnessCeilDB - loudnessFloorDB)))
    }

    static func densityUnit(_ onsetsPerSecond: Float) -> Float {
        min(1, max(0, onsetsPerSecond / maxOnsetDensity))
    }

    /// Energía global y curva por segundo (loudness RMS + densidad de onsets).
    static func energyProfile(rms: [Float], onsetTimes: [Double]) -> EnergyProfile {
        guard !rms.isEmpty else { return EnergyProfile(energy: 0, curve: []) }
        let windows = rms.count

        // Onsets por ventana de 1 s
        var counts = [Float](repeating: 0, count: windows)
        for t in onsetTimes where t >= 0 {
            let w = Int(t)
            if w < windows { counts[w] += 1 }
        }
        // Densidad suavizada (ventana de ~5 s)
        let density = movingAverage(counts, radius: 2)

        var curve = [Float](repeating: 0, count: windows)
        var power = 0.0
        var activeWindows = 0
        var activeOnsets: Float = 0
        for w in 0..<windows {
            let db = decibels(rms[w])
            guard db > silenceDB else { continue }  // silencio -> 0
            let l = loudnessUnit(db: db)
            curve[w] = loudnessWeight * l + (1 - loudnessWeight) * densityUnit(density[w])
            power += Double(rms[w]) * Double(rms[w])
            activeWindows += 1
            activeOnsets += counts[w]
        }
        guard activeWindows > 0 else { return EnergyProfile(energy: 0, curve: curve) }

        // Global: RMS medio de la parte no silenciosa + densidad media
        let globalDB = decibels(Float((power / Double(activeWindows)).squareRoot()))
        let globalDensity = activeOnsets / Float(activeWindows)
        let energy = loudnessWeight * loudnessUnit(db: globalDB)
            + (1 - loudnessWeight) * densityUnit(globalDensity)
        return EnergyProfile(energy: Double(min(1, max(0, energy))), curve: curve)
    }

    // MARK: Puntos de mezcla

    /// mixIn: primer segundo con energía por encima de un umbral bajo, ajustado al beat.
    /// mixOut: inicio del outro (última caída sostenida cerca del final) o duración - 32 beats,
    /// ajustado a compás, nunca antes del 60 % de la pista.
    static func mixPoints(curve: [Float], duration: Double, bpm: Double, firstBeat: Double) -> MixPoints {
        guard duration > 0 else { return MixPoints(mixIn: 0, mixOut: 0) }
        let hasGrid = bpm > 0
        let beat = hasGrid ? 60 / bpm : 0.5   // sin BPM: suponer 120
        let bar = 4 * beat
        let origin = hasGrid ? firstBeat : 0

        // --- Mix in
        var mixIn = 0.0
        if !curve.isEmpty {
            let threshold = max(0.05, 0.5 * median(curve))
            if let w = curve.firstIndex(where: { $0 >= threshold }) {
                mixIn = Double(w)
            }
        }
        if hasGrid {
            mixIn = snap(mixIn, origin: origin, step: beat, mode: .nearest)
            if mixIn < 0 { mixIn += beat }
        }
        mixIn = min(max(0, mixIn), duration * 0.4)

        // --- Mix out
        let fallback32 = duration - 32 * beat
        var candidate = fallback32 >= 0.6 * duration ? fallback32 : duration - 16 * beat
        if curve.count >= 10 {
            let smooth = movingAverage(curve, radius: 2)
            let lo = Int(Double(curve.count) * 0.2)
            let hi = max(lo + 1, Int(Double(curve.count) * 0.8))
            let body = median(Array(curve[lo..<min(hi, curve.count)]))
            if body > 0, let last = smooth.lastIndex(where: { $0 >= 0.7 * body }) {
                let drop = Double(last + 1)
                // Caída real: deja al menos 8 beats de outro y está cerca del final
                if drop <= duration - 8 * beat, drop >= duration - 96 * beat {
                    candidate = drop
                }
            }
        }
        // Dejar sitio para una transición de al menos 16 beats
        candidate = min(candidate, duration - 16 * beat)
        var mixOut = hasGrid ? snap(candidate, origin: origin, step: bar, mode: .floor) : candidate.rounded(.down)

        let minOut = 0.6 * duration
        if mixOut < minOut {
            let up = hasGrid ? snap(minOut, origin: origin, step: bar, mode: .ceil) : minOut.rounded(.up)
            mixOut = up <= duration ? up : minOut
        }
        mixOut = min(max(0, mixOut), duration)
        if mixIn >= mixOut { mixIn = 0 }
        return MixPoints(mixIn: mixIn, mixOut: mixOut)
    }
}
