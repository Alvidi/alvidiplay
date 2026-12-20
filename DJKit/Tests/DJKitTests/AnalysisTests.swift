import XCTest
import AVFoundation
@testable import DJKit

final class AnalysisTests: XCTestCase {

    private let sr = 11025.0

    // MARK: - Señales sintéticas

    /// Clics (ráfagas de seno amortiguadas de 10 ms) a un BPM dado.
    private func clickTrack(bpm: Double, seconds: Double, start: Double = 0.3,
                            freq: Double = 1000, amplitude: Float = 0.8, sampleRate: Double? = nil) -> [Float] {
        let rate = sampleRate ?? sr
        var x = [Float](repeating: 0, count: Int(seconds * rate))
        let len = Int(0.01 * rate)
        var t = start
        while t < seconds {
            let i0 = Int(t * rate)
            for j in 0..<len where i0 + j < x.count {
                let tt = Double(j) / rate
                x[i0 + j] += amplitude * Float(sin(2 * .pi * freq * tt) * exp(-tt / 0.002))
            }
            t += 60 / bpm
        }
        return x
    }

    private func midiFreq(_ m: Int) -> Double { 440 * pow(2, Double(m - 69) / 12) }

    /// Secuencia de acordes de senos puros (2 s por acorde).
    private func chords(_ progression: [[Int]], secondsEach: Double = 2,
                        amplitude: Float = 0.5, sampleRate: Double? = nil) -> [Float] {
        let rate = sampleRate ?? sr
        var out: [Float] = []
        let n = Int(secondsEach * rate)
        for chord in progression {
            let freqs = chord.map { self.midiFreq($0) }
            for i in 0..<n {
                let t = Double(i) / rate
                var s = 0.0
                for f in freqs { s += sin(2 * .pi * f * t) }
                out.append(amplitude * Float(s / Double(freqs.count)))
            }
        }
        return out
    }

    // MARK: - Camelot

    func testCamelotReferenceKeys() {
        func k(_ pc: Int, _ major: Bool) -> String { AnalysisDSP.camelotKey(pitchClass: pc, isMajor: major).description }
        XCTAssertEqual(k(0, true), "8B")    // C
        XCTAssertEqual(k(9, false), "8A")   // Am
        XCTAssertEqual(k(7, true), "9B")    // G
        XCTAssertEqual(k(4, false), "9A")   // Em
        XCTAssertEqual(k(5, true), "7B")    // F
        XCTAssertEqual(k(2, false), "7A")   // Dm
        XCTAssertEqual(k(11, true), "1B")   // B
        XCTAssertEqual(k(8, false), "1A")   // G#m
        XCTAssertEqual(k(6, true), "2B")    // F#
        XCTAssertEqual(k(3, false), "2A")   // Ebm
        XCTAssertEqual(k(1, true), "3B")    // Db
        XCTAssertEqual(k(10, false), "3A")  // Bbm
        XCTAssertEqual(k(8, true), "4B")    // Ab
        XCTAssertEqual(k(5, false), "4A")   // Fm
        XCTAssertEqual(k(3, true), "5B")    // Eb
        XCTAssertEqual(k(0, false), "5A")   // Cm
        XCTAssertEqual(k(10, true), "6B")   // Bb
        XCTAssertEqual(k(7, false), "6A")   // Gm
        XCTAssertEqual(k(2, true), "10B")   // D
        XCTAssertEqual(k(11, false), "10A") // Bm
        XCTAssertEqual(k(9, true), "11B")   // A
        XCTAssertEqual(k(6, false), "11A")  // F#m
        XCTAssertEqual(k(4, true), "12B")   // E
        XCTAssertEqual(k(1, false), "12A")  // C#m
    }

    func testCamelotStructure() {
        var seen = Set<String>()
        for pc in 0..<12 {
            let major = AnalysisDSP.camelotKey(pitchClass: pc, isMajor: true)
            let minor = AnalysisDSP.camelotKey(pitchClass: pc, isMajor: false)
            seen.insert(major.description); seen.insert(minor.description)
            // Relativa menor (9 semitonos arriba) comparte número
            XCTAssertEqual(AnalysisDSP.camelotKey(pitchClass: pc + 9, isMajor: false).number, major.number)
            // Quinta arriba = +1 en la rueda
            let fifth = AnalysisDSP.camelotKey(pitchClass: pc + 7, isMajor: true)
            XCTAssertEqual(fifth.number, major.number % 12 + 1)
            XCTAssertTrue((1...12).contains(major.number))
            XCTAssertTrue((1...12).contains(minor.number))
        }
        XCTAssertEqual(seen.count, 24)
    }

    // MARK: - Tempo

    func testClickTrack120BPM() {
        let x = clickTrack(bpm: 120, seconds: 30)
        let onsets = AnalysisDSP.onsetEnvelope(x, sampleRate: sr)
        let tempo = AnalysisDSP.estimateTempo(envelope: onsets.envelope, frameRate: onsets.frameRate)
        XCTAssertEqual(tempo.bpm, 120, accuracy: 1.0)
        XCTAssertGreaterThan(tempo.confidence, 0.5)

        let first = AnalysisDSP.estimateFirstBeat(onsets, bpm: tempo.bpm)
        XCTAssertEqual(first, 0.3, accuracy: 0.05)
    }

    func testOtherTempos() {
        for bpm in [93.0, 128.0, 140.0] {
            let x = clickTrack(bpm: bpm, seconds: 30)
            let onsets = AnalysisDSP.onsetEnvelope(x, sampleRate: sr)
            let tempo = AnalysisDSP.estimateTempo(envelope: onsets.envelope, frameRate: onsets.frameRate)
            XCTAssertEqual(tempo.bpm, bpm, accuracy: 1.0, "bpm \(bpm)")
        }
    }

    func testSilenceHasNoTempo() {
        let x = [Float](repeating: 0, count: Int(10 * sr))
        let onsets = AnalysisDSP.onsetEnvelope(x, sampleRate: sr)
        let tempo = AnalysisDSP.estimateTempo(envelope: onsets.envelope, frameRate: onsets.frameRate)
        XCTAssertEqual(tempo.bpm, 0)
        XCTAssertEqual(tempo.confidence, 0)
    }

    func testTooShortHasNoTempo() {
        let tempo = AnalysisDSP.estimateTempo(envelope: [1, 0, 0, 1], frameRate: 43)
        XCTAssertEqual(tempo.bpm, 0)
    }

    // MARK: - Tonalidad

    func testKeyCMajor() {
        // C - F - G - C
        let x = chords([[60, 64, 67], [65, 69, 72], [67, 71, 74], [60, 64, 67]])
        let chroma = AnalysisDSP.chromagram(x, sampleRate: sr)
        let key = AnalysisDSP.estimateKey(chroma: chroma)
        XCTAssertEqual(key?.pitchClass, 0)
        XCTAssertEqual(key?.isMajor, true)
        XCTAssertEqual(key?.camelot.description, "8B")
        XCTAssertGreaterThan(key?.confidence ?? 0, 0.5)
    }

    func testKeyAMinor() {
        // Am - Dm - E - Am (con bajo)
        let x = chords([[45, 57, 60, 64], [50, 62, 65, 69], [52, 64, 68, 71], [45, 57, 60, 64]])
        let chroma = AnalysisDSP.chromagram(x, sampleRate: sr)
        let key = AnalysisDSP.estimateKey(chroma: chroma)
        XCTAssertEqual(key?.camelot.description, "8A")
    }

    func testKeyDMajor() {
        // D - G - A - D
        let x = chords([[62, 66, 69], [67, 71, 74], [69, 73, 76], [62, 66, 69]])
        let key = AnalysisDSP.estimateKey(chroma: AnalysisDSP.chromagram(x, sampleRate: sr))
        XCTAssertEqual(key?.camelot.description, "10B")
    }

    func testSilenceHasNoKey() {
        let x = [Float](repeating: 0, count: Int(5 * sr))
        XCTAssertNil(AnalysisDSP.estimateKey(chroma: AnalysisDSP.chromagram(x, sampleRate: sr)))
        XCTAssertNil(AnalysisDSP.estimateKey(chroma: [Float](repeating: 1, count: 12)))
    }

    // MARK: - Energía

    func testEnergyFixedMapping() {
        let loud = chords([[60, 64, 67]], secondsEach: 5, amplitude: 0.9)
        let quiet = chords([[60, 64, 67]], secondsEach: 5, amplitude: 0.02)
        let silent = [Float](repeating: 0, count: Int(5 * sr))

        let eLoud = AnalysisDSP.energyProfile(rms: AnalysisDSP.windowRMS(loud, sampleRate: sr), onsetTimes: [])
        let eQuiet = AnalysisDSP.energyProfile(rms: AnalysisDSP.windowRMS(quiet, sampleRate: sr), onsetTimes: [])
        let eSilent = AnalysisDSP.energyProfile(rms: AnalysisDSP.windowRMS(silent, sampleRate: sr), onsetTimes: [])

        XCTAssertGreaterThan(eLoud.energy, eQuiet.energy)
        XCTAssertEqual(eSilent.energy, 0)
        XCTAssertEqual(eLoud.curve.count, 5)
        for v in eLoud.curve + eQuiet.curve { XCTAssertTrue((0...1).contains(v)) }

        // Más onsets => más energía con el mismo volumen
        let busy = AnalysisDSP.energyProfile(rms: AnalysisDSP.windowRMS(loud, sampleRate: sr),
                                             onsetTimes: stride(from: 0.0, to: 5.0, by: 0.25).map { $0 })
        XCTAssertGreaterThan(busy.energy, eLoud.energy)
    }

    // MARK: - Puntos de mezcla

    func testMixPointsWithOutro() {
        // 10 s de intro silenciosa, cuerpo hasta 200 s, outro suave hasta 240 s
        var curve = [Float](repeating: 0.8, count: 240)
        for i in 0..<10 { curve[i] = 0.02 }
        for i in 200..<240 { curve[i] = 0.2 }
        let mix = AnalysisDSP.mixPoints(curve: curve, duration: 240, bpm: 120, firstBeat: 0)
        XCTAssertEqual(mix.mixIn, 10, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(mix.mixOut, 196)
        XCTAssertLessThanOrEqual(mix.mixOut, 200)
        // Alineado a compás (2 s a 120 BPM)
        XCTAssertEqual(mix.mixOut.truncatingRemainder(dividingBy: 2), 0, accuracy: 1e-6)
    }

    func testMixOutFallbackAndMinimum() {
        let flat = [Float](repeating: 0.8, count: 240)
        let mix = AnalysisDSP.mixPoints(curve: flat, duration: 240, bpm: 120, firstBeat: 0)
        XCTAssertEqual(mix.mixIn, 0, accuracy: 0.01)
        XCTAssertEqual(mix.mixOut, 224, accuracy: 0.01)   // 240 - 32 beats

        // Caída muy temprana: nunca antes del 60 %
        var early = [Float](repeating: 0.1, count: 100)
        for i in 0..<30 { early[i] = 0.9 }
        let mix2 = AnalysisDSP.mixPoints(curve: early, duration: 100, bpm: 120, firstBeat: 0.25)
        XCTAssertGreaterThanOrEqual(mix2.mixOut, 60)
        XCTAssertLessThanOrEqual(mix2.mixOut, 100)

        // Pista corta: el fallback cae antes del 60 % y se sube al compás siguiente
        let short = [Float](repeating: 0.8, count: 20)
        let mix4 = AnalysisDSP.mixPoints(curve: short, duration: 20, bpm: 120, firstBeat: 0.25)
        XCTAssertEqual(mix4.mixOut, 12.25, accuracy: 1e-6)

        // Sin BPM
        let mix3 = AnalysisDSP.mixPoints(curve: flat, duration: 240, bpm: 0, firstBeat: 0)
        XCTAssertGreaterThanOrEqual(mix3.mixOut, 144)
    }

    // MARK: - Pipeline completo

    func testPipelineEndToEnd() {
        let seconds = 40.0
        let clicks = clickTrack(bpm: 124, seconds: seconds, start: 0.5, freq: 3000)
        let pad = chords([[60, 64, 67], [65, 69, 72], [67, 71, 74], [60, 64, 67]],
                         secondsEach: seconds / 4, amplitude: 0.2)
        let n = min(clicks.count, pad.count)
        let x = (0..<n).map { clicks[$0] + pad[$0] }

        let f = AnalysisPipeline.analyze(samples: x, sampleRate: sr)
        XCTAssertEqual(f.bpm, 124, accuracy: 1.5)
        XCTAssertEqual(f.key?.description, "8B")
        XCTAssertEqual(f.energyCurve.count, Int(seconds))
        XCTAssertTrue((0...1).contains(f.energy))
        XCTAssertGreaterThanOrEqual(f.mixOut, 0.6 * f.duration)
        XCTAssertLessThan(f.mixIn, f.mixOut)
    }

    // MARK: - Analizador con archivo y caché

    private func writeWAV(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData else {
            throw TrackAnalysisError.unsupportedFormat(url)
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for i in 0..<samples.count { channel[0][i] = samples[i] }
        try file.write(from: buffer)
        // el archivo se cierra al salir de ámbito
    }

    func testAnalyzerFileAndCache() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DJKitAnalysisTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let rate = 44100.0
        let audioURL = dir.appendingPathComponent("clicks.wav")
        try writeWAV(clickTrack(bpm: 120, seconds: 20, start: 0.3, sampleRate: rate),
                     sampleRate: rate, to: audioURL)

        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        let analyzer = TrackAnalyzer(cacheDirectory: cacheDir)
        let first = try await analyzer.analyze(audioURL)
        XCTAssertEqual(first.bpm, 120, accuracy: 1.5)
        XCTAssertEqual(first.duration, 20, accuracy: 0.05)

        let cacheFiles = try FileManager.default.contentsOfDirectory(atPath: cacheDir.path)
        XCTAssertEqual(cacheFiles.filter { $0.hasSuffix(".json") }.count, 1)

        // Un analizador nuevo lee la caché de disco
        let analyzer2 = TrackAnalyzer(cacheDirectory: cacheDir)
        let second = try await analyzer2.analyze(audioURL)
        XCTAssertEqual(first, second)

        // analyzeAll omite archivos que fallan y conserva el orden
        let missing = dir.appendingPathComponent("missing.mp3")
        let counter = ProgressCounter()
        let all = await analyzer2.analyzeAll([missing, audioURL]) { done, total in
            counter.record(done, total)
        }
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.fileURL, audioURL)
        XCTAssertEqual(counter.last?.0, 2)
        XCTAssertEqual(counter.last?.1, 2)
    }

    func testCacheKeyIsStable() {
        let url = URL(fileURLWithPath: "/tmp/música/track 1.mp3")
        XCTAssertEqual(TrackAnalyzer.cacheKey(for: url), TrackAnalyzer.cacheKey(for: url))
        XCTAssertNotEqual(TrackAnalyzer.cacheKey(for: url),
                          TrackAnalyzer.cacheKey(for: URL(fileURLWithPath: "/tmp/música/track 2.mp3")))
    }
}

/// Contador de progreso thread-safe para el test.
private final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _last: (Int, Int)?
    func record(_ done: Int, _ total: Int) { lock.lock(); _last = (done, total); lock.unlock() }
    var last: (Int, Int)? { lock.lock(); defer { lock.unlock() }; return _last }
}
