import Foundation
import Accelerate

extension AnalysisDSP {

    /// Envolvente de onsets (flujo espectral) y su base temporal.
    struct Onsets: Sendable {
        var envelope: [Float]   // flujo rectificado tras restar media local, normalizado 0...1
        var raw: [Float]        // flujo espectral sin normalizar
        var frameRate: Double   // tramas por segundo
        var timeOffset: Double  // segundos a sumar al inicio de trama para obtener el tiempo del onset

        /// Tiempo (s) de una posición de trama fraccionaria.
        func time(ofFrame f: Double) -> Double { f / frameRate + timeOffset }
    }

    struct TempoEstimate: Sendable, Equatable {
        var bpm: Double         // 0 si no se detecta
        var confidence: Double  // 0...1
    }

    // MARK: Onsets

    /// Flujo espectral sobre magnitudes con compresión log.
    static func onsetEnvelope(_ samples: [Float], sampleRate: Double,
                              frameSize: Int = 1024, hop: Int = 256) -> Onsets {
        let frameRate = sampleRate > 0 ? sampleRate / Double(hop) : 0
        // Desfase empírico: el pico de flujo (ventana Hann) llega ~0.62 tramas antes del golpe
        let offset = sampleRate > 0 ? 0.62 * Double(frameSize) / sampleRate : 0
        let empty = Onsets(envelope: [], raw: [], frameRate: frameRate, timeOffset: offset)
        guard !samples.isEmpty, sampleRate > 0, hop > 0,
              let fft = SpectrumFFT(size: frameSize) else { return empty }

        let half = frameSize / 2
        let frameCount = (samples.count + hop - 1) / hop
        var mags = [Float](repeating: 0, count: half)
        var prev = [Float](repeating: 0, count: half)
        var flux = [Float](repeating: 0, count: frameCount)

        samples.withUnsafeBufferPointer { sp in
            for f in 0..<frameCount {
                fft.magnitudes(of: sp, start: f * hop, into: &mags)
                var s: Float = 0
                for k in 0..<half {
                    let v = log1pf(1000 * mags[k])
                    if f > 0 {
                        let d = v - prev[k]
                        if d > 0 { s += d }
                    }
                    prev[k] = v
                }
                flux[f] = s
            }
        }

        // Restar media local (~±0.2 s) y rectificar
        let local = movingAverage(flux, radius: max(1, Int((0.19 * frameRate).rounded())))
        var env = [Float](repeating: 0, count: frameCount)
        var peak: Float = 0
        for i in 0..<frameCount {
            let v = max(0, flux[i] - local[i])
            env[i] = v
            if v > peak { peak = v }
        }
        if peak > 0 {
            let inv = 1 / peak
            for i in 0..<frameCount { env[i] *= inv }
        }
        return Onsets(envelope: env, raw: flux, frameRate: frameRate, timeOffset: offset)
    }

    /// Picos de onset (índices de trama): máximo local ±~70 ms y por encima de umbrales.
    static func onsetPeaks(_ onsets: Onsets) -> [Int] {
        let env = onsets.envelope
        guard env.count > 2 else { return [] }
        let rawGate = 0.1 * percentile(onsets.raw, 0.95)
        let envGate = max(0.02, 0.1 * percentile(env, 0.99))
        guard rawGate > 0 else { return [] }
        let r = max(1, Int((0.07 * onsets.frameRate).rounded()))
        var peaks: [Int] = []
        var i = 0
        while i < env.count {
            let v = env[i]
            if v >= envGate, onsets.raw[i] >= rawGate {
                let lo = max(0, i - r), hi = min(env.count - 1, i + r)
                var isMax = true
                for j in lo...hi where env[j] > v { isMax = false; break }
                if isMax {
                    peaks.append(i)
                    i += r  // evita dobles detecciones
                }
            }
            i += 1
        }
        return peaks
    }

    // MARK: Tempo

    /// Autocorrelación + peine armónico entre minBPM y maxBPM, con prior log-gaussiano suave
    /// centrado en 120. Resultado plegado a 85...175 cuando es posible.
    static func estimateTempo(envelope: [Float], frameRate: Double,
                              minBPM: Double = 70, maxBPM: Double = 180) -> TempoEstimate {
        let none = TempoEstimate(bpm: 0, confidence: 0)
        let n = envelope.count
        guard frameRate > 0, minBPM > 0, maxBPM > minBPM,
              Double(n) / frameRate >= 4 else { return none }

        // Autocorrelación hasta 8 periodos del tempo más lento
        let maxLag = min(n - 1, Int((frameRate * 60 / minBPM * 8).rounded(.up)) + 2)
        guard maxLag > Int(frameRate * 60 / maxBPM) + 2 else { return none }
        let mean = envelope.reduce(0, +) / Float(n)
        let e = envelope.map { $0 - mean }
        var ac = [Float](repeating: 0, count: maxLag + 1)
        e.withUnsafeBufferPointer { ep in
            guard let b = ep.baseAddress else { return }
            for lag in 0...maxLag {
                var r: Float = 0
                vDSP_dotpr(b, 1, b + lag, 1, &r, vDSP_Length(n - lag))
                ac[lag] = r
            }
        }
        guard ac[0] > 0 else { return none }
        let norm = 1 / ac[0]
        for i in 0...maxLag { ac[i] *= norm }

        // Peine armónico (k = 1...4) en rejilla de 0.05 BPM
        let harmonics = 4
        let priorSigma = 1.4  // octavas
        var bestScore = -Double.infinity
        var bestBPM = 0.0
        var sum = 0.0
        var count = 0
        var bpm = minBPM
        while bpm <= maxBPM + 1e-9 {
            let lag = frameRate * 60 / bpm
            var s = 0.0
            var c = 0
            for k in 1...harmonics {
                let pos = Double(k) * lag
                if pos < Double(maxLag) {
                    s += Double(interpolate(ac, at: pos))
                    c += 1
                }
            }
            let oct = log2(bpm / 120) / priorSigma
            let score = (c > 0 ? s / Double(c) : 0) * exp(-0.5 * oct * oct)
            if score > bestScore { bestScore = score; bestBPM = bpm }
            sum += score
            count += 1
            bpm += 0.05
        }
        guard bestScore > 0, count > 0 else { return none }
        let meanScore = sum / Double(count)
        let confidence = min(1, max(0, (bestScore - meanScore) / bestScore))

        // Refinar el periodo con el pico de la autocorrelación en 2, 4 y 8 periodos
        var lag = frameRate * 60 / bestBPM
        for k in [2, 4, 8] {
            let center = Double(k) * lag
            guard center + 2 < Double(maxLag) else { break }
            let lo = max(1, Int((center - 1.5).rounded(.down)))
            let hi = min(maxLag - 1, Int((center + 1.5).rounded(.up)))
            guard lo <= hi else { break }
            var j = lo
            for t in lo...hi where ac[t] > ac[j] { j = t }
            let a = ac[j - 1], b = ac[j], c = ac[j + 1]
            let den = a - 2 * b + c
            let p: Float = den != 0 ? 0.5 * (a - c) / den : 0
            lag = (Double(j) + Double(min(0.5, max(-0.5, p)))) / Double(k)
        }
        guard lag > 0 else { return none }

        var result = frameRate * 60 / lag
        // Plegar a rango DJ
        while result < 85, result * 2 <= maxBPM { result *= 2 }
        while result > 175 { result /= 2 }
        return TempoEstimate(bpm: result, confidence: confidence)
    }

    // MARK: Primer beat

    /// Fase de la rejilla que mejor coincide con la envolvente (en los primeros ~60 s de música),
    /// devuelta como el primer beat de la rejilla a partir del inicio de la música.
    static func estimateFirstBeat(_ onsets: Onsets, bpm: Double) -> Double {
        let env = onsets.envelope
        let fr = onsets.frameRate
        guard bpm > 0, fr > 0, !env.isEmpty else { return 0 }
        let period = fr * 60 / bpm
        guard period > 1 else { return 0 }

        // Inicio de la música: primera trama con onset claro
        let startFrame = env.firstIndex(where: { $0 >= 0.2 }) ?? 0
        let endFrame = min(env.count - 1, startFrame + Int(60 * fr))
        guard endFrame > startFrame else { return max(0, onsets.time(ofFrame: Double(startFrame))) }

        var bestPhase = 0.0
        var bestScore = -1.0
        var phase = 0.0
        while phase < period {
            // primer k con phase + k*period >= startFrame
            var t = phase + (Double(startFrame) - phase > 0
                             ? ((Double(startFrame) - phase) / period).rounded(.up) * period : 0)
            var s = 0.0
            var c = 0
            while t <= Double(endFrame) {
                s += Double(interpolate(env, at: t))
                c += 1
                t += period
            }
            let score = c > 0 ? s / Double(c) : 0
            if score > bestScore { bestScore = score; bestPhase = phase }
            phase += 0.25
        }

        let beat = 60 / bpm
        let gridOrigin = onsets.time(ofFrame: bestPhase)
        let musicStart = onsets.time(ofFrame: Double(startFrame))
        var first = snap(musicStart - beat / 2, origin: gridOrigin, step: beat, mode: .ceil)
        while first < 0 { first += beat }
        return first
    }
}
