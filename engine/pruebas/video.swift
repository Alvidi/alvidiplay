// Hace un vídeo de prueba de colores (sin sonido): swift video.swift SALIDA.mp4 SEGUNDOS
import AVFoundation
import CoreVideo
let out = URL(fileURLWithPath: CommandLine.arguments[1]); let seconds = Int(CommandLine.arguments[2]) ?? 4
try? FileManager.default.removeItem(at: out)
let w = 640, h = 360, fps: Int32 = 10
let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
for i in 0..<(seconds * Int(fps)) {
    while !input.isReadyForMoreMediaData { usleep(1000) }
    var pb: CVPixelBuffer?; CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &pb)
    CVPixelBufferLockBaseAddress(pb!, []); let p = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self)
    let row = CVPixelBufferGetBytesPerRow(pb!)
    for y in 0..<h { for x in 0..<w { let o = y * row + x * 4; p[o] = UInt8((x + i * 8) % 256); p[o + 1] = UInt8(y % 256); p[o + 2] = 160; p[o + 3] = 255 } }
    CVPixelBufferUnlockBaseAddress(pb!, [])
    adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0); writer.finishWriting { done.signal() }; done.wait()
