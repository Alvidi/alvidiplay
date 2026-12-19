import AVFoundation
import CoreGraphics
import ImageIO

/// Carátulas: se leen de dentro de cada archivo cuando hacen falta, reducidas, y se guardan un rato en memoria.
final class ArtworkStore: @unchecked Sendable {
    static let shared = ArtworkStore()
    private final class Box { let image: CGImage?; init(_ i: CGImage?) { image = i } }
    private let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.totalCostLimit = 120_000_000
        return c
    }()

    private static func key(_ track: Track, _ pixels: Int) -> NSString { "\(pixels)|\(track.modified.timeIntervalSince1970)|\(track.url.path)" as NSString }

    /// La que ya esté leída, sin esperar.
    func cached(_ track: Track, pixels: Int) -> CGImage? { cache.object(forKey: Self.key(track, pixels))?.image }

    func image(for track: Track, pixels: Int) async -> CGImage? {
        let key = Self.key(track, pixels)
        if let hit = cache.object(forKey: key) { return hit.image }
        let image = await Self.load(track, pixels: pixels)
        cache.setObject(Box(image), forKey: key, cost: image.map { $0.bytesPerRow * $0.height } ?? 1)
        return image
    }

    private static func load(_ track: Track, pixels: Int) async -> CGImage? {
        let asset = AVURLAsset(url: track.url)
        if let common = try? await asset.load(.commonMetadata),
           let item = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork).first,
           let data = try? await item.load(.dataValue), let image = thumbnail(data, pixels: pixels) {
            return image
        }
        guard track.kind == .video else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: pixels, height: pixels)
        return try? await generator.image(at: CMTime(seconds: min(5, track.duration / 4), preferredTimescale: 600)).image
    }

    static func thumbnail(_ data: Data, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    }

    /// Pasa cualquier imagen (YouTube las da en WebP) a JPEG, que es lo que va dentro de los archivos.
    static func jpeg(_ data: Data, pixels: Int = 1280) -> Data? {
        guard let image = thumbnail(data, pixels: pixels) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
