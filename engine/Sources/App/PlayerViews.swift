import AVKit
import SwiftUI

struct PlayerBar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player
    /// En modo DJ la barra enseña lo que suena en el DJ (solo cambia al cambiar de canción).
    @ObservedObject private var dj = DJMode.shared.wave

    var body: some View {
        HStack(spacing: 16) {
            Button { model.nowPlayingOpen = true } label: {
                HStack(spacing: 10) {
                    Artwork(track: dj.url != nil ? DJMode.shared.currentTrack : player.current, pixels: 120, radius: 9).frame(width: 52, height: 52).shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dj.url != nil ? DJMode.shared.title(DJMode.shared.current) : player.current?.title ?? "Nada sonando").fontWeight(.semibold).lineLimit(1)
                        Text(dj.url != nil ? "Modo DJ · " + (DJMode.shared.currentTrack?.artist ?? "") : player.current?.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Ocupa lo que pida el título, hasta la mitad del hueco; solo se corta si la ventana es estrecha.
            .frame(minWidth: 160, alignment: .leading)
            .help("Abrir lo que suena")
            .disabled(player.current == nil)
            .layoutPriority(1)
            // En pantallas muy anchas, los mandos se quedan en medio con un tope y el sobrante va a los lados.
            Spacer(minLength: 0)

            VStack(spacing: 2) {
                if dj.url != nil { DJTransport(size: 15) } else { Transport(size: 15) }
                if dj.url != nil { DJTimeline() } else { Scrubber(clock: player.clock) }
            }
            .frame(maxWidth: 1100)
            .disabled(player.current == nil && dj.url == nil)
            .layoutPriority(1)
            Spacer(minLength: 0)

            // Estos dos, siempre: si se apagan con la barra, el panel del ecualizador se queda apagado aunque luego suene algo.
            DJButton().layoutPriority(1)
            EqualizerButton().layoutPriority(1)
            // Si la ventana es estrecha, el volumen se encoge antes que nada; si es muy ancha, crece un poco.
            VolumeSlider().frame(minWidth: 80, idealWidth: 120, maxWidth: 160).layoutPriority(1)
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
        // Sin caja: la onda llega de lado a lado.
        .background { SoundWave().padding(.vertical, -11) }
    }
}

struct Transport: View {
    let size: CGFloat
    @EnvironmentObject private var player: Player
    var body: some View {
        HStack(spacing: size * 0.6) {
            IconButton(symbol: "shuffle", label: "Aleatorio", size: size * 0.85, active: player.shuffled) { player.toggleShuffle() }
            IconButton(symbol: "backward.fill", label: "Anterior", size: size) { player.previous() }
            PlayButton(size: size)
            IconButton(symbol: "forward.fill", label: "Siguiente", size: size) { player.next() }
            IconButton(symbol: player.repeatMode == .one ? "repeat.1" : "repeat", label: "Repetir", size: size * 0.85,
                       active: player.repeatMode != .off) { player.cycleRepeat() }
        }
    }
}

/// El botón principal: azul, redondo y con un poco de luz.
struct PlayButton: View {
    let size: CGFloat
    @EnvironmentObject private var player: Player
    @State private var hover = false
    var body: some View {
        let label = player.playing ? "Pausar" : "Reproducir"
        Button { player.toggle() } label: {
            Image(systemName: player.playing ? "pause.fill" : "play.fill")
                .font(.system(size: size * 1.05, weight: .bold)).foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size * 2.4, height: size * 2.4)
                .background(Theme.gradient, in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1) }
                .shadow(color: Theme.blue.opacity(hover ? 0.8 : 0.45), radius: hover ? 12 : 7, y: 2)
                .scaleEffect(hover ? 1.07 : 1)
                .animation(.snappy(duration: 0.18), value: hover)
                .contentShape(Circle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .help(label).accessibilityLabel(label)
    }
}

struct Scrubber: View {
    @ObservedObject var clock: PlaybackClock
    @EnvironmentObject private var player: Player
    @State private var dragging: Double?
    @State private var hover = false

    var body: some View {
        let length = max(clock.duration, 0.1)
        let now = dragging ?? min(clock.time, length)
        HStack(spacing: 8) {
            Text(clockText(now)).frame(width: 46, alignment: .trailing)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.14))
                    Capsule().fill(Theme.gradient).frame(width: g.size.width * now / length)
                }
                .frame(height: dragging == nil && !hover ? 4 : 7)
                .overlay(alignment: .leading) {
                    Circle().fill(.white).frame(width: 13, height: 13).shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                        .offset(x: g.size.width * now / length - 6.5).opacity(hover || dragging != nil ? 1 : 0)
                }
                .animation(.snappy(duration: 0.15), value: hover)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { dragging = min(max($0.location.x / g.size.width, 0), 1) * length }
                    .onEnded { _ in if let d = dragging { player.seek(to: d) }; dragging = nil })
            }
            .frame(height: 14)
            Text("-" + clockText(length - now)).frame(width: 46, alignment: .leading)
        }
        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Posición")
        .accessibilityValue("\(clockText(now)) de \(clockText(length))")
        .accessibilityAdjustableAction { player.seek(to: min(max(clock.time + ($0 == .increment ? 10 : -10), 0), length)) }
    }
}

struct VolumeSlider: View {
    @EnvironmentObject private var player: Player
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: player.volume == 0 ? "speaker.slash.fill" : "speaker.fill").foregroundStyle(.secondary)
            Slider(value: Binding(get: { Double(player.volume) }, set: { player.volume = Float($0) }))
                .controlSize(.mini).accessibilityLabel("Volumen")
        }
        .font(.caption)
    }
}

/// Lo que suena, ocupando la ventana: carátula o vídeo, y lo que viene después.
/// Doble clic en la imagen pasa a pantalla completa; ahí los controles se esconden solos al dejar quieto el ratón.
struct NowPlaying: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: Player
    @State private var queueOpen = false
    @State private var idle = false
    @State private var hiding: Task<Void, Never>?

    private var cinema: Bool { model.fullScreen && player.current?.kind == .video }
    private var hidden: Bool { cinema && idle && player.playing }

    var body: some View {
        let track = player.current
        ZStack {
            Backdrop(cover: 0.7)
            WindowBar()
            if cinema { Color.black.ignoresSafeArea() }
            // Las medidas crecen con la ventana: en un portátil quedan como siempre; en una panorámica no sobra hueco.
            GeometryReader { g in let s = Sizes(g.size.width, full: model.fullScreen)
            HStack(spacing: 24) {
                ZStack(alignment: .bottom) {
                    VStack(spacing: 18) {
                        picture(track, side: s.art)
                        if !cinema { titles(track, s); controls(s).background { SoundWave().padding(.horizontal, -400).padding(.vertical, -20) } }
                    }
                    if cinema {
                        VStack(spacing: 10) { titles(track, s); controls(s) }.padding(.bottom, 30).opacity(hidden ? 0 : 1)
                    }
                }
                .frame(maxWidth: .infinity)
                if queueOpen, !hidden { queue(s).frame(width: s.queue).transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
            .padding(cinema ? 0 : s.margin).padding(.top, cinema ? 0 : 26)
            .animation(.spring(duration: 0.35), value: queueOpen)
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 8) {
                IconButton(symbol: "pencil", label: "Editar") { if let track { model.sheet = .edit(track) } }.glass(16)
                IconButton(symbol: model.fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           label: model.fullScreen ? "Salir de pantalla completa" : "Pantalla completa") { model.toggleFullScreen() }.glass(16)
                IconButton(symbol: "chevron.down", label: "Cerrar") {
                    if cinema { model.toggleFullScreen() } else { model.nowPlayingOpen = false }
                }
                .keyboardShortcut(.cancelAction).glass(16)
            }
            .padding(14).opacity(hidden ? 0 : 1)
        }
        .ignoresSafeArea(edges: cinema ? .all : .top)
        .animation(.easeInOut(duration: 0.25), value: hidden)
        .onContinuousHover { _ in stayVisible() }
        .onChange(of: model.fullScreen) { _, _ in stayVisible() }
        .onDisappear { hiding?.cancel() }
    }

    private func stayVisible() {
        if idle { idle = false }
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            idle = true
            if hidden { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    /// Lo que cambia con el ancho. Hasta ~1300 puntos, lo de siempre; a partir de ahí crece hasta un tope.
    private struct Sizes {
        let art, controls, queue, margin: CGFloat
        let big: Bool
        init(_ w: CGFloat, full: Bool) {
            art = full ? min(max(620, w * 0.4), 1100) : min(max(420, w * 0.34), 900)
            controls = min(max(640, w * 0.4), 1000)
            queue = min(max(260, w * 0.18), 440)
            margin = w > 1800 ? 40 : 24
            big = w > 1800
        }
    }

    @ViewBuilder
    private func picture(_ track: Track?, side: CGFloat) -> some View {
        if track?.kind == .video {
            VideoSurface(player: player.av).clipShape(RoundedRectangle(cornerRadius: cinema ? 0 : 18, style: .continuous))
                .shadow(color: .black.opacity(cinema ? 0 : 0.35), radius: 24, y: 10)
                .overlay { Color.clear.contentShape(Rectangle()).onTapGesture(count: 2) { model.toggleFullScreen() } }
        } else {
            Artwork(track: track, pixels: 1200, radius: 20).aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: side, maxHeight: side).shadow(color: .black.opacity(0.35), radius: 24, y: 10)
                .contentShape(Rectangle()).onTapGesture(count: 2) { model.toggleFullScreen() }
                .frame(maxHeight: .infinity)
        }
    }

    private func titles(_ track: Track?, _ s: Sizes) -> some View {
        VStack(spacing: 4) {
            Text(track?.title ?? "").font(s.big ? .largeTitle.bold() : .title2.bold()).lineLimit(2).multilineTextAlignment(.center)
            Text(track?.artist ?? "")
                .font(s.big ? .title2 : .title3).foregroundStyle(.secondary).lineLimit(1)
        }
        .foregroundStyle(cinema ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .shadow(color: .black.opacity(cinema ? 0.8 : 0), radius: 6)
    }

    private func controls(_ s: Sizes) -> some View {
        VStack(spacing: 8) {
            Scrubber(clock: player.clock)
            ZStack {
                Transport(size: s.big ? 24 : 20)
                HStack {
                    VolumeSlider().frame(width: s.big ? 160 : 110)
                    Spacer()
                    IconButton(symbol: "list.bullet", label: "A continuación", active: queueOpen) { queueOpen.toggle() }
                }
            }
        }
        .padding(16).frame(maxWidth: s.controls)
        .background { if cinema { Color.clear.glass(22) } }
    }

    private func queue(_ s: Sizes) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("A continuación").font(s.big ? .title3.bold() : .headline).padding([.top, .horizontal], 14)
            if player.upNext.isEmpty {
                Text("No hay nada más en la cola.").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 14)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    // Una misma canción puede estar dos veces en la cola, así que se cuenta por posición.
                    ForEach(Array(player.upNext.prefix(100).enumerated()), id: \.offset) { _, t in
                        HStack(spacing: 10) {
                            Artwork(track: t, pixels: 120, radius: 6).frame(width: s.big ? 46 : 36, height: s.big ? 46 : 36)
                            VStack(alignment: .leading) {
                                Text(t.title).lineLimit(1)
                                Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glass(22)
    }
}

private struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .none
        v.allowsPictureInPicturePlayback = true
        return v
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { if view.player !== player { view.player = player } }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}
