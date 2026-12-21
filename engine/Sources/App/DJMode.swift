import Combine
import MediaPlayer
import SwiftUI

/// El modo DJ de una lista: la analiza, la ordena y la mezcla sola (ver ../DJKit).
/// Uno para toda la app. Si suena el reproductor normal, el DJ se para: nunca suenan los dos.
@MainActor
final class DJMode: ObservableObject {
    static let shared = DJMode()

    @Published private(set) var session: DJSession?
    @Published private(set) var listName = ""
    private var titles: [URL: String] = [:]
    private var byURL: [URL: Track] = [:]
    private var watching: AnyCancellable?
    private var relay: AnyCancellable?
    private var feeding: AnyCancellable?
    private var changes: AnyCancellable?
    private weak var player: Player?
    private var sleeping: NSObjectProtocol?
    private var volumeLink: AnyCancellable?
    /// Tras una mezcla, unos segundos: «Ahora: …».
    @Published private(set) var flash: TrackAnalysis?
    private var flashTask: Task<Void, Never>?

    /// Lo poco que necesita la onda de detrás del reproductor: qué suena en el DJ y si suena.
    /// Aparte del resto para que la onda no se redibuje con cada avance del reloj del DJ.
    final class Wave: ObservableObject {
        @Published fileprivate(set) var url: URL?
        @Published fileprivate(set) var playing = false
    }
    let wave = Wave()

    /// Segundo de la canción que suena en el DJ (para la onda).
    var time: Double? { session?.engine.currentTime }

    var active: Bool { session != nil }

    /// Lo que se va a pinchar mientras se elige el ambiente (la hoja «¿Qué te apetece?»).
    struct Request: Identifiable {
        let id = UUID()
        let name: String
        let tracks: [Track]
        let player: Player
        /// Todo lo que se puede elegir para mezclar, con lo propuesto incluido.
        var choices: [Choice] = []
    }
    struct Choice: Hashable {
        let name: String
        let symbol: String
        let tracks: [Track]
        var songs: Int { tracks.filter { $0.kind == .music }.count }
    }
    @Published var asking: Request?

    /// Lo último que se eligió, para tenerlo ya marcado la próxima vez.
    nonisolated static var lastStyle: DJStyle {
        get { UserDefaults.standard.data(forKey: "estiloDJ").flatMap { try? JSONDecoder().decode(DJStyle.self, from: $0) } ?? .preset(.mixed) }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "estiloDJ") }
    }

    /// Antes de empezar, se pregunta qué apetece.
    func request(_ name: String, tracks: [Track], player: Player, choices: [Choice] = []) {
        guard tracks.contains(where: { $0.kind == .music }) || choices.contains(where: { $0.songs > 0 }) else { return }
        asking = Request(name: name, tracks: tracks, player: player, choices: choices)
    }

    func begin(_ r: Request, choice: Choice? = nil, style: DJStyle) {
        Self.lastStyle = style
        asking = nil
        start(choice?.name ?? r.name, tracks: choice?.tracks ?? r.tracks, player: r.player, style: style)
    }

    nonisolated static var cacheFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("AlvidiPlay/DJCache", isDirectory: true)
    }

    func start(_ name: String, tracks: [Track], player: Player, style: DJStyle = DJMode.lastStyle) {
        let music = tracks.filter { $0.kind == .music }
        guard !music.isEmpty else { return }
        player.pause()
        stop()
        try? FileManager.default.createDirectory(at: Self.cacheFolder, withIntermediateDirectories: true)
        let session = DJSession(cacheDirectory: Self.cacheFolder)
        titles = Dictionary(music.map { ($0.url.standardizedFileURL, $0.title) }, uniquingKeysWith: { a, _ in a })
        byURL = Dictionary(music.map { ($0.url.standardizedFileURL, $0) }, uniquingKeysWith: { a, _ in a })
        listName = name
        relay = session.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // Si el usuario pone una canción normal, el DJ se calla.
        watching = player.$playing.dropFirst().filter { $0 }.sink { [weak self] _ in self?.stop() }
        // El espacio, las teclas de música, Control Center y los botones del reproductor mandan en el DJ.
        self.player = player
        player.takeover = { [weak self] command in
            MainActor.assumeIsolated { self?.handle(command) ?? false }
        }
        // El volumen de la barra también manda en el DJ.
        volumeLink = player.$volume.removeDuplicates().sink { [weak session] v in session?.engine.setVolume(v) }
        // Las teclas de música son del DJ aunque antes las tuviera YouTube Music.
        player.reclaimMediaKeys()
        // Si el Mac se duerme, el DJ se queda en pausa justo donde iba.
        sleeping = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let e = self?.session?.engine, e.isPlaying { e.pause() } }
        }
        feeding = session.engine.$nowPlaying.map { $0?.fileURL }.removeDuplicates()
            .combineLatest(session.engine.$isPlaying.removeDuplicates())
            .sink { [weak self] url, playing in
                guard let wave = self?.wave else { return }
                if wave.url != url { wave.url = url }
                if wave.playing != playing { wave.playing = playing }
                // @Published avisa antes de cambiar el valor: se publica en cuanto ya está puesto.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.publishNowPlaying() } }
            }
        changes = session.engine.trackChanged.filter { $0.reason == .mixed || $0.reason == .skipped }
            .receive(on: RunLoop.main)
            .sink { [weak self] change in self?.show(change.track) }
        self.session = session
        // Aleatorio: cada vez otro orden, pero siempre enlazando por ritmo y tono.
        session.start(with: music.map(\.url), options: .init(shuffleSeed: UInt64.random(in: 1...UInt64.max)), style: style)
    }

    /// El botón de la barra: entra con lo que suena (o con toda la música) y, si ya está, sale.
    func toggle(player: Player, library: Library, screen: AppModel.Screen, plays: [String: Listening.Plays] = [:]) {
        if active { stop(); return }
        // Sin preguntar: pincha ya lo que estás mirando, con el ánimo de la última vez.
        let (name, tracks) = Self.source(player: player, library: library, screen: screen, listening: plays)
        start(name, tracks: tracks, player: player)
    }

    /// Los ajustes (ánimo, efectos, fundido y otra lista), con clic derecho en el plato o desde la barra del DJ.
    func settings(player: Player, library: Library, screen: AppModel.Screen, plays: [String: Listening.Plays] = [:]) {
        let choices = Self.choices(player: player, library: library, listening: plays)
        if active, let now = choices.first(where: { $0.name == listName }) {
            request(now.name, tracks: now.tracks, player: player, choices: choices)
        } else {
            let (name, tracks) = Self.source(player: player, library: library, screen: screen, listening: plays)
            request(name, tracks: tracks, player: player, choices: choices)
        }
    }

    /// Cambiar el ánimo con el DJ en marcha vale desde la próxima mezcla; otra lista empieza de nuevo.
    func apply(_ r: Request, choice: Choice, style: DJStyle) {
        Self.lastStyle = style
        asking = nil
        if let session, choice.name == listName {
            session.engine.style = style
        } else {
            start(choice.name, tracks: choice.tracks, player: r.player, style: style)
        }
    }

    /// YouTube Music se ha puesto a sonar: el DJ espera en pausa.
    func pauseForOther() {
        if let e = session?.engine, e.isPlaying { e.pause(); publishNowPlaying() }
    }

    /// Las listas que se pueden mezclar: lo que suena, las tuyas, las automáticas y toda la música.
    static func choices(player: Player, library: Library, listening: [String: Listening.Plays]) -> [Choice] {
        var all: [Choice] = []
        let queue = player.queue.filter { $0.kind == .music }
        if !queue.isEmpty { all.append(Choice(name: "Lo que suena", symbol: "play.circle", tracks: queue)) }
        for list in library.playlists {
            all.append(Choice(name: list.name, symbol: "music.note.list", tracks: library.tracks(in: list)))
        }
        for list in Taste.Smart.allCases {
            all.append(Choice(name: list.rawValue, symbol: list.symbol, tracks: Taste.smart(list, library.tracks, listening)))
        }
        all.append(Choice(name: "Toda la música", symbol: "music.note", tracks: library.music))
        return all.filter { $0.songs > 0 }
    }

    /// Qué mezcla el DJ: la lista que tienes abierta; si no hay ninguna, lo que suena; si no, toda la música.
    static func source(player: Player, library: Library, screen: AppModel.Screen,
                       listening: [String: Listening.Plays]) -> (String, [Track]) {
        switch screen {
        case .playlist(let id):
            if let list = library.playlists.first(where: { $0.id == id }) {
                let songs = library.tracks(in: list).filter { $0.kind == .music }
                if !songs.isEmpty { return (list.name, songs) }
            }
        case .smart(let list):
            let songs = Taste.smart(list, library.tracks, listening).filter { $0.kind == .music }
            if !songs.isEmpty { return (list.rawValue, songs) }
        case .music:
            if !library.music.isEmpty { return ("Toda la música", library.music) }
        default: break
        }
        let queue = player.queue.filter { $0.kind == .music }
        if !queue.isEmpty { return ("Lo que suena", queue) }
        return ("Toda la música", library.music)
    }

    /// Dónde va el pulso: 0 justo en el golpe, hasta 1 antes del siguiente. nil si no hay ritmo.
    func beatPhase() -> Double? {
        guard let session, case .playing = session.phase, session.engine.isPlaying,
              let now = session.engine.nowPlaying, now.bpm > 0 else { return nil }
        let beats = (session.engine.currentTime - now.firstBeat) / now.beatLength
        return beats - beats.rounded(.down)
    }

    /// Una orden del reproductor mientras está el DJ. Nunca deja que el reproductor normal le corte.
    private func handle(_ command: Player.Command) -> Bool {
        guard let session, session.phase != .finished else { return false }   // acabada: vuelve el reproductor normal
        let engine = session.engine
        switch command {
        case .toggle: togglePause()
        case .play: if !engine.isPlaying { player?.reclaimMediaKeys(); engine.play() }
        case .pause: if engine.isPlaying { engine.pause() }
        case .next: engine.skipToNext()
        case .previous: if engine.currentIndex > 0 { engine.skip(to: engine.currentIndex - 1) }
        case .seek: break   // el DJ lleva el tiempo: saltar dentro de una canción rompería la mezcla
        }
        publishNowPlaying()
        return true
    }

    func stop() {
        player?.takeover = nil
        player = nil
        volumeLink = nil
        if let sleeping { NSWorkspace.shared.notificationCenter.removeObserver(sleeping); self.sleeping = nil }
        if session != nil {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
        session?.stop()
        session = nil
        watching = nil
        relay = nil
        feeding = nil
        changes = nil
        flashTask?.cancel()
        flash = nil
        wave.url = nil
        wave.playing = false
    }

    func skip() { session?.engine.skipToNext() }

    /// Lo que sale en Control Center y en las teclas de música: la canción del DJ.
    private func publishNowPlaying(playing: Bool? = nil) {
        guard let engine = session?.engine, let now = engine.nowPlaying else { return }
        let playing = playing ?? engine.isPlaying
        let center = MPNowPlayingInfoCenter.default()
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: title(now),
            MPMediaItemPropertyArtist: "Modo DJ · " + (byURL[now.fileURL.standardizedFileURL]?.artist ?? listName),
            MPMediaItemPropertyPlaybackDuration: now.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: engine.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
    }

    private func show(_ track: TrackAnalysis) {
        flashTask?.cancel()
        flash = track
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.flash = nil }
        }
    }

    /// La canción de la biblioteca que suena en el DJ (para la carátula y el artista).
    var currentTrack: Track? { current.flatMap { byURL[$0.fileURL.standardizedFileURL] } }

    var playing: Bool { session?.engine.isPlaying ?? false }
    func togglePause() {
        guard let engine = session?.engine else { return }
        if engine.isPlaying { engine.pause() } else { player?.reclaimMediaKeys(); engine.play() }
        publishNowPlaying()
    }

    var mix: DJMixStatus { session?.engine.mix ?? DJMixStatus() }
    func track(_ index: Int?) -> TrackAnalysis? {
        guard let index, let set = session?.set, set.tracks.indices.contains(index) else { return nil }
        return set.tracks[index]
    }

    func title(_ a: TrackAnalysis?) -> String {
        guard let a else { return "" }
        return titles[a.fileURL.standardizedFileURL] ?? a.fileURL.deletingPathExtension().lastPathComponent
    }

    var phaseText: String {
        guard let session else { return "" }
        switch session.phase {
        case .idle: return "Preparando…"
        case .analyzing(let done, let total): return "Analizando \(done) de \(total)"
        case .playing: return session.engine.isTransitioning ? "Mezclando" : "Sonando"
        case .finished: return "Se acabó la lista"
        case .failed(let why): return why
        }
    }

    var current: TrackAnalysis? { session?.engine.nowPlaying }
    var next: TrackAnalysis? {
        guard let session, let set = session.set else { return nil }
        let i = session.engine.currentIndex + 1
        return set.tracks.indices.contains(i) ? set.tracks[i] : nil
    }

    func details(_ a: TrackAnalysis?) -> String {
        guard let a else { return "" }
        var parts: [String] = []
        if a.bpm > 0 { parts.append(String(format: "%.0f BPM", a.bpm)) }
        if let key = a.key { parts.append(key.description) }
        return parts.joined(separator: " · ")
    }
}

/// Barra del DJ, al estilo de la mezcla automática de Apple Music: qué viene y cuándo,
/// la mezcla en marcha con su avance, y quién ha entrado al acabar.
struct DJBar: View {
    @ObservedObject var dj = DJMode.shared
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var listening: Listening

    var body: some View {
        if dj.active {
            HStack(spacing: 12) {
                Image(systemName: "opticaldisc.fill").font(.system(size: 22)).foregroundStyle(Theme.gradient)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Modo DJ · \(dj.listName) · \(dj.phaseText)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    main
                }
                .animation(.easeInOut(duration: 0.35), value: dj.flash)
                Spacer(minLength: 8)
                IconButton(symbol: "slider.horizontal.3", label: "Ajustes del DJ") {
                    dj.settings(player: player, library: library, screen: model.screen, plays: listening.plays)
                }
                IconButton(symbol: "forward.fill", label: "Mezclar ya con la siguiente") { dj.skip() }
                IconButton(symbol: "xmark", label: "Salir del modo DJ") { dj.stop() }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .glass(16)
            .padding(.horizontal, 14)
        }
    }

    @ViewBuilder private var main: some View {
        let mix = dj.mix
        if let p = mix.progress, let incoming = dj.track(mix.nextIndex) {
            // Mezclando: los dos títulos se funden mientras avanza la barra.
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.merge").foregroundStyle(Theme.blue)
                Text("Mezclando con").foregroundStyle(.secondary)
                ZStack(alignment: .leading) {
                    Text(dj.title(dj.track(mix.fromIndex))).opacity(1 - p)
                    Text(dj.title(incoming)).opacity(p)
                }
                .font(.headline).lineLimit(1)
            }
            ProgressView(value: p).progressViewStyle(.linear).tint(Theme.blue).frame(maxWidth: 260)
        } else if let flash = dj.flash {
            HStack(spacing: 6) {
                Text("Ahora:").foregroundStyle(.secondary)
                Text(dj.title(flash)).font(.headline).lineLimit(1)
                Text(dj.details(flash)).font(.caption.monospacedDigit()).foregroundStyle(Theme.blue)
            }
            .transition(.opacity)
        } else {
            if let now = dj.current {
                HStack(spacing: 6) {
                    Text(dj.title(now)).font(.headline).lineLimit(1)
                    Text(dj.details(now)).font(.caption.monospacedDigit()).foregroundStyle(Theme.blue)
                }
            }
            if let next = dj.track(mix.nextIndex) {
                HStack(spacing: 4) {
                    Text("Siguiente: \(dj.title(next))").lineLimit(1)
                    if let t = mix.secondsToMix {
                        Text("· mezcla en \(clockText(t.rounded(.up)))").monospacedDigit().foregroundStyle(t <= 10 ? Theme.blue : .secondary)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// La línea de tiempo del reproductor en modo DJ: avanza con la canción del DJ y lleva una marca
/// donde empezará la próxima mezcla, para verla venir.
struct DJTimeline: View {
    @ObservedObject var dj = DJMode.shared

    var body: some View {
        let length = max(dj.current?.duration ?? 0, 0.1)
        let now = min(dj.time ?? 0, length)
        let mark = dj.mix.mixStartsAt.map { min(max($0 / length, 0), 1) }
        HStack(spacing: 8) {
            Text(clockText(now)).frame(width: 46, alignment: .trailing)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.14))
                    Capsule().fill(Theme.gradient).frame(width: g.size.width * now / length)
                    if let mark {
                        // Desde la marca hasta el final: el tramo de la mezcla.
                        Capsule().fill(Theme.sky.opacity(0.35)).frame(width: max(4, g.size.width * (1 - mark)))
                            .offset(x: g.size.width * mark)
                        Capsule().fill(.white).frame(width: 3, height: 10).shadow(color: Theme.blue, radius: 3)
                            .offset(x: g.size.width * mark - 1.5)
                    }
                }
                .frame(height: 4)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 14)
            Text("-" + clockText(length - now)).frame(width: 46, alignment: .leading)
        }
        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        .help(dj.mix.mixStartsAt.map { "La mezcla con la siguiente empieza en el \(clockText($0))" } ?? "Modo DJ")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Posición en el modo DJ")
        .accessibilityValue("\(clockText(now)) de \(clockText(length))")
    }
}

/// El plato del DJ, al lado del ecualizador. Mientras mezcla, late al ritmo de la canción.
struct DJButton: View {
    @ObservedObject var dj = DJMode.shared
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var listening: Listening

    var body: some View {
        Button { dj.toggle(player: player, library: library, screen: model.screen, plays: listening.plays) } label: {
            TimelineView(.animation(paused: !dj.active)) { _ in
                let phase = dj.beatPhase()
                // Golpe y caída rápida en cada beat; sin ritmo todavía (analizando), un latido suave.
                let pulse = phase.map { exp(-$0 * 6) } ?? (dj.active ? 0.5 + 0.5 * sin(Date().timeIntervalSinceReferenceDate * 3) : 0)
                ZStack {
                    if dj.active {
                        Circle().fill(Theme.blue.opacity(0.25 * pulse)).frame(width: 26, height: 26).scaleEffect(1 + 0.35 * pulse)
                    }
                    Image(systemName: "opticaldisc.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(dj.active ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(.primary))
                        .scaleEffect(1 + 0.12 * pulse)
                }
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(!dj.active && library.music.isEmpty)
        .help(dj.active ? "Salir del modo DJ (clic derecho: ajustes)" : "Modo DJ: mezcla ya la lista que estás mirando. Clic derecho: ánimo y efectos")
        .contextMenu {
            Button("Ajustes del DJ…") { dj.settings(player: player, library: library, screen: model.screen, plays: listening.plays) }
            if dj.active { Button("Salir del modo DJ") { dj.stop() } }
        }
        .accessibilityLabel(dj.active ? "Salir del modo DJ" : "Modo DJ")
    }
}

/// Los mandos del reproductor en modo DJ: pausa y «mezclar ya». Los de siempre volverían al reproductor normal.
struct DJTransport: View {
    let size: CGFloat
    @ObservedObject var dj = DJMode.shared
    @State private var hover = false
    var body: some View {
        HStack(spacing: size * 0.6) {
            let label = dj.playing ? "Pausar el DJ" : "Seguir con el DJ"
            Button { dj.togglePause() } label: {
                Image(systemName: dj.playing ? "pause.fill" : "play.fill")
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
            IconButton(symbol: "forward.fill", label: "Mezclar ya con la siguiente", size: size) { dj.skip() }
        }
    }
}

/// Donde cuelga la hoja «¿Qué te apetece?». Va siempre en la ventana, aunque el DJ no esté en marcha.
struct DJSetupHost: View {
    @ObservedObject var dj = DJMode.shared
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .sheet(item: $dj.asking) { r in DJSetupSheet(request: r) }
    }
}

/// Antes de pinchar: el ambiente y los efectos. Viene marcado lo de la última vez; un clic y empieza.
struct DJSetupSheet: View {
    let request: DJMode.Request
    @State private var style = DJMode.lastStyle
    @State private var choice: DJMode.Choice?
    @State private var more = false
    // Los mismos ajustes que usa el reproductor normal al pasar de una canción a otra.
    @AppStorage("fundido") private var fadeOn = false
    @AppStorage("segundosFundido") private var fadeLength = 6.0
    @Environment(\.dismiss) private var dismiss
    private var chosen: DJMode.Choice {
        choice ?? request.choices.first { $0.name == request.name }
            ?? DJMode.Choice(name: request.name, symbol: "music.note.list", tracks: request.tracks)
    }

    private static let moods: [(DJStyle.Mood, String, String, String)] = [
        (.calm, "Tranquilo", "leaf.fill", "Energía pareja y mezclas suaves"),
        (.party, "Fiesta", "sparkles", "Arriba, con todos los efectos"),
        (.rising, "Subiendo", "chart.line.uptrend.xyaxis", "Cada vez con más energía"),
        (.mixed, "Variado", "shuffle", "Sube, llega arriba y baja"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "opticaldisc.fill").font(.system(size: 30)).foregroundStyle(Theme.gradient)
                VStack(alignment: .leading, spacing: 2) {
                    Text("¿Qué te apetece?").font(.title2.bold())
                    // Qué lista mezcla: la que tenías abierta, y se puede cambiar aquí mismo.
                    Menu {
                        ForEach(request.choices, id: \.name) { c in
                            Button { choice = c } label: { Label("\(c.name) · \(c.songs)", systemImage: c.symbol) }
                        }
                    } label: {
                        Text("DJ con: \(chosen.name) · \(chosen.songs) \(chosen.songs == 1 ? "canción" : "canciones")")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .disabled(request.choices.count < 2)
                }
            }
            HStack(spacing: 10) {
                ForEach(Self.moods, id: \.0) { mood, name, symbol, text in
                    let on = style.mood == mood
                    Button { style = .preset(mood) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.gradient))
                            Text(name).font(.headline)
                            Text(text).font(.caption).multilineTextAlignment(.center).foregroundStyle(on ? .white.opacity(0.85) : .secondary)
                        }
                        .padding(.horizontal, 6)
                        .frame(width: 118, height: 104)
                        .background(on ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(.primary.opacity(0.06)), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(on ? .white : .primary)
                        .contentShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Button { withAnimation(.snappy) { more.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(more ? 90 : 0)).font(.callout.weight(.semibold))
                    Text("Más opciones").font(.headline)
                    Spacer()
                }
                .padding(.vertical, 8).padding(.horizontal, 10)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if more {
            VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Efectos").font(.headline)
                Toggle("Mezclas largas, con el cambio de graves marcado", isOn: $style.longMixes)
                Toggle("La que entra, tapada al principio y abriéndose", isOn: $style.filterIn)
                Toggle("La que sale, con eco", isOn: $style.echoOut)
                Toggle("Subida de tensión antes del cambio", isOn: $style.riser)
                Toggle("Cortes al ritmo: entrar de golpe en lo fuerte", isOn: $style.beatCuts)
            }
            .toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Fundido entre canciones").font(.headline)
                    Spacer()
                    if fadeOn {
                        Slider(value: $fadeLength, in: 1...12, step: 1) { Text("Duración del fundido") }.labelsHidden().frame(width: 130)
                        Text("\(Int(fadeLength)) s").monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                    }
                    Toggle("Fundido entre canciones", isOn: $fadeOn).toggleStyle(.switch).labelsHidden()
                }
                Text(fadeOn ? "Sin el DJ, la que acaba se va apagando mientras entra la siguiente."
                            : "Sin el DJ, cada canción termina antes de que empiece la otra.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            }
            .padding(.horizontal, 10)
            }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(DJMode.shared.active && chosen.name == DJMode.shared.listName ? "Aplicar" : "Empezar") {
                    DJMode.shared.apply(request, choice: chosen, style: style)
                }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 540)
    }
}

/// Deja analizadas para el DJ las canciones nuevas, poco a poco y sin molestar: así el modo DJ
/// arranca al momento con cualquier canción que entre en la biblioteca. Empieza un rato después
/// de abrir la app, va de una en una con la prioridad más baja y lo ya analizado no se repite.
@MainActor
final class DJPrep {
    private static var current: DJPrep?
    private let library: Library
    private var watching: AnyCancellable?
    private var task: Task<Void, Never>?
    private nonisolated static let wait: UInt64 = 20_000_000_000   // 20 s tras abrir o tras un cambio

    static func start(library: Library) { current = DJPrep(library: library) }

    private init(library: Library) {
        self.library = library
        watching = library.$tracks.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] tracks in
            MainActor.assumeIsolated { self?.prepare(tracks) }
        }
    }

    private func prepare(_ tracks: [Track]) {
        task?.cancel()
        let urls = tracks.filter { $0.kind == .music && $0.source == .local }.map(\.url)
        guard !urls.isEmpty else { return }
        task = Task.detached(priority: .background) {
            try? await Task.sleep(nanoseconds: Self.wait)
            try? FileManager.default.createDirectory(at: DJMode.cacheFolder, withIntermediateDirectories: true)
            let analyzer = TrackAnalyzer(cacheDirectory: DJMode.cacheFolder)
            for url in urls {
                if Task.isCancelled { return }
                _ = try? await analyzer.analyze(url)   // si ya está en la caché, solo la lee
            }
        }
    }
}
