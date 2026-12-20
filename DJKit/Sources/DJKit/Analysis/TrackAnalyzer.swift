import Foundation

/// Analizador de pistas: BPM, primer beat, tonalidad (Camelot), energía y puntos de mezcla.
/// Guarda los resultados en una caché JSON por archivo (ruta + fecha de modificación).
public actor TrackAnalyzer {

    /// Sube la versión si cambia el algoritmo: invalida las cachés antiguas.
    static let cacheVersion = 1

    private let cacheDirectory: URL
    private var memoryCache: [String: TrackAnalysis] = [:]

    public init(cacheDirectory: URL) {
        self.cacheDirectory = cacheDirectory
    }

    /// Analiza un archivo (o devuelve la caché si sigue siendo válida).
    public func analyze(_ url: URL) async throws -> TrackAnalysis {
        let modified = try Self.modificationDate(of: url)
        let key = Self.cacheKey(for: url)
        if let cached = cachedAnalysis(key: key, url: url, modified: modified) {
            return cached
        }
        // El cálculo pesado corre fuera del actor (función estática no aislada)
        let result = try await Self.computeAnalysis(url: url, modified: modified)
        store(result, key: key)
        return result
    }

    /// Analiza varios archivos en paralelo (concurrencia limitada). Omite los que fallan.
    /// Devuelve los resultados en el mismo orden que `urls`.
    public func analyzeAll(_ urls: [URL],
                           progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [TrackAnalysis] {
        let total = urls.count
        guard total > 0 else { return [] }
        let limit = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 1))
        var results = [TrackAnalysis?](repeating: nil, count: total)
        var done = 0

        await withTaskGroup(of: (Int, TrackAnalysis?).self) { group in
            var next = 0
            while next < min(limit, total) {
                let index = next
                let url = urls[index]
                group.addTask {
                    let r = try? await self.analyze(url)
                    return (index, r)
                }
                next += 1
            }
            while let item = await group.next() {
                results[item.0] = item.1
                done += 1
                progress?(done, total)
                if next < total, !Task.isCancelled {
                    let index = next
                    let url = urls[index]
                    group.addTask {
                        let r = try? await self.analyze(url)
                        return (index, r)
                    }
                    next += 1
                }
            }
        }
        return results.compactMap { $0 }
    }

    // MARK: - Cálculo

    private static func computeAnalysis(url: URL, modified: Date) async throws -> TrackAnalysis {
        let decoded = try AnalysisAudioDecoder.decodeMono(url: url)
        try Task.checkCancellation()
        let f = AnalysisPipeline.analyze(samples: decoded.samples, sampleRate: decoded.sampleRate,
                                         duration: decoded.duration)
        return TrackAnalysis(fileURL: url, fileModified: modified, duration: f.duration,
                             bpm: f.bpm, bpmConfidence: f.bpmConfidence, firstBeat: f.firstBeat,
                             key: f.key, keyConfidence: f.keyConfidence, energy: f.energy,
                             energyCurve: f.energyCurve, mixInPoint: f.mixIn, mixOutPoint: f.mixOut)
    }

    // MARK: - Caché

    private static func modificationDate(of url: URL) throws -> Date {
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        return values.contentModificationDate ?? .distantPast
    }

    /// Clave estable (FNV-1a 64 de la ruta). `hashValue` no sirve: cambia en cada ejecución.
    static func cacheKey(for url: URL) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in url.standardizedFileURL.path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return "v\(cacheVersion)-" + String(hash, radix: 16)
    }

    private func cacheFile(for key: String) -> URL {
        cacheDirectory.appendingPathComponent(key + ".json", isDirectory: false)
    }

    private func isValid(_ a: TrackAnalysis, url: URL, modified: Date) -> Bool {
        a.fileURL.standardizedFileURL.path == url.standardizedFileURL.path
            && abs(a.fileModified.timeIntervalSince(modified)) < 0.001
    }

    private func cachedAnalysis(key: String, url: URL, modified: Date) -> TrackAnalysis? {
        if let m = memoryCache[key], isValid(m, url: url, modified: modified) { return m }
        guard let data = try? Data(contentsOf: cacheFile(for: key)),
              let decoded = try? JSONDecoder().decode(TrackAnalysis.self, from: data),
              isValid(decoded, url: url, modified: modified) else { return nil }
        memoryCache[key] = decoded
        return decoded
    }

    private func store(_ analysis: TrackAnalysis, key: String) {
        memoryCache[key] = analysis
        // Errores de escritura de caché no son fatales
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(analysis)
            try data.write(to: cacheFile(for: key), options: .atomic)
        } catch {
            // ignorar
        }
    }
}

// MARK: - Pipeline puro (testeable sin archivos)

enum AnalysisPipeline {

    struct Features: Sendable {
        var duration: Double
        var bpm: Double
        var bpmConfidence: Double
        var firstBeat: Double
        var key: CamelotKey?
        var keyConfidence: Double
        var energy: Double
        var energyCurve: [Float]
        var mixIn: Double
        var mixOut: Double
    }

    /// Análisis completo sobre muestras mono.
    static func analyze(samples: [Float], sampleRate: Double, duration: Double? = nil) -> Features {
        let dur = duration ?? (sampleRate > 0 ? Double(samples.count) / sampleRate : 0)

        // Tempo y rejilla
        let onsets = AnalysisDSP.onsetEnvelope(samples, sampleRate: sampleRate)
        var tempo = AnalysisDSP.estimateTempo(envelope: onsets.envelope, frameRate: onsets.frameRate)
        if tempo.confidence < 0.05 { tempo = AnalysisDSP.TempoEstimate(bpm: 0, confidence: 0) }
        let firstBeat = tempo.bpm > 0 ? AnalysisDSP.estimateFirstBeat(onsets, bpm: tempo.bpm) : 0

        // Tonalidad
        let chroma = AnalysisDSP.chromagram(samples, sampleRate: sampleRate)
        let keyEstimate = AnalysisDSP.estimateKey(chroma: chroma)

        // Energía
        let rms = AnalysisDSP.windowRMS(samples, sampleRate: sampleRate)
        let peakTimes = AnalysisDSP.onsetPeaks(onsets).map { onsets.time(ofFrame: Double($0)) }
        let profile = AnalysisDSP.energyProfile(rms: rms, onsetTimes: peakTimes)

        // Puntos de mezcla
        let mix = AnalysisDSP.mixPoints(curve: profile.curve, duration: dur,
                                        bpm: tempo.bpm, firstBeat: firstBeat)

        return Features(duration: dur, bpm: tempo.bpm, bpmConfidence: tempo.confidence,
                        firstBeat: firstBeat, key: keyEstimate?.camelot,
                        keyConfidence: keyEstimate?.confidence ?? 0,
                        energy: profile.energy, energyCurve: profile.curve,
                        mixIn: mix.mixIn, mixOut: mix.mixOut)
    }
}
