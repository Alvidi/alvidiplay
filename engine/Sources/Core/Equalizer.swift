import Accelerate
import AVFoundation
import MediaToolbox

/// El ecualizador: diez filtros, de graves a agudos, más un punto de amplitud. Trabaja sobre lo que suena, en el momento;
/// el archivo no cambia nunca.
enum Equalizer {
    static let bands: [Double] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let range = 10.0
    static let flat = [Double](repeating: 0, count: bands.count)
    private static let q = 1.41

    /// Lo que hay que hacerle a una canción.
    struct Setting: Equatable, Sendable {
        /// Decibelios de cada filtro. No son los que se piden: los filtros vecinos se suman y hay que descontarlo (ver `solve`).
        var filters = Equalizer.flat
        /// Para que con y sin ecualizador suene igual de fuerte.
        var trim = 0.0
        /// Cuánto se abre el estéreo; 1, como está.
        var width = 1.0
        var neutral: Bool { filters.allSatisfy { $0 == 0 } && trim == 0 && width == 1 }
    }

    struct Biquad { var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0 }

    /// Filtro de campana (Audio EQ Cookbook, de Robert Bristow-Johnson).
    static func biquad(_ hz: Double, _ db: Double, rate: Double) -> Biquad {
        guard db != 0, hz < rate * 0.49 else { return Biquad() }
        let w = 2 * Double.pi * hz / rate, alpha = sin(w) / (2 * q), a = pow(10, db / 40), c = cos(w)
        let a0 = 1 + alpha / a
        return Biquad(b0: (1 + alpha * a) / a0, b1: -2 * c / a0, b2: (1 - alpha * a) / a0, a1: -2 * c / a0, a2: (1 - alpha / a) / a0)
    }

    /// Cuánto sube o baja cada banda con todos los filtros a la vez.
    static func response(_ filters: [Double], rate: Double = 48_000) -> [Double] {
        let all = zip(bands, filters).map { biquad($0, $1, rate: rate) }
        return bands.map { hz in
            let w = 2 * Double.pi * hz / rate
            func power(_ x: Double, _ y: Double, _ z: Double) -> Double {
                let re = x + y * cos(w) + z * cos(2 * w), im = y * sin(w) + z * sin(2 * w)
                return re * re + im * im
            }
            return all.reduce(0) { $0 + 10 * log10(power($1.b0, $1.b1, $1.b2) / power(1, $1.a1, $1.a2)) }
        }
    }

    /// Convierte la curva deseada en un ajuste listo para sonar. `spectrum` es el de la canción, si ya se ha medido.
    static func solve(_ curve: [Double], width: Double = 1, spectrum: [Double]?) -> Setting {
        guard curve.contains(where: { abs($0) > 0.05 }) || width != 1 else { return Setting() }
        var f = curve
        for _ in 0..<12 {
            let now = response(f)
            for i in f.indices { f[i] = min(max(f[i] + 0.7 * (curve[i] - now[i]), -15), 15) }
        }
        let after = response(f), song = spectrum ?? typical
        // Cada banda pesa lo que pesa al oído (filtro K de la norma de volumen).
        func loud(_ extra: [Double]) -> Double {
            var sum = 0.0
            for i in bands.indices { let db: Double = song[i] + ear[i] + extra[i]; sum += pow(10, db / 10) }
            return sum
        }
        return Setting(filters: f, trim: 10 * log10(loud(flat) / loud(after)), width: width)
    }

    private static let ear = [-8, -2.5, -0.7, -0.2, 0, 0.7, 2.8, 3.8, 4, 4]

    // MARK: Automático

    /// Cómo reparte su fuerza, de graves a agudos, una grabación bien equilibrada (dB por octava). Es una media de música comercial.
    static let typical = [-8.0, 0, 0, -2, -3.5, -5, -7, -9.5, -13.5, -21]

    /// Corrección suave hacia lo equilibrado: ni la mitad de la diferencia y con tope, para que la canción siga siendo la misma.
    static func automatic(_ spectrum: [Double]) -> [Double] {
        guard spectrum.count == bands.count else { return flat }
        // Se comparan las formas, no el volumen.
        let core = 1...8
        let gap: [Double] = zip(typical, spectrum).map { $0 - $1 }
        let offset: Double = gap[core].reduce(0, +) / Double(core.count)
        let raw: [Double] = gap.map { $0 - offset }
        var out: [Double] = raw.indices.map { i -> Double in
            let a = raw[max(0, i - 1)], b = raw[min(raw.count - 1, i + 1)]
            let soft: Double = (a + 2 * raw[i] + b) / 4 * 0.45
            return min(max(soft, -3), 3)
        }
        // En los extremos no se sube lo que no hay: abajo es ruido y arriba YouTube lo recorta.
        out[0] = min(out[0], 1)
        out[9] = min(out[9], 2)
        return out
    }

    /// Mide el reparto de la canción mientras se lee para el volumen.
    struct Meter {
        private static let size = 8192
        private let setup = vDSP_create_fftsetup(13, FFTRadix(kFFTRadix2))!
        private let window: [Float]
        private var left: [Float] = [], right: [Float] = []
        private var blocks: [[Double]] = []
        init() {
            var w = [Float](repeating: 0, count: Self.size)
            vDSP_hann_window(&w, vDSP_Length(Self.size), Int32(vDSP_HANN_DENORM))
            window = w
            left.reserveCapacity(Self.size); right.reserveCapacity(Self.size)
        }
        mutating func add(_ l: Float, _ r: Float, rate: Double) {
            left.append(l); right.append(r)
            guard left.count == Self.size else { return }
            var out = [Double](repeating: 0, count: bands.count)
            spectrum(left, rate, &out); spectrum(right, rate, &out)
            blocks.append(out)
            left.removeAll(keepingCapacity: true); right.removeAll(keepingCapacity: true)
        }
        private func spectrum(_ x: [Float], _ rate: Double, _ out: inout [Double]) {
            let half = Self.size / 2
            var re = [Float](repeating: 0, count: half), im = re, y = x, power = re
            vDSP_vmul(x, 1, window, 1, &y, 1, vDSP_Length(Self.size))
            re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
                var z = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                y.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &z, 1, vDSP_Length(half)) }
                vDSP_fft_zrip(setup, &z, 1, 13, FFTDirection(FFT_FORWARD))
                im[0] = 0
                vDSP_zvmags(&z, 1, &power, 1, vDSP_Length(half))
            } }
            let step = rate / Double(Self.size)
            for (n, hz) in bands.enumerated() {
                let a = max(1, Int((hz / 2.squareRoot() / step).rounded())), b = min(half, Int((hz * 2.squareRoot() / step).rounded()))
                if a < b { var sum: Float = 0; power.withUnsafeBufferPointer { vDSP_sve($0.baseAddress! + a, 1, &sum, vDSP_Length(b - a)) }; out[n] += Double(sum) }
            }
        }
        /// dB de cada banda; lo muy flojo no cuenta.
        func finish() -> [Double]? {
            vDSP_destroy_fftsetup(setup)
            let sums = blocks.map { $0.reduce(0, +) }
            guard !sums.isEmpty else { return nil }
            let gate = sums.reduce(0, +) / Double(sums.count) / 100
            let heard = zip(blocks, sums).filter { $0.1 > gate && $0.1 > 1e-6 }.map(\.0)
            guard !heard.isEmpty else { return nil }
            let mean = bands.indices.map { n in heard.reduce(0) { $0 + $1[n] } / Double(heard.count) }
            let total = mean.reduce(0, +)
            return mean.map { max(10 * log10($0 / total + 1e-9), -80) }
        }
    }

    // MARK: Lo que trabaja mientras suena

    /// Procesa el sonido de un archivo. `setting` se puede cambiar mientras suena: el cambio entra poco a poco, sin chasquidos.
    final class Processor: @unchecked Sendable {
        private let lock = NSLock()
        private var wanted = Setting()
        private var wantedBoost = 1.0
        // Para las pruebas: cuánto ha trabajado y cuánto ha tenido que frenar.
        private(set) var frames = 0, held = 0, worst = 0.0

        // Desde aquí, solo lo toca el hilo del sonido.
        private var goal = Setting(), boost = 1.0
        private var now = Setting(), nowBoost = 1.0, fresh = true
        private var coefs = [Biquad](repeating: Biquad(), count: bands.count)
        private var state = [Double](repeating: 0, count: bands.count * 4)
        private var hold = 1.0
        fileprivate var rate = 44_100.0, interleaved = false, usable = false

        func set(_ s: Setting, boost: Double) { lock.lock(); wanted = s; wantedBoost = boost; lock.unlock() }

        func prepare(rate: Double) { self.rate = rate; state = state.map { _ in 0 }; hold = 1; fresh = true }

        private static func near(_ a: Double, _ b: Double, _ step: Double) -> Double { abs(a - b) <= step ? b : a + (b > a ? step : -step) }

        /// `step` es 1 con los canales separados y 2 si van alternados.
        func run(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>?, count: Int, step: Int = 1) {
            if lock.try() { goal = wanted; boost = wantedBoost; lock.unlock() }
            if fresh { now = goal; nowBoost = boost; fresh = false; retune() }
            frames += count
            var at = 0
            while at < count {
                let n = min(128, count - at)
                if now != goal || nowBoost != boost {
                    for i in now.filters.indices { now.filters[i] = Self.near(now.filters[i], goal.filters[i], 0.1) }
                    now.trim = Self.near(now.trim, goal.trim, 0.1)
                    now.width = Self.near(now.width, goal.width, 0.01)
                    nowBoost = Self.near(nowBoost, boost, 0.02)
                    retune()
                }
                // Sin nada que hacer, el sonido pasa tal cual, bit a bit.
                if !(now.neutral && nowBoost == 1 && hold == 1) { block(l + at * step, r.map { $0 + at * step }, n, step) }
                at += n
            }
        }

        private func retune() { for i in coefs.indices { coefs[i] = Equalizer.biquad(bands[i], now.filters[i], rate: rate) } }

        private func block(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>?, _ n: Int, _ step: Int) {
            let gain = pow(10, now.trim / 20) * nowBoost, width = now.width, release = 1 - exp(-1 / (0.12 * rate))
            let ceiling = 0.891 // -1 dB
            var low = 1.0
            defer { if low < 1 { worst = min(worst, 20 * log10(low)) } }
            state.withUnsafeMutableBufferPointer { s in coefs.withUnsafeBufferPointer { c in
                for i in 0..<n {
                    var x = Double(l[i * step]), y = r.map { Double($0[i * step]) } ?? x
                    for k in 0..<c.count where now.filters[k] != 0 {
                        let f = c[k], o = k * 4
                        let u = f.b0 * x + s[o]
                        s[o] = f.b1 * x - f.a1 * u + s[o + 1]; s[o + 1] = f.b2 * x - f.a2 * u
                        let v = f.b0 * y + s[o + 2]
                        s[o + 2] = f.b1 * y - f.a1 * v + s[o + 3]; s[o + 3] = f.b2 * y - f.a2 * v
                        x = u; y = v
                    }
                    if width != 1 { let m = (x + y) / 2, d = (x - y) / 2 * width; x = m + d; y = m - d }
                    x *= gain; y *= gain
                    // Freno de picos: baja al instante lo que saturaría y lo suelta despacio.
                    let top = max(abs(x), abs(y))
                    hold += (1 - hold) * release
                    if hold > 0.99999 { hold = 1 }
                    if top * hold > ceiling { hold = ceiling / top }
                    if hold < 0.966 { held += 1 }
                    low = min(low, hold)
                    l[i * step] = Float(x * hold)
                    if let r { r[i * step] = Float(y * hold) }
                }
            } }
        }
    }

    /// Engancha un procesador al sonido de un archivo.
    static func mix(_ track: AVAssetTrack, _ processor: Processor) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passUnretained(processor).toOpaque(),
            init: { _, info, storage in storage.pointee = Unmanaged<Processor>.fromOpaque(info!).retain().toOpaque() },
            finalize: { tap in Unmanaged<Processor>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in
                let p = Unmanaged<Processor>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue(), f = format.pointee
                p.usable = f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
                p.interleaved = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
                p.prepare(rate: f.mSampleRate)
            },
            unprepare: { _ in },
            process: { tap, count, _, list, done, flags in
                guard MTAudioProcessingTapGetSourceAudio(tap, count, list, flags, nil, done) == noErr else { return }
                let p = Unmanaged<Processor>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let all = UnsafeMutableAudioBufferListPointer(list)
                guard p.usable, let first = all.first, let l = first.mData?.assumingMemoryBound(to: Float.self) else { return }
                let n = Int(done.pointee)
                // Más de dos canales no sale de YouTube: se deja como está.
                if all.count == 2 { p.run(l, all[1].mData?.assumingMemoryBound(to: Float.self), count: n) }
                else if all.count == 1, first.mNumberChannels == 1 { p.run(l, nil, count: n) }
                else if all.count == 1, p.interleaved, first.mNumberChannels == 2 { p.run(l, l + 1, count: n, step: 2) }
            })
        var tap: Unmanaged<MTAudioProcessingTap>?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) == noErr, let tap else { return nil }
        let p = AVMutableAudioMixInputParameters(track: track)
        p.audioTapProcessor = tap.takeRetainedValue()
        let mix = AVMutableAudioMix()
        mix.inputParameters = [p]
        return mix
    }
}

/// Lo que ha elegido el usuario.
@MainActor
final class EqualizerStore: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case auto = "Automático", bass = "Más graves", voice = "Voces claras", rock = "Rock", electronic = "Electrónica", manual = "A mano"
        var id: String { rawValue }
        var curve: [Double]? {
            switch self {
            case .bass: [4, 5, 4, 1.5, 0, 0, 0, 0, 0, 0]
            case .voice: [-3, -2.5, -1.5, -1, 0.5, 2, 3, 2.5, 1, 0]
            case .rock: [2, 3.5, 2.5, 0.5, -1, -0.5, 1, 2.5, 3, 2]
            case .electronic: [4, 4.5, 2, 0, -1.5, 0, 0.5, 1.5, 3, 3]
            case .auto, .manual: nil
            }
        }
    }

    @Published var on: Bool { didSet { defaults?.set(on, forKey: "ecualizador"); changed() } }
    @Published var mode: Mode { didSet { defaults?.set(mode.rawValue, forKey: "ecualizadorModo"); changed() } }
    @Published var enhance: Bool { didSet { defaults?.set(enhance, forKey: "ecualizadorRealce"); changed() } }
    @Published private(set) var manual: [Double] { didSet { defaults?.set(manual, forKey: "ecualizadorManual"); changed() } }
    var changed: () -> Void = {}
    /// El reparto de graves y agudos de una canción, si ya se ha medido.
    var spectrum: (Track) -> [Double]? = { _ in nil }
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        on = defaults?.bool(forKey: "ecualizador") ?? false
        mode = defaults?.string(forKey: "ecualizadorModo").flatMap(Mode.init) ?? .auto
        enhance = defaults?.bool(forKey: "ecualizadorRealce") ?? false
        let saved = defaults?.array(forKey: "ecualizadorManual") as? [Double] ?? []
        manual = saved.count == Equalizer.bands.count ? saved : Equalizer.flat
    }

    /// Las barras que se ven.
    func curve(_ track: Track?) -> [Double] {
        if let fixed = mode.curve { return fixed }
        return mode == .manual ? manual : track.flatMap(spectrum).map(Equalizer.automatic) ?? Equalizer.flat
    }

    func setting(_ track: Track) -> Equalizer.Setting {
        guard on else { return .init() }
        var c = curve(track)
        if enhance { c = zip(c, [1, 2, 1.5, 0, 0, 0, 0, 0.5, 1.5, 2]).map(+) }
        return Equalizer.solve(c, width: enhance ? 1.2 : 1, spectrum: spectrum(track))
    }

    /// Mover una barra pasa a «A mano», partiendo de lo que se estaba viendo.
    func move(_ band: Int, to db: Double, from track: Track?) {
        var c = curve(track)
        c[band] = min(max(db, -Equalizer.range), Equalizer.range)
        manual = c
        if mode != .manual { mode = .manual }
    }
    func reset() { manual = Equalizer.flat }

    /// En palabras, qué se le hace a esta canción.
    func words(_ track: Track?) -> String {
        guard mode == .auto else { return "" }
        guard let track else { return "Escucha cada canción y la equilibra sola." }
        guard spectrum(track) != nil else { return "Escuchando esta canción…" }
        let c = curve(track)
        func part(_ r: ClosedRange<Int>, _ name: String) -> String? {
            let m = r.map { c[$0] }.reduce(0, +) / Double(r.count)
            return abs(m) < 0.6 ? nil : (m > 0 ? "más " : "menos ") + name
        }
        let all = [part(1...3, "graves"), part(4...6, "medios"), part(7...9, "agudos")].compactMap { $0 }
        return all.isEmpty ? "Esta canción ya está equilibrada." : "A esta canción: " + all.joined(separator: " y ") + "."
    }
}
