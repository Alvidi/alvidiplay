import Foundation

// Matemática pura del motor de mezcla (sin AVFoundation, testeable).

/// Parámetros de una transición ya resuelta, en segundos de archivo.
struct TransitionParams: Sendable, Equatable {
    var outStart: TimeInterval      // posición del saliente donde empieza la mezcla
    var outLength: TimeInterval     // duración de la mezcla en segundos de archivo del saliente
    var inStart: TimeInterval       // posición "ancla" del entrante (alineada con outStart)
    var inRate: Double              // rate inicial del entrante (tempo igualado)
    var outRate: Double             // rate del saliente (constante durante la mezcla)
    var bassSwap: Bool
    var swapWidth: Double           // anchura del cambio de graves (fracción de la mezcla)
    var rampStartIn: TimeInterval   // posición del entrante donde empieza la rampa a rate 1
    var rampLength: TimeInterval    // duración de la rampa (segundos de archivo del entrante)
    var phaseLock: Bool             // corregir deriva de fase durante la mezcla
    // Efectos (DJStyle)
    var filterIn = false            // el entrante empieza tapado (paso bajo) y se abre
    var riser = false               // el saliente se afina (paso alto) antes del cambio
    var echo = false                // el saliente se va con eco
    var echoTime: TimeInterval = 0  // tiempo del eco (s)
}

/// Valores de automatización en un instante.
struct AutomationValues: Sendable, Equatable {
    var outGain: Float
    var inGain: Float
    var outLowDB: Float
    var inLowDB: Float
    var inRate: Double
    var mixProgress: Double     // 0...1
    var rampProgress: Double    // 0...1
    var inFilterHz: Float? = nil    // paso bajo del entrante; nil = sin filtro
    var outFilterHz: Float? = nil   // paso alto del saliente; nil = sin filtro
    var outEchoWet: Float = 0       // 0...100
}

enum MixMath {
    static let bassCutDB: Float = -30          // corte de graves del low-shelf
    static let swapBeats: Double = 4           // el cambio de graves dura 1 compás
    static let rampBeats: Double = 16          // vuelta a rate 1 en 4 compases
    static let maxTempoDeviation: Double = 0.12    // máximo estiramiento si el plan pide tempoMatch
    static let fallbackTempoDeviation: Double = 0.08
    static let maxPhaseNudge: Double = 0.015   // corrección de fase máx. (±1.5 %)
    static let phaseGain: Double = 1.0         // 10 ms de error -> 1 % de rate
    static let phaseDeadband: Double = 0.002
    static let phaseMaxError: Double = 0.25    // errores mayores no se persiguen

    static func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }

    // MARK: Efectos

    /// Paso bajo del entrante: tapado al empezar (350 Hz) y abierto del todo al 70 % de la mezcla.
    static func filterInHz(_ progress: Double) -> Float? {
        let end = 0.85
        guard progress < end else { return nil }
        let x = clamp01(progress / end)
        return Float(250 * pow(18_000 / 250, x * x * x))   // se abre despacio y luego deprisa
    }

    /// Paso alto del saliente: sube de 20 Hz a 1200 Hz hasta el 70 % de la mezcla y se queda.
    static func riserHz(_ progress: Double) -> Float {
        let x = clamp01(progress / 0.7)
        return Float(20 * pow(1_200 / 20, x))
    }

    /// Cuánto eco lleva el saliente: empieza al 25 % de la mezcla y está a tope (60 %) al 60 %.
    static func echoWet(_ progress: Double) -> Float {
        Float(60 * smoothstep((progress - 0.25) / 0.35))
    }

    /// Hasta dónde suena de verdad una canción: el último segundo con energía de más de la mitad
    /// de la habitual. Lo que viene después es silencio o el desvanecido del final.
    static func audibleEnd(_ t: TrackAnalysis) -> TimeInterval? {
        let c = t.energyCurve
        guard c.count >= 10 else { return nil }
        let median = c.sorted()[c.count / 2]
        let threshold = max(0.15, 0.5 * median)
        guard let last = c.lastIndex(where: { $0 >= threshold }) else { return nil }
        return min(t.duration, Double(last + 1))
    }

    /// Volumen de la que sale con «eco al salir»: entera hasta el 45 %, y fuera del todo al 85 %.
    static func echoOutGain(_ progress: Double) -> Double {
        cos(smoothstep((progress - 0.45) / 0.4) * .pi / 2)
    }

    /// Eco a tres corcheas (un beat y medio de corchea: el «dotted eighth» de los DJ), o 0,3 s sin BPM.
    static func echoTime(bpm: Double) -> TimeInterval {
        bpm > 0 ? min(1.5, 0.75 * 60 / bpm) : 0.3
    }

    /// ¿Merece un corte al ritmo en vez de una mezcla? Canciones rápidas y con fuerza.
    static func wantsCut(_ a: TrackAnalysis, _ b: TrackAnalysis) -> Bool {
        a.bpm >= 110 && b.bpm >= 110 && a.energy >= 0.5 && b.energy >= 0.5
    }

    /// Dónde entrar «en lo fuerte»: el primer subidón claro de energía, cuadrado al compás.
    /// nil si la canción no tiene uno claro (o es corta).
    static func dropPoint(_ t: TrackAnalysis) -> TimeInterval? {
        let c = t.energyCurve
        guard t.beatLength > 0, c.count >= 40 else { return nil }
        let from = max(Int(t.mixInPoint) + 8, 16), to = min(c.count, Int(t.duration) - 45)
        guard from < to else { return nil }
        for i in from..<to {
            let before = c[(i - 4)..<i].reduce(0, +) / 4
            if c[i] >= 0.75, c[i] - before >= 0.15 {
                let bar = 4 * t.beatLength
                let n = ((Double(i) - t.firstBeat) / bar).rounded(.down)
                return max(0, t.firstBeat + n * bar)
            }
        }
        return nil
    }

    /// Crossfade de potencia constante: out² + in² = 1.
    static func equalPower(_ progress: Double) -> (out: Double, in: Double) {
        let p = clamp01(progress)
        return (cos(p * .pi / 2), sin(p * .pi / 2))
    }

    static func smoothstep(_ x: Double) -> Double {
        let t = clamp01(x)
        return t * t * (3 - 2 * t)
    }

    static func beatsToSeconds(_ beats: Double, bpm: Double) -> TimeInterval {
        bpm > 0 ? beats * 60 / bpm : 0
    }

    static func secondsToBeats(_ seconds: TimeInterval, bpm: Double) -> Double {
        seconds * bpm / 60
    }

    /// Rate que lleva `sourceBPM` a `targetBPM`, plegando medio/doble tempo (lo más cercano a 1).
    static func foldedRate(targetBPM: Double, sourceBPM: Double) -> Double? {
        guard targetBPM > 0, sourceBPM > 0 else { return nil }
        let raw = targetBPM / sourceBPM
        let candidates = [raw, raw * 2, raw / 2]
        return candidates.min { abs(log($0)) < abs(log($1)) }
    }

    /// Rate del entrante para igualar el tempo efectivo del saliente, o nil si se estira demasiado.
    static func tempoMatchRate(outBPM: Double, outRate: Double, inBPM: Double,
                               maxDeviation: Double) -> Double? {
        guard let r = foldedRate(targetBPM: outBPM * outRate, sourceBPM: inBPM) else { return nil }
        return abs(r - 1) <= maxDeviation ? r : nil
    }

    /// Primer beat de la rejilla en o después de `t`.
    static func nextBeat(after t: TimeInterval, firstBeat: TimeInterval,
                         beatLength: TimeInterval) -> TimeInterval {
        guard beatLength > 0 else { return t }
        let n = ((t - firstBeat) / beatLength).rounded(.up)
        return firstBeat + max(0, n) * beatLength
    }

    /// Segundos reales hasta que el saliente llegue a `target` (a `rate`).
    static func wallSeconds(from position: TimeInterval, to target: TimeInterval,
                            rate: Double) -> TimeInterval {
        (target - position) / max(rate, 0.01)
    }

    /// Si vamos tarde, arrancamos el entrante más adentro para mantener la alineación.
    static func lateStart(wall: TimeInterval, minLead: TimeInterval, inStart: TimeInterval,
                          inRate: Double) -> (wall: TimeInterval, inStart: TimeInterval) {
        guard wall < minLead else { return (wall, inStart) }
        return (minLead, inStart + (minLead - wall) * inRate)
    }

    /// Cantidad de cambio de graves (0 = graves del saliente, 1 = del entrante).
    static func bassSwapAmount(progress: Double, width: Double) -> Double {
        let w = min(max(width, 0), 1)
        guard w > 0 else { return progress >= 0.5 ? 1 : 0 }
        return clamp01((progress - (0.5 - w / 2)) / w)
    }

    /// Resuelve una transición planificada a parámetros concretos.
    static func makeParams(transition t: PlannedTransition, outTrack: TrackAnalysis,
                           inTrack: TrackAnalysis, outRate rawOutRate: Double,
                           crossfadeSeconds: TimeInterval) -> TransitionParams {
        let outRate = rawOutRate > 0 ? rawOutRate : 1
        var rate: Double?
        if t.tempoMatch, outTrack.beatLength > 0, inTrack.beatLength > 0 {
            rate = tempoMatchRate(outBPM: outTrack.bpm, outRate: outRate, inBPM: inTrack.bpm,
                                  maxDeviation: maxTempoDeviation)
        }
        if let r = rate {
            let beats = Double(t.lengthBeats > 0 ? t.lengthBeats : 16)
            let outLength = beats * outTrack.beatLength
            let wall = outLength / outRate
            return TransitionParams(outStart: t.outStart, outLength: outLength, inStart: t.inStart,
                                    inRate: r, outRate: outRate, bassSwap: true,
                                    swapWidth: min(1, swapBeats / beats),
                                    rampStartIn: t.inStart + wall * r,
                                    rampLength: rampBeats * inTrack.beatLength, phaseLock: true)
        }
        // Crossfade simple: sin cambio de rate ni de graves.
        let outLength = max(0.5, crossfadeSeconds) * outRate
        return TransitionParams(outStart: t.outStart, outLength: outLength, inStart: t.inStart,
                                inRate: 1, outRate: outRate, bassSwap: false, swapWidth: 0,
                                rampStartIn: t.inStart, rampLength: 0, phaseLock: false)
    }

    /// Automatización en función de las posiciones de ambos platos.
    static func automation(_ p: TransitionParams, outPos: TimeInterval?, inPos: TimeInterval?,
                           mixDone: Bool) -> AutomationValues {
        let mix: Double
        if mixDone {
            mix = 1
        } else if let o = outPos, p.outLength > 0 {
            mix = clamp01((o - p.outStart) / p.outLength)
        } else {
            mix = 0
        }
        var g = equalPower(mix)
        // Con «tapada al entrar», la que entra se oye antes (filtrada) para que el efecto se note.
        if p.filterIn { g.in = equalPower(min(1, mix * 1.6)).in }
        // Con «eco al salir», la que sale sigue fuerte mientras el eco crece y se corta de golpe al final:
        // lo que queda sonando es la cola del eco, como hace un DJ.
        if p.echo { g.out = echoOutGain(mix) }
        var outLow: Float = 0
        var inLow: Float = 0
        if p.bassSwap {
            let s = bassSwapAmount(progress: mix, width: p.swapWidth)
            inLow = bassCutDB * Float(1 - s)
            outLow = bassCutDB * Float(s)
        }
        var ramp: Double = 0
        if mixDone {
            if p.rampLength <= 0 {
                ramp = 1
            } else if let i = inPos {
                ramp = clamp01((i - p.rampStartIn) / p.rampLength)
            }
        }
        let rate = p.inRate + (1 - p.inRate) * smoothstep(ramp)
        return AutomationValues(outGain: Float(g.out), inGain: Float(g.in), outLowDB: outLow,
                                inLowDB: inLow, inRate: rate, mixProgress: mix, rampProgress: ramp,
                                inFilterHz: p.filterIn && !mixDone ? filterInHz(mix) : nil,
                                outFilterHz: p.riser && !mixDone ? riserHz(mix) : nil,
                                outEchoWet: p.echo && !mixDone ? echoWet(mix) : 0)
    }

    /// Error de fase del entrante (s de archivo; > 0 = va adelantado).
    static func phaseError(_ p: TransitionParams, outPos: TimeInterval, inPos: TimeInterval) -> Double {
        let expected = p.inStart + (outPos - p.outStart) * (p.inRate / max(p.outRate, 0.01))
        return inPos - expected
    }

    /// Rate corregido para recuperar la fase (como empujar el plato).
    static func phaseCorrectedRate(base: Double, error: Double) -> Double {
        guard abs(error) > phaseDeadband, abs(error) < phaseMaxError else { return base }
        let nudge = min(max(error * phaseGain, -maxPhaseNudge), maxPhaseNudge)
        return base * (1 - nudge)
    }

    /// Transición de emergencia cuando no hay plan para el par (p. ej. se saltó un archivo roto).
    static func fallbackTransition(from a: TrackAnalysis, to b: TrackAnalysis) -> PlannedTransition {
        let beats = 16
        let length = a.beatLength > 0 ? Double(beats) * a.beatLength : 8
        var outStart = a.mixOutPoint
        if outStart <= 0 || outStart + length > a.duration {
            outStart = max(0, a.duration - length - 1)
        }
        let tm = tempoMatchRate(outBPM: a.bpm, outRate: 1, inBPM: b.bpm,
                                maxDeviation: fallbackTempoDeviation) != nil
        return PlannedTransition(outStart: outStart, inStart: max(0, b.mixInPoint),
                                 lengthBeats: beats, tempoMatch: tm)
    }

    /// Dónde arrancar una canción cuando se empieza "en frío" (sin mezcla).
    static func startPosition(index: Int, in set: DJSet) -> TimeInterval {
        guard index > 0, set.tracks.indices.contains(index) else { return 0 }
        if index - 1 < set.transitions.count { return max(0, set.transitions[index - 1].inStart) }
        return max(0, set.tracks[index].mixInPoint)
    }
}
