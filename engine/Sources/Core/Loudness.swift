import AVFoundation
import Combine

/// Lo fuerte que suena una canción entera, con la norma ITU-R BS.1770 (los LUFS de emisoras, Spotify y Apple Music).
struct Loudness: Codable, Sendable, Equatable {
    let lufs: Double
    /// Muestra más alta, en decibelios (0 es el máximo posible).
    let peak: Double
    /// Cómo se reparte entre graves y agudos, para el ecualizador automático. Las medidas antiguas no lo llevan.
    var spectrum: [Double]?

    /// El nivel de Apple Music. A -14, como Spotify, muchas flojas no podrían subir sin saturar.
    static let target = -16.0
    /// Aire que se deja arriba para que, al subir una floja, no sature.
    static let ceiling = -1.5

    /// Por cuánto hay que multiplicar el volumen. Las fuertes bajan; las flojas suben solo hasta donde cabe.
    var gain: Float {
        let wanted = Self.target - lufs
        let db = wanted <= 0 ? wanted : min(wanted, max(0, Self.ceiling - peak), 12)
        return Float(pow(10, db / 20))
    }

    /// Solo lee el archivo. Con `gain` mide cómo quedaría al reproducirlo así.
    static func measure(_ url: URL, gain: Float = 1, through processor: Equalizer.Processor? = nil) async -> Loudness? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let rate = 48_000
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        if gain != 1 { output.audioMix = mix(track, gain) }
        if let processor { output.audioMix = Equalizer.mix(track, processor) }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var filters = [KFilter(), KFilter()]
        var meter = Equalizer.Meter()
        var peak: Float = 0
        // Bloques de 400 ms que avanzan de 100 en 100: se suma por tramos de 100 ms y luego se juntan de cuatro en cuatro.
        var slices: [Double] = [], sum = 0.0, count = 0
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); _ = meter.finish(); return nil }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var part = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: part.count * 4, destination: &part)
            for i in stride(from: 0, to: part.count - 1, by: 2) {
                peak = max(peak, abs(part[i]), abs(part[i + 1]))
                let l = filters[0].run(Double(part[i])), r = filters[1].run(Double(part[i + 1]))
                sum += l * l + r * r
                meter.add(part[i], part[i + 1], rate: Double(rate))
                count += 1
                if count == rate / 10 { slices.append(sum / Double(count)); sum = 0; count = 0 }
            }
        }
        let spectrum = meter.finish()
        guard reader.status == .completed, slices.count >= 4, peak > 0 else { return nil }
        let blocks = (0...(slices.count - 4)).map { slices[$0..<($0 + 4)].reduce(0, +) / 4 }
        func level(_ power: Double) -> Double { -0.691 + 10 * log10(max(power, 1e-12)) }
        func mean(_ b: [Double]) -> Double { b.reduce(0, +) / Double(b.count) }
        // Los silencios y las partes muy flojas no cuentan para la media.
        let heard = blocks.filter { level($0) > -70 }
        guard !heard.isEmpty else { return nil }
        let gate = level(mean(heard)) - 10
        let loud = heard.filter { level($0) > gate }
        guard !loud.isEmpty else { return nil }
        return Loudness(lufs: level(mean(loud)), peak: 20 * log10(Double(peak)), spectrum: spectrum)
    }

    static func mix(_ track: AVAssetTrack, _ gain: Float) -> AVAudioMix {
        let p = AVMutableAudioMixInputParameters(track: track)
        p.setVolume(gain, at: .zero)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [p]
        return mix
    }

    /// Imita cómo oye la gente: realza un poco los agudos y quita los graves más profundos (filtro K, a 48 kHz).
    private struct KFilter {
        private var a1 = 0.0, a2 = 0.0, b1 = 0.0, b2 = 0.0
        mutating func run(_ x: Double) -> Double {
            let w = x + 1.69065929318241 * a1 - 0.73248077421585 * a2
            let y = 1.53512485958697 * w - 2.69169618940638 * a1 + 1.19839281085285 * a2
            a2 = a1; a1 = w
            let v = y + 1.99004745483398 * b1 - 0.99007225036621 * b2
            let z = v - 2 * b1 + b2
            b2 = b1; b1 = v
            return z
        }
    }
}

/// Mide una vez cada canción, en segundo plano, y recuerda el resultado junto a la biblioteca.
@MainActor
final class LoudnessStore: ObservableObject {
    private struct Entry: Codable { let stamp: Date, level: Loudness? }
    private static let key = "igualarVolumen"

    @Published var on: Bool { didSet { defaults?.set(on, forKey: Self.key); changed?() } }
    @Published private(set) var pending = 0
    /// Avisa al reproductor de que puede haber un nivel nuevo.
    var changed: (() -> Void)?

    private let library: Library
    private let defaults: UserDefaults?
    private var entries: [String: Entry] = [:]
    private var folder: URL?
    private var task: Task<Void, Never>?
    private var watching: AnyCancellable?

    init(library: Library, defaults: UserDefaults? = .standard) {
        self.library = library
        self.defaults = defaults
        on = defaults?.object(forKey: Self.key) as? Bool ?? true
        // Cambiar el nombre o las etiquetas no toca el sonido: el análisis sigue valiendo.
        library.edited.append { [weak self] old, new in
            guard let self, var entry = self.entries.removeValue(forKey: old) else { return }
            if let before = library.tracks.first(where: { $0.id == old }) ?? library.tracks.first(where: { $0.id == new }),
               case let url = before.url.deletingLastPathComponent().appendingPathComponent((new as NSString).lastPathComponent),
               let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date {
                entry = Entry(stamp: stamp, level: entry.level)
            }
            self.entries[new] = entry
            self.save()
        }
        watching = library.$tracks.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] tracks in
            MainActor.assumeIsolated { self?.measure(tracks) }
        }
    }

    func level(_ track: Track) -> Loudness? { entries[track.id].flatMap { $0.stamp == track.modified ? $0.level : nil } }

    /// nil si todavía no se sabe.
    func gain(_ track: Track) -> Float? { on ? level(track)?.gain : 1 }

    private func measure(_ tracks: [Track]) {
        task?.cancel()
        if folder != library.root {
            folder = library.root
            entries = library.dataFile("volumen.json").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
            changed?()
        }
        let todo = tracks.filter { t in entries[t.id].map { $0.stamp != t.modified || ($0.level != nil && $0.level?.spectrum == nil) } ?? true }
        pending = todo.count
        guard !todo.isEmpty else { return }
        task = Task { [weak self] in
            for track in todo {
                let work = Task.detached(priority: .utility) { await Loudness.measure(track.url) }
                let level = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, let self else { return }
                self.entries[track.id] = Entry(stamp: track.modified, level: level)
                self.pending -= 1
                self.changed?()
                self.save()
            }
        }
    }

    private func save() {
        guard let file = library.dataFile("volumen.json") else { return }
        let present = Set(library.tracks.map(\.id))
        if !present.isEmpty { entries = entries.filter { present.contains($0.key) } }
        try? Library.write(entries, to: file)
    }
}
