import CoreImage
import SwiftUI

/// El aspecto «paquete Alvidi»: azul, cristal y esquinas suaves. Todo sale de aquí.
enum Theme {
    static let blue = Color(red: 0.04, green: 0.48, blue: 1.0)
    static let sky = Color(red: 0.30, green: 0.76, blue: 1.0)
    static let deep = Color(red: 0.07, green: 0.20, blue: 0.62)
    static let navy = Color(red: 0.07, green: 0.15, blue: 0.34)
    static let warning = Color(red: 1.0, green: 0.80, blue: 0.16)
    static let gradient = LinearGradient(colors: [sky, blue], startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension View {
    /// Cristal. Con macOS 26 y sus herramientas usa el Liquid Glass de Apple; en los anteriores, uno propio parecido.
    @ViewBuilder
    func glass(_ radius: CGFloat = 18) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            modifier(ClassicGlass(radius: radius))
        }
        #else
        modifier(ClassicGlass(radius: radius))
        #endif
    }
}

private struct ClassicGlass: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let light = scheme == .dark ? 0.20 : 0.9
        content
            .background(.ultraThinMaterial, in: shape)
            .background(Theme.sky.opacity(scheme == .dark ? 0.07 : 0.05), in: shape)
            .overlay(shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(light), .white.opacity(0.06), .white.opacity(light * 0.4)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 16, y: 6)
    }
}

/// Fondo con manchas de luz azul y un reflejo de la carátula de lo que suena.
struct Backdrop: View {
    var cover = 0.32
    @EnvironmentObject private var player: Player
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
        ZStack {
            dark ? Color(red: 0.03, green: 0.05, blue: 0.11) : Color(red: 0.93, green: 0.96, blue: 1.0)
            RadialGradient(colors: [Theme.blue.opacity(dark ? 0.50 : 0.30), .clear], center: .topLeading, startRadius: 0, endRadius: 620)
            RadialGradient(colors: [Theme.sky.opacity(dark ? 0.22 : 0.35), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 700)
            RadialGradient(colors: [Theme.deep.opacity(dark ? 0.75 : 0.12), .clear], center: .bottom, startRadius: 0, endRadius: 480)
            // Suma luz en vez de tapar: el fondo sigue siendo azul.
            CoverGlow(track: player.current).opacity(cover).blendMode(dark ? .plusLighter : .normal)
        }
        .ignoresSafeArea()
    }
}

/// La carátula convertida en luz. Se desenfoca una sola vez, en pequeño: un desenfoque en vivo gastaría todo el rato.
private struct CoverGlow: View {
    let track: Track?
    @State private var light: CGImage?

    var body: some View {
        GeometryReader { g in
            if let light {
                Image(decorative: light, scale: 1).resizable().interpolation(.high).scaledToFill()
                    .frame(width: g.size.width, height: g.size.height).clipped().transition(.opacity).id(track?.url)
            }
        }
        .animation(.easeInOut(duration: 0.9), value: track?.url)
        .task(id: track.map { "\($0.url.path)|\($0.modified.timeIntervalSince1970)" }) {
            var found: CGImage?
            if let track, let image = await ArtworkStore.shared.image(for: track, pixels: 120) {
                found = await Task.detached(priority: .utility) { Self.melt(image) }.value
            }
            if !Task.isCancelled { light = found }
        }
    }

    nonisolated private static func melt(_ image: CGImage) -> CGImage? {
        let source = CIImage(cgImage: image)
        let soft = source.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: Double(image.width) * 0.22])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5, kCIInputBrightnessKey: -0.04])
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(soft, from: source.extent)
    }
}

/// Portada de una lista: hasta cuatro carátulas juntas.
struct Mosaic: View {
    let tracks: [Track]
    var radius: CGFloat = 12
    var pixels = 240

    var body: some View {
        let four = Array(tracks.prefix(4))
        Group {
            if four.count == 4 {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { tile(four[0]); tile(four[1]) }
                    GridRow { tile(four[2]); tile(four[3]) }
                }
            } else if let first = four.first {
                tile(first)
            } else {
                Theme.gradient.opacity(0.85).overlay { Image(systemName: "music.note.list").font(.title2).foregroundStyle(.white.opacity(0.9)) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityHidden(true)
    }
    private func tile(_ track: Track) -> some View { Artwork(track: track, pixels: pixels, radius: 0) }
}

struct Artwork: View {
    let track: Track?
    var pixels = 480
    var radius: CGFloat = 10
    @State private var image: CGImage?

    var body: some View {
        // El hueco manda en el tamaño; la imagen lo rellena y se recorta.
        Rectangle().fill(Theme.gradient.opacity(0.85))
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    GeometryReader { g in
                        Image(systemName: track?.kind == .video ? "play.rectangle.fill" : "music.note")
                            .font(.system(size: min(g.size.width, g.size.height) * 0.38, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: g.size.width, height: g.size.height)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            // La fecha también cuenta: al cambiar solo la carátula, la ruta es la misma.
            .task(id: track.map { "\($0.url.path)|\($0.modified.timeIntervalSince1970)" }) {
                var found: CGImage?
                if let track { found = await ArtworkStore.shared.image(for: track, pixels: pixels) }
                if !Task.isCancelled { image = found }
            }
            .accessibilityHidden(true)
    }
}

/// Botón de icono redondo, con su nombre para el ratón y para VoiceOver.
struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 15
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? AnyShapeStyle(Theme.blue) : AnyShapeStyle(.primary))
                .frame(width: size * 2.1, height: size * 2.1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct EmptyState: View {
    let symbol: String, title: String, text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 42, weight: .light)).foregroundStyle(Theme.gradient)
            Text(title).font(.title3.bold())
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}
