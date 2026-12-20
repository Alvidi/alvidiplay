import Foundation
import AVFoundation

/// Errores del análisis.
public enum TrackAnalysisError: Error, Sendable {
    case cannotOpen(URL)
    case unsupportedFormat(URL)
    case emptyAudio(URL)
}

/// Decodifica un archivo a mono Float32 a baja frecuencia de muestreo (~11 kHz).
enum AnalysisAudioDecoder {

    struct Decoded: Sendable {
        var samples: [Float]
        var sampleRate: Double
        var duration: Double
    }

    /// Filtro biquad paso bajo (RBJ), forma directa transpuesta II.
    struct Biquad {
        var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
        var z1: Float = 0
        var z2: Float = 0

        static func lowpass(cutoff: Double, sampleRate: Double, q: Double = 0.7071) -> Biquad {
            let w0 = 2 * Double.pi * min(cutoff, sampleRate * 0.49) / sampleRate
            let alpha = sin(w0) / (2 * q)
            let cw = cos(w0)
            let a0 = 1 + alpha
            return Biquad(b0: Float((1 - cw) / 2 / a0), b1: Float((1 - cw) / a0),
                          b2: Float((1 - cw) / 2 / a0), a1: Float(-2 * cw / a0),
                          a2: Float((1 - alpha) / a0))
        }

        mutating func process(_ x: Float) -> Float {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    static func decodeMono(url: URL, targetRate: Double = 11025) throws -> Decoded {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw TrackAnalysisError.cannotOpen(url)
        }
        let format = file.processingFormat
        let srcRate = format.sampleRate
        let channels = Int(format.channelCount)
        guard srcRate > 0, channels > 0, format.commonFormat == .pcmFormatFloat32 else {
            throw TrackAnalysisError.unsupportedFormat(url)
        }

        // Diezmado entero: 44.1k -> 11025, 48k -> 12000, 22.05k -> 11025
        let factor = max(1, Int((srcRate / targetRate).rounded()))
        let outRate = srcRate / Double(factor)
        let chunk: AVAudioFrameCount = 1 << 16
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw TrackAnalysisError.unsupportedFormat(url)
        }

        let totalFrames = file.length
        var out: [Float] = []
        if totalFrames > 0 { out.reserveCapacity(Int(totalFrames) / factor + 1) }

        // Antialias: dos biquads (4º orden) antes de promediar
        var lp1 = Biquad.lowpass(cutoff: 0.45 * outRate, sampleRate: srcRate)
        var lp2 = lp1
        let invChannels = 1 / Float(channels)
        let invFactor = 1 / Float(factor)
        var acc: Float = 0
        var accCount = 0
        var decodedFrames = 0

        while file.framePosition < totalFrames {
            try Task.checkCancellation()
            do {
                try file.read(into: buffer, frameCount: chunk)
            } catch {
                // Archivo truncado: quedarse con lo leído si hay algo
                if out.isEmpty { throw TrackAnalysisError.cannotOpen(url) }
                break
            }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else { throw TrackAnalysisError.unsupportedFormat(url) }
            decodedFrames += n
            for i in 0..<n {
                var s: Float = 0
                for c in 0..<channels { s += data[c][i] }
                s *= invChannels
                if factor > 1 { s = lp2.process(lp1.process(s)) }
                acc += s
                accCount += 1
                if accCount == factor {
                    out.append(acc * invFactor)
                    acc = 0
                    accCount = 0
                }
            }
        }
        guard !out.isEmpty else { throw TrackAnalysisError.emptyAudio(url) }
        return Decoded(samples: out, sampleRate: outRate, duration: Double(decodedFrames) / srcRate)
    }
}
