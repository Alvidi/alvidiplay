import Foundation

extension AnalysisDSP {

    struct KeyEstimate: Sendable, Equatable {
        var pitchClass: Int     // 0 = C ... 11 = B (tónica)
        var isMajor: Bool
        var confidence: Double  // 0...1
        var camelot: CamelotKey { AnalysisDSP.camelotKey(pitchClass: pitchClass, isMajor: isMajor) }
    }

    // MARK: Camelot

    /// Número Camelot de cada tónica mayor (índice = clase de altura, 0 = C).
    /// C=8B G=9B D=10B A=11B E=12B B=1B F#=2B Db=3B Ab=4B Eb=5B Bb=6B F=7B
    static let camelotMajor: [Int] = [
        8,  // C
        3,  // C#/Db
        10, // D
        5,  // D#/Eb
        12, // E
        7,  // F
        2,  // F#/Gb
        9,  // G
        4,  // G#/Ab
        11, // A
        6,  // A#/Bb
        1   // B
    ]

    /// Número Camelot de cada tónica menor (comparte número con su relativa mayor, +3 semitonos).
    /// Am=8A Em=9A Bm=10A F#m=11A C#m=12A G#m=1A D#m=2A Bbm=3A Fm=4A Cm=5A Gm=6A Dm=7A
    static let camelotMinor: [Int] = [
        5,  // Cm
        12, // C#m
        7,  // Dm
        2,  // D#m/Ebm
        9,  // Em
        4,  // Fm
        11, // F#m
        6,  // Gm
        1,  // G#m
        8,  // Am
        3,  // A#m/Bbm
        10  // Bm
    ]

    static func camelotKey(pitchClass: Int, isMajor: Bool) -> CamelotKey {
        let pc = ((pitchClass % 12) + 12) % 12
        return CamelotKey(number: isMajor ? camelotMajor[pc] : camelotMinor[pc], isMajor: isMajor)
    }

    // MARK: Cromagrama

    /// Cromagrama medio (12 valores, máx = 1) a partir de magnitudes FFT entre minFreq y maxFreq.
    static func chromagram(_ samples: [Float], sampleRate: Double,
                           frameSize: Int = 8192, hop: Int = 4096,
                           minFreq: Double = 55, maxFreq: Double = 1760) -> [Float] {
        var chroma = [Float](repeating: 0, count: 12)
        guard !samples.isEmpty, sampleRate > 0, hop > 0,
              let fft = SpectrumFFT(size: frameSize) else { return chroma }
        let half = frameSize / 2

        // Mapa bin -> clase de altura
        var bins: [Int] = []
        var classes: [Int] = []
        for k in 1..<half {
            let f = Double(k) * sampleRate / Double(frameSize)
            guard f >= minFreq, f <= maxFreq else { continue }
            let midi = 12 * log2(f / 440) + 69
            let pc = ((Int(midi.rounded()) % 12) + 12) % 12
            bins.append(k)
            classes.append(pc)
        }
        guard !bins.isEmpty else { return chroma }

        let frameCount = (samples.count + hop - 1) / hop
        var mags = [Float](repeating: 0, count: half)
        samples.withUnsafeBufferPointer { sp in
            for f in 0..<frameCount {
                fft.magnitudes(of: sp, start: f * hop, into: &mags)
                for i in 0..<bins.count { chroma[classes[i]] += mags[bins[i]] }
            }
        }
        let peak = chroma.max() ?? 0
        if peak > 0 { chroma = chroma.map { $0 / peak } }
        return chroma
    }

    // MARK: Krumhansl-Schmuckler

    /// Perfiles de Krumhansl-Kessler (índice 0 = tónica).
    static let majorProfile: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let minorProfile: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    /// Correlación de Pearson con los 24 perfiles rotados. nil si el cromagrama es plano o vacío.
    static func estimateKey(chroma: [Float]) -> KeyEstimate? {
        guard chroma.count == 12 else { return nil }
        let x = chroma.map { Double($0) }
        let total = x.reduce(0, +)
        guard total > 1e-9 else { return nil }

        var scores: [(r: Double, pc: Int, major: Bool)] = []
        for tonic in 0..<12 {
            // rotar para que la tónica quede en el índice 0
            let rotated = (0..<12).map { x[($0 + tonic) % 12] }
            scores.append((r: pearson(rotated, majorProfile), pc: tonic, major: true))
            scores.append((r: pearson(rotated, minorProfile), pc: tonic, major: false))
        }
        scores.sort { $0.r > $1.r }
        guard let best = scores.first, best.r.isFinite, best.r > 0.1 else { return nil }
        let second = scores.count > 1 ? scores[1].r : 0
        // Confianza: correlación absoluta y separación frente a la segunda opción
        let gap = min(1, max(0, (best.r - second) / 0.15))
        let confidence = min(1, max(0, best.r)) * (0.5 + 0.5 * gap)
        return KeyEstimate(pitchClass: best.pc, isMajor: best.major, confidence: confidence)
    }

    static func pearson(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let ma = a.reduce(0, +) / Double(a.count)
        let mb = b.reduce(0, +) / Double(b.count)
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<a.count {
            let x = a[i] - ma, y = b[i] - mb
            num += x * y; da += x * x; db += y * y
        }
        let den = (da * db).squareRoot()
        return den > 0 ? num / den : 0
    }
}
