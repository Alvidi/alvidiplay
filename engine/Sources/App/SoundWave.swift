import AVFoundation
import SwiftUI

/// La onda de detrás del reproductor: se mueve con lo que suena y se queda quieta en pausa.
/// Va en capas de Core Animation, fuera de SwiftUI, para que apenas gaste.
/// En modo DJ sigue a la canción que suena en el DJ y a su reloj.
struct SoundWave: View {
    @EnvironmentObject private var player: Player
    @ObservedObject private var dj = DJMode.shared.wave
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var shape: SoundShape?

    var body: some View {
        let url = dj.url ?? player.current?.url
        WaveLayers(shape: shape, moving: (dj.url != nil ? dj.playing : player.playing) && !still, av: player.av)
            .opacity(shape == nil ? 0 : 1)
            .animation(.easeInOut(duration: 0.6), value: shape == nil)
            .allowsHitTesting(false).accessibilityHidden(true)
            .task(id: url) {
                shape = nil
                guard let url else { return }
                let work = Task.detached(priority: .utility) { await SoundShape.read(url) }
                let new = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled { shape = new }
            }
    }
}

private struct WaveLayers: NSViewRepresentable {
    let shape: SoundShape?
    let moving: Bool
    let av: AVPlayer

    func makeNSView(context: Context) -> WaveView { WaveView(av) }
    func updateNSView(_ view: WaveView, context: Context) { view.av = av; view.sound = shape; view.moving = moving }
    static func dismantleNSView(_ view: WaveView, coordinator: ()) { view.moving = false }

    final class WaveView: NSView {
        var sound: SoundShape? { didSet { if sound != nil { draw() } } }
        var moving = false { didSet { if moving != oldValue { run() } } }
        var av: AVPlayer
        private let fills = (0..<3).map { _ in CAShapeLayer() }
        private let edges = (0..<3).map { _ in CAShapeLayer() }
        private var timer: Timer?

        init(_ av: AVPlayer) {
            self.av = av
            super.init(frame: .zero)
            wantsLayer = true
            let colors: [NSColor] = [NSColor(Theme.blue), NSColor(Theme.sky), .white]
            for band in 0..<3 {
                fills[band].fillColor = colors[band].withAlphaComponent([0.24, 0.14, 0.05][band]).cgColor
                edges[band].fillColor = nil
                edges[band].strokeColor = colors[band].withAlphaComponent([0.42, 0.28, 0.10][band]).cgColor
                edges[band].lineWidth = 1
                layer?.addSublayer(fills[band]); layer?.addSublayer(edges[band])
            }
        }
        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); draw() }

        private func run() {
            timer?.invalidate(); timer = nil
            guard moving else { return }
            let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            t.tolerance = 0.008
            RunLoop.main.add(t, forMode: .common) // también mientras se arrastra o se desplaza la lista
            timer = t
        }

        private func tick() {
            guard let window else { return }
            // Tapada o minimizada no hay nada que dibujar. (Fuera de la pantalla, como en las pruebas, sí.)
            if window.isMiniaturized || (window.styleMask.contains(.titled) && !window.occlusionState.contains(.visible)) { return }
            draw()
        }

        private func draw() {
            let now = DJMode.shared.wave.url != nil ? (DJMode.shared.time ?? 0) : av.currentTime().seconds
            guard let sound, now.isFinite, bounds.width > 10 else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for band in 0..<3 { draw(band, sound, now) }
            CATransaction.commit()
        }

        /// Cada golpe nace en el centro y se va hacia los lados. Graves anchos y lentos; agudos finos y rápidos.
        private func draw(_ band: Int, _ sound: SoundShape, _ now: Double) {
            let turns = [2.2, 3.7, 6.1][band], speed = [1.1, -1.7, 2.6][band], tall = [0.52, 0.42, 0.30][band]
            let width = bounds.width, height = bounds.height, mid = height / 2
            let steps = max(2, Int(width / 8))
            var top: [CGPoint] = [], bottom: [CGPoint] = []
            top.reserveCapacity(steps + 1); bottom.reserveCapacity(steps + 1)
            for i in 0...steps {
                let u = Double(i) / Double(steps), far = abs(u - 0.5) * 2
                let t = now - far * 0.9
                let loud = (sound.value(band, at: t) + sound.value(band, at: t - 0.05) + sound.value(band, at: t - 0.1)) / 3
                let a = loud.squareRoot() * tall * height * pow(max(0, 1 - far * far), 0.6)
                let angle = u * turns * 2 * .pi + now * speed
                top.append(CGPoint(x: u * width, y: mid - a * (0.55 + 0.45 * sin(angle))))
                bottom.append(CGPoint(x: u * width, y: mid + a * (0.55 + 0.45 * sin(angle + 1.9))))
            }
            let edge = CGMutablePath(), fill = CGMutablePath()
            edge.addLines(between: top)
            fill.addLines(between: top + bottom.reversed())
            fill.closeSubpath()
            edges[band].path = edge
            fills[band].path = fill
        }
    }
}
