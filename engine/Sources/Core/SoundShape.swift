import AVFoundation

/// Cómo se mueve el sonido de una canción: graves, medios y agudos, 30 veces por segundo, de 0 a 1.
/// Se calcula leyendo el archivo aparte; lo que suena no se toca.
struct SoundShape: Sendable {
    static let rate = 30.0
    let bands: [[Float]]

    static func read(_ url: URL) async -> SoundShape? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let hz = 22_050
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: hz, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        reader.add(output)
        guard reader.startReading() else { return nil }

        func smooth(_ cut: Float) -> Float { 1 - exp(-2 * .pi * cut / Float(hz)) }
        let a = smooth(180), b = smooth(2_500), slice = Int(Double(hz) / rate)
        var low: Float = 0, body: Float = 0, sum = SIMD3<Float>.zero, n = 0
        var bands = [[Float]](repeating: [], count: 3)
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); return nil }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var part = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: part.count * 4, destination: &part)
            for x in part {
                low += a * (x - low)
                body += b * (x - body)
                let v = SIMD3(low, body - low, x - body)
                sum += v * v
                n += 1
                if n == slice {
                    for i in 0..<3 { bands[i].append((sum[i] / Float(n)).squareRoot()) }
                    sum = .zero; n = 0
                }
            }
        }
        guard reader.status == .completed, !bands[0].isEmpty else { return nil }
        return SoundShape(bands: bands.map { band in
            // Cada canción se compara consigo misma: así se mueven igual las flojas y las fuertes.
            let top = max(band.sorted()[Int(Double(band.count - 1) * 0.97)], 1e-4)
            return band.map { min($0 / top, 1) }
        })
    }

    /// Valor en ese segundo, suavizado entre muestras.
    func value(_ band: Int, at time: Double) -> Double {
        let v = bands[band], p = time * Self.rate
        guard p >= 0, p < Double(v.count - 1) else { return 0 }
        let i = Int(p), f = p - Double(i)
        return Double(v[i]) * (1 - f) + Double(v[i + 1]) * f
    }
}
