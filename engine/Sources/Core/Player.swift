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

    /// El que suena. Hay dos para poder fundir una canción con la siguiente: al fundir se cambian los papeles.
    @Published private(set) var av = AVPlayer()
    private var spare = AVPlayer()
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
    /// Qué ecualización lleva cada canción; nil con el ecualizador apagado.
    var soundFor: (Track) -> Equalizer.Setting? = { _ in nil }
    private struct Hook {
        weak var item: AVPlayerItem?
        let processor: Equalizer.Processor
        /// El volumen de la canción ya lo pone el ecualizador, antes de su freno de picos; el reproductor no lo repite.
        var leads = false
    }
    private var hooks: [Hook] = []
    var processor: Equalizer.Processor? { av.currentItem.flatMap { item in hooks.first { $0.item === item }?.processor } }
    /// Segundos que se mezclan el final de una canción y el principio de la siguiente; 0, sin fundido.
    var fadeSeconds: () -> Double = { 0 }
    private struct Fade { let started = Date(), seconds: Double, oldLevel: Float }
    private var fade: Fade?
    var fading: Bool { fade != nil }
    /// Cómo de alto suena la que se va (para las pruebas).
    var fadingVolume: Float { spare.volume }

    private var original: [Track] = []
    private var timeObservers: [Any] = []
    private var tokens: [NSObjectProtocol] = []
    private var failures = 0
    private var cover: (key: Track, art: MPMediaItemArtwork)?

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Track] { Array(queue.dropFirst(index + 1)) }

    init(remote: Bool = true) {
        for one in [av, spare] {
            // Son archivos del disco: no hay nada que esperar, y así se puede arrancar a una hora exacta.
            one.automaticallyWaitsToMinimizeStalling = false
            timeObservers.append(one.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self, weak one] t in
                MainActor.assumeIsolated {
                    guard let self, t.isNumeric, one === self.av else { return }
                    self.clock.time = t.seconds
                    self.listen(t.seconds)
                    self.fadeIfNear()
                }
            })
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

    /// Se ha escuchado de verdad: medio minuto, o la mitad si es corta. Saltar por la canción no cuenta.
    var heard: (Track) -> Void = { _ in }
    private var ear: (item: ObjectIdentifier?, last: Double, sum: Double, told: Bool) = (nil, 0, 0, false)
    private func listen(_ t: Double) {
        guard let track = current, let item = av.currentItem.map(ObjectIdentifier.init) else { return }
        // Al repetirla, otra escucha.
        if ear.item != item || (ear.told && t < 1) { ear = (item, t, 0, false) }
        if playing, t > ear.last, t - ear.last < 1 { ear.sum += t - ear.last }
        ear.last = t
        if !ear.told, ear.sum >= min(30, max(track.duration * 0.5, 1)) { ear.told = true; heard(track) }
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

    /// Las órdenes que puede tomar otro (el modo DJ) mientras suena él.
    enum Command { case play, pause, toggle, next, previous, seek }
    /// Si devuelve true, la orden ya la ha atendido otro y este reproductor no hace nada.
    /// Así el espacio, las teclas de música y Control Center pausan el DJ en vez de cortarlo.
    var takeover: ((Command) -> Bool)?

    func toggle() {
        if takeover?(.toggle) == true { return }
        guard current != nil else { return }
        playing ? pause() : resume()
    }

    func pause() {
        if takeover?(.pause) == true { return }
        endFade(); av.pause(); playing = false; publishInfo()
    }
    func resume() {
        if takeover?(.play) == true { return }
        guard current != nil else { return }
        if clock.duration > 0, clock.time >= clock.duration - 0.2 { seek(to: 0) }
        av.play(); playing = true; publishInfo()
    }

    func next() {
        if takeover?(.next) == true { return }
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count { index += 1; load(autoplay: true) }
        else if repeatMode != .off { index = 0; load(autoplay: true) }
        else { pause(); seek(to: 0) }
    }

    func previous() {
        if takeover?(.previous) == true { return }
        guard !queue.isEmpty else { return }
        if clock.time > 3 || index == 0 { seek(to: 0) } else { index -= 1; load(autoplay: true) }
    }

    func seek(to seconds: Double) {
        if takeover?(.seek) == true { return }
        endFade()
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
        endFade()
        av.pause()
        av.replaceCurrentItem(with: nil)
        queue = []; original = []; index = 0; playing = false
        clock.time = 0; clock.duration = 0
        publishInfo()
    }

    // MARK: Por dentro

    private func load(autoplay: Bool) {
        endFade()
        guard let track = current else { return }
        clock.time = 0
        clock.duration = track.duration
        guard FileManager.default.fileExists(atPath: track.url.path) else { skipBroken(); return }
        // Si venía sonando otra, la nueva arrancaría sola antes de tener puesto el ecualizador.
        if soundFor(track) != nil { av.pause() }
        av.replaceCurrentItem(with: AVPlayerItem(url: track.url))
        gain = 1
        playing = autoplay
        start()
        publishInfo()
    }

    /// Bajar se hace con el volumen del reproductor; subir por encima del original necesita una mezcla de audio.
    /// En ningún caso se toca el archivo ni se vuelve a comprimir.
    func updateGain() {
        guard let track = current, let item = av.currentItem else { return }
        let new = gainFor(track) ?? gain
        gain = new
        setVolume()
        // Con el ecualizador enganchado, el volumen de la canción lo pone él: así solo frena los picos que de verdad saturarían.
        if let processor { processor.set(soundFor(track) ?? .init(), boost: Double(new)); return }
        if soundFor(track) != nil { attach(item, sounding: true); return }
        guard new > 1 || item.audioMix != nil else { return }
        Task {
            guard let sound = try? await item.asset.loadTracks(withMediaType: .audio).first, item === av.currentItem, gain == new, processor == nil else { return }
            item.audioMix = new > 1 ? Loudness.mix(sound, new) : nil
        }
    }

    /// Se engancha la primera vez que hace falta y ya se queda: apagado, deja pasar el sonido tal cual.
    private func attach(_ item: AVPlayerItem, sounding: Bool, then: @escaping @MainActor () -> Void = {}) {
        let p = Equalizer.Processor()
        hooks = hooks.filter { $0.item != nil } + [Hook(item: item, processor: p)]
        if let track = current { p.set(soundFor(track) ?? .init(), boost: Double(gain)) }
        Task {
            if let sound = try? await item.asset.loadTracks(withMediaType: .audio).first, let mix = Equalizer.mix(sound, p) {
                item.audioMix = mix
                // Si ya estaba sonando, lo que hay en camino aún no ha pasado por él: mejor un instante flojo que uno fuerte.
                if sounding {
                    var tries = 0
                    while p.frames == 0, item === av.currentItem || item === spare.currentItem {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        guard playing else { continue }
                        tries += 1
                        // A veces macOS no hace caso a la primera si ya estaba sonando: se le vuelve a dar.
                        if tries % 10 == 0, let again = Equalizer.mix(sound, p) { item.audioMix = again }
                    }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                if let i = hooks.firstIndex(where: { $0.item === item }) { hooks[i].leads = true }
            } else { hooks.removeAll { $0.item === item } }
            setVolume()
            then()
        }
    }

    /// Lo que le toca poner al reproductor del volumen de la canción.
    private var level: Float { hooks.first { $0.item === av.currentItem }?.leads == true ? 1 : min(gain, 1) }

    /// Arranca lo que se acaba de cargar. Con ecualizador, espera el instante que tarda en engancharse.
    private func start() {
        guard let track = current, let item = av.currentItem else { return }
        guard soundFor(track) != nil else { updateGain(); if playing { av.play() }; return }
        gain = gainFor(track) ?? 1
        setVolume()
        attach(item, sounding: false) { [weak self] in
            guard let self else { return }
            Task { await self.begin(item) }
        }
    }

    /// Con el ecualizador, macOS tarda unas cuatro décimas en arrancar si se le pide «ya», y nada si se le da una hora exacta.
    private func begin(_ item: AVPlayerItem) async {
        let player = av
        func still() -> Bool { player === av && item === player.currentItem && playing && player.rate == 0 }
        let limit = Date().addingTimeInterval(2)
        while still(), player.status != .readyToPlay || item.status != .readyToPlay, item.status != .failed, Date() < limit { try? await Task.sleep(nanoseconds: 2_000_000) }
        guard still() else { return }
        // Pedir que se prepare sin estar listo, o ya en marcha, cierra la app.
        guard player.status == .readyToPlay, item.status == .readyToPlay else { player.play(); return }
        _ = await player.preroll(atRate: 1)
        guard still() else { return }
        player.setRate(1, time: .invalid, atHostTime: CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(value: 40, timescale: 1000)))
    }

    private func setVolume() {
        guard let fade else { av.volume = volume * level; return }
        // Coseno y seno: la suma de las dos suena igual de fuerte todo el rato, sin bache en medio.
        let x = Float(min(1, Date().timeIntervalSince(fade.started) / fade.seconds)) * .pi / 2
        av.volume = volume * level * sin(x)
        spare.volume = volume * fade.oldLevel * cos(x)
    }

    // MARK: Fundido

    /// Al acercarse el final, arranca la siguiente en el otro reproductor. Solo entre canciones: un vídeo no se mezcla.
    private func fadeIfNear() {
        let wanted = fadeSeconds()
        guard wanted > 0, fade == nil, playing, repeatMode != .one, queue.count > 1, let now = current, now.kind == .music, clock.duration > 0 else { return }
        let following = index + 1 < queue.count ? index + 1 : repeatMode == .all ? 0 : nil
        guard let following else { return }
        let new = queue[following], left = clock.duration - clock.time
        // En las cortas, como mucho un tercio de la canción.
        guard new.kind == .music, left > 0.5, left <= min(wanted, clock.duration / 3, new.duration / 3),
              FileManager.default.fileExists(atPath: new.url.path) else { return }
        failures = 0
        let old = level
        index = following
        swap(&av, &spare)
        av.volume = 0
        av.replaceCurrentItem(with: AVPlayerItem(url: new.url))
        clock.time = 0
        clock.duration = new.duration
        gain = 1
        fade = Fade(seconds: left, oldLevel: old)
        start()
        publishInfo()
        Task { [weak self] in
            while let self, let fade = self.fade {
                self.setVolume()
                if Date().timeIntervalSince(fade.started) >= fade.seconds { self.endFade() }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }
    }

    /// Deja sonando solo la nueva, a su volumen.
    private func endFade() {
        guard fade != nil else { return }
        fade = nil
        spare.pause()
        spare.replaceCurrentItem(with: nil)
        setVolume()
    }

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

    /// Mientras suena YouTube Music, las teclas de música y el «Ahora suena» del Mac son de la página:
    /// si no, «siguiente» iría a este reproductor (o a nada) y el cambio de canción se haría esperar.
    private var yielded = false
    func yieldMediaKeys() {
        guard !playing, !yielded else { return }
        yielded = true
        remoteCommands(on: false)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    /// Recupera las teclas de música y «Ahora suena» (el modo DJ, al empezar o seguir).
    func reclaimMediaKeys() {
        guard yielded else { return }
        yielded = false
        remoteCommands(on: true)
    }
    private func remoteCommands(on: Bool) {
        let c = MPRemoteCommandCenter.shared()
        for command in [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.nextTrackCommand, c.previousTrackCommand, c.changePlaybackPositionCommand] { command.isEnabled = on }
    }

    private func publishInfo() {
        // Vuelve a mandar este reproductor en cuanto suena algo suyo.
        if yielded { guard playing else { return }; yielded = false; remoteCommands(on: true) }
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
