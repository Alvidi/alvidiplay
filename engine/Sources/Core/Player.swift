import AVFoundation
import MediaPlayer
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// El tiempo va aparte para que, al avanzar, solo se redibuje la barra de progreso.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
}

@MainActor
final class Player: ObservableObject {
    enum Repeat: Int { case off, all, one }

    let av = AVPlayer()
    let clock = PlaybackClock()

    @Published private(set) var queue: [Track] = []
    @Published private(set) var index = 0
    @Published private(set) var playing = false
    @Published private(set) var shuffled = false
    @Published var repeatMode: Repeat = .off
    @Published var volume: Float = 1 { didSet { setVolume() } }
    /// Cuánto subir o bajar cada canción para que todas suenen igual de fuertes; nil si aún no se sabe.
    var gainFor: (Track) -> Float? = { _ in 1 }
    private(set) var gain: Float = 1

    private var original: [Track] = []
    private var timeObserver: Any?
    private var tokens: [NSObjectProtocol] = []
    private var failures = 0
    private var cover: (key: Track, art: MPMediaItemArtwork)?

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Track] { Array(queue.dropFirst(index + 1)) }

    init(remote: Bool = true) {
        timeObserver = av.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { if t.isNumeric { self?.clock.time = t.seconds } }
        }
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.av.currentItem else { return }
                self.failures = 0
                self.finished()
            }
        })
        tokens.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.av.currentItem else { return }
                self.skipBroken()
            }
        })
        if remote { setUpMediaKeys() }
    }

    // MARK: Órdenes

    func play(_ track: Track, in list: [Track]) {
        original = list
        failures = 0
        if shuffled {
            queue = [track] + list.filter { $0.id != track.id }.shuffled()
            index = 0
        } else {
            queue = list
            index = list.firstIndex { $0.id == track.id } ?? 0
        }
        load(autoplay: true)
    }

    func toggle() {
        guard current != nil else { return }
        playing ? pause() : resume()
    }

    func pause() { av.pause(); playing = false; publishInfo() }
    func resume() {
        guard current != nil else { return }
        if clock.duration > 0, clock.time >= clock.duration - 0.2 { seek(to: 0) }
        av.play(); playing = true; publishInfo()
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count { index += 1; load(autoplay: true) }
        else if repeatMode != .off { index = 0; load(autoplay: true) }
        else { pause(); seek(to: 0) }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if clock.time > 3 || index == 0 { seek(to: 0) } else { index -= 1; load(autoplay: true) }
    }

    func seek(to seconds: Double) {
        clock.time = seconds
        av.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        publishInfo()
    }

    func skip(_ seconds: Double) {
        guard current != nil, clock.duration > 0 else { return }
        seek(to: min(max(clock.time + seconds, 0), max(0, clock.duration - 0.5)))
    }

    func playNext(_ track: Track) {
        guard current != nil else { play(track, in: [track]); return }
        queue.insert(track, at: index + 1)
        original.append(track)
    }

    func toggleShuffle() {
        shuffled.toggle()
        guard let now = current else { return }
        if shuffled {
            queue = Array(queue[...index]) + queue[(index + 1)...].shuffled()
        } else {
            queue = original
            index = original.firstIndex { $0.id == now.id } ?? 0
        }
    }

    func cycleRepeat() { repeatMode = Repeat(rawValue: (repeatMode.rawValue + 1) % 3)! }

    /// Una canción editada cambia de nombre: se actualiza en la cola sin cortar lo que suena.
    func replace(_ id: String, with track: Track) {
        queue = queue.map { $0.id == id ? track : $0 }
        original = original.map { $0.id == id ? track : $0 }
        if current?.id == track.id { publishInfo() }
    }

    /// Quita de la cola lo que ya no está en la biblioteca.
    func forget(_ id: String) {
        let wasCurrent = current?.id == id
        let before = queue[..<min(index, queue.count)].filter { $0.id == id }.count
        queue.removeAll { $0.id == id }
        original.removeAll { $0.id == id }
        index -= before
        guard wasCurrent else { return }
        if queue.isEmpty { stop() } else { index = min(index, queue.count - 1); load(autoplay: playing) }
    }

    func stop() {
        av.replaceCurrentItem(with: nil)
        queue = []; original = []; index = 0; playing = false
        clock.time = 0; clock.duration = 0
        publishInfo()
    }

    // MARK: Por dentro

    private func load(autoplay: Bool) {
        guard let track = current else { return }
        clock.time = 0
        clock.duration = track.duration
        guard FileManager.default.fileExists(atPath: track.url.path) else { skipBroken(); return }
        av.replaceCurrentItem(with: AVPlayerItem(url: track.url))
        gain = 1
        updateGain()
        if autoplay { av.play() }
        playing = autoplay
        publishInfo()
    }

    /// Bajar se hace con el volumen del reproductor; subir por encima del original necesita una mezcla de audio.
    /// En ningún caso se toca el archivo ni se vuelve a comprimir.
    func updateGain() {
        guard let track = current, let item = av.currentItem, let new = gainFor(track) else { return }
        gain = new
        setVolume()
        guard new > 1 || item.audioMix != nil else { return }
        Task {
            guard let sound = try? await item.asset.loadTracks(withMediaType: .audio).first, item === av.currentItem, gain == new else { return }
            item.audioMix = new > 1 ? Loudness.mix(sound, new) : nil
        }
    }

    private func setVolume() { av.volume = volume * min(gain, 1) }

    private func finished() {
        if repeatMode == .one { seek(to: 0); av.play() } else { next() }
    }

    /// Salta un archivo que no se puede abrir, sin dar vueltas para siempre si fallan todos.
    private func skipBroken() {
        failures += 1
        if failures >= queue.count { stop() } else { next() }
    }

    private func setUpMediaKeys() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
            command.addTarget { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self { action(self) } } }
                return .success
            }
        }
        on(c.playCommand) { $0.resume() }
        on(c.pauseCommand) { $0.pause() }
        on(c.togglePlayPauseCommand) { $0.toggle() }
        on(c.nextTrackCommand) { $0.next() }
        on(c.previousTrackCommand) { $0.previous() }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.seek(to: position) } }
            return .success
        }
    }

    private func publishInfo() {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = current else { center.nowPlayingInfo = nil; center.playbackState = .stopped; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyPlaybackDuration: t.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPMediaItemPropertyAlbumTitle: t.album,
            MPNowPlayingInfoPropertyMediaType: (t.kind == .video ? MPNowPlayingInfoMediaType.video : .audio).rawValue,
        ]
        if let cover, cover.key == t { info[MPMediaItemPropertyArtwork] = cover.art } else { loadCover(t) }
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
    }

    /// La carátula del Centro de control llega un poco después, cuando se ha leído del archivo.
    private func loadCover(_ track: Track) {
        Task { [weak self] in
            guard let image = await ArtworkStore.shared.image(for: track, pixels: 480), let self, self.current == track else { return }
            let size = CGSize(width: image.width, height: image.height)
            #if os(macOS)
            let picture = NSImage(cgImage: image, size: size)
            #else
            let picture = UIImage(cgImage: image)
            #endif
            self.cover = (track, MPMediaItemArtwork(boundsSize: size) { @Sendable _ in picture })
            self.publishInfo()
        }
    }
}
