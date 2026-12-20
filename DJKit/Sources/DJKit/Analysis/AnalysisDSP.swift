import Foundation
import Accelerate

/// Espacio de nombres para la lógica DSP pura del análisis (testeable con [Float]).
enum AnalysisDSP {}

// MARK: - FFT

/// FFT real reutilizable sobre vDSP clásico (zrip). No es thread-safe: una instancia por tarea.
final class SpectrumFFT {
    let size: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private var frame: [Float]
    private var real: [Float]
    private var imag: [Float]

    init?(size: Int) {
        guard size >= 16, size & (size - 1) == 0 else { return nil }
        let l = vDSP_Length(log2(Double(size)).rounded())
        guard let s = vDSP_create_fftsetup(l, FFTRadix(kFFTRadix2)) else { return nil }
        self.size = size
        self.log2n = l
        self.setup = s
        // Ventana Hann periódica
        self.window = (0..<size).map { i in
            Float(0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / Double(size)))
        }
        self.frame = [Float](repeating: 0, count: size)
        self.real = [Float](repeating: 0, count: size / 2)
        self.imag = [Float](repeating: 0, count: size / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Magnitudes (size/2 bins, escaladas ~1/N) de la trama que empieza en `start`.
    /// Fuera de la señal se rellena con ceros.
    func magnitudes(of signal: UnsafeBufferPointer<Float>, start: Int, into out: inout [Float]) {
        let n = size
        let half = n / 2
        if out.count != half { out = [Float](repeating: 0, count: half) }

        let available = max(0, min(n, signal.count - start))
        if available < n {
            for i in available..<n { frame[i] = 0 }
        }
        if available > 0, start >= 0, let base = signal.baseAddress {
            vDSP_vmul(base + start, 1, window, 1, &frame, 1, vDSP_Length(available))
        }

        var scale = 1 / Float(n)
        let setup = self.setup
        let log2n = self.log2n
        let frameCopy = frame
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                guard let rb = rp.baseAddress, let ib = ip.baseAddress else { return }
                var split = DSPSplitComplex(realp: rb, imagp: ib)
                frameCopy.withUnsafeBufferPointer { fp in
                    guard let fb = fp.baseAddress else { return }
                    fb.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                out.withUnsafeMutableBufferPointer { op in
                    guard let ob = op.baseAddress else { return }
                    vDSP_zvabs(&split, 1, ob, 1, vDSP_Length(half))
                    vDSP_vsmul(ob, 1, &scale, ob, 1, vDSP_Length(half))
                    // En zrip, realp[0] = DC e imagp[0] = Nyquist: el bin 0 es solo DC
                    ob[0] = abs(rb[0]) * scale
                }
            }
        }
    }
}

// MARK: - Utilidades

extension AnalysisDSP {
    /// Interpolación lineal en posición fraccionaria (0 fuera de rango).
    static func interpolate(_ a: [Float], at x: Double) -> Float {
        guard x >= 0, !a.isEmpty else { return 0 }
        let i = Int(x.rounded(.down))
        if i >= a.count - 1 { return i == a.count - 1 ? a[i] : 0 }
        let f = Float(x - Double(i))
        return a[i] * (1 - f) + a[i + 1] * f
    }

    /// Media móvil centrada de radio `radius` (con sumas prefijas).
    static func movingAverage(_ a: [Float], radius: Int) -> [Float] {
        guard !a.isEmpty, radius > 0 else { return a }
        var prefix = [Double](repeating: 0, count: a.count + 1)
        for i in 0..<a.count { prefix[i + 1] = prefix[i] + Double(a[i]) }
        var out = [Float](repeating: 0, count: a.count)
        for i in 0..<a.count {
            let lo = max(0, i - radius)
            let hi = min(a.count, i + radius + 1)
            out[i] = Float((prefix[hi] - prefix[lo]) / Double(hi - lo))
        }
        return out
    }

    /// Percentil (0...1) por ordenación; 0 si está vacío.
    static func percentile(_ a: [Float], _ p: Double) -> Float {
        guard !a.isEmpty else { return 0 }
        let s = a.sorted()
        let idx = Int((Double(s.count - 1) * min(max(p, 0), 1)).rounded())
        return s[idx]
    }

    static func median(_ a: [Float]) -> Float { percentile(a, 0.5) }

    /// Ajusta `t` a la rejilla origin + k*step.
    enum SnapMode { case nearest, floor, ceil }
    static func snap(_ t: Double, origin: Double, step: Double, mode: SnapMode) -> Double {
        guard step > 0 else { return t }
        let k = (t - origin) / step
        let r: Double
        switch mode {
        case .nearest: r = k.rounded()
        case .floor: r = k.rounded(.down)
        case .ceil: r = k.rounded(.up)
        }
        return origin + r * step
    }
}
