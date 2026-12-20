import Combine
import SwiftUI

/// El modo DJ de una lista: la analiza, la ordena y la mezcla sola (ver ../DJKit).
/// Uno para toda la app. Si suena el reproductor normal, el DJ se para: nunca suenan los dos.
@MainActor
final class DJMode: ObservableObject {
    static let shared = DJMode()

    @Published private(set) var session: DJSession?
    @Published private(set) var listName = ""
    private var titles: [URL: String] = [:]
    private var watching: AnyCancellable?
    private var relay: AnyCancellable?
    private var feeding: AnyCancellable?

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

    static var cacheFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("AlvidiPlay/DJCache", isDirectory: true)
    }

    func start(_ name: String, tracks: [Track], player: Player) {
        let music = tracks.filter { $0.kind == .music }
        guard !music.isEmpty else { return }
        player.pause()
        stop()
        try? FileManager.default.createDirectory(at: Self.cacheFolder, withIntermediateDirectories: true)
        let session = DJSession(cacheDirectory: Self.cacheFolder)
        titles = Dictionary(music.map { ($0.url.standardizedFileURL, $0.title) }, uniquingKeysWith: { a, _ in a })
        listName = name
        relay = session.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // Si el usuario da al play normal, el DJ se calla.
        watching = player.$playing.dropFirst().filter { $0 }.sink { [weak self] _ in self?.stop() }
        feeding = session.engine.$nowPlaying.map { $0?.fileURL }.removeDuplicates()
            .combineLatest(session.engine.$isPlaying.removeDuplicates())
            .sink { [weak self] url, playing in
                guard let wave = self?.wave else { return }
                if wave.url != url { wave.url = url }
                if wave.playing != playing { wave.playing = playing }
            }
        self.session = session
        // Aleatorio: cada vez otro orden, pero siempre enlazando por ritmo y tono.
        session.start(with: music.map(\.url), options: .init(shuffleSeed: UInt64.random(in: 1...UInt64.max)))
    }

    /// El botón de la barra: entra con lo que suena (o con toda la música) y, si ya está, sale.
    func toggle(player: Player, library: Library) {
        if active { stop(); return }
        let queue = player.queue.filter { $0.kind == .music }
        if !queue.isEmpty { start("Lo que suena", tracks: queue, player: player) }
        else { start("Toda la música", tracks: library.music, player: player) }
    }

    /// Dónde va el pulso: 0 justo en el golpe, hasta 1 antes del siguiente. nil si no hay ritmo.
    func beatPhase() -> Double? {
        guard let session, case .playing = session.phase, session.engine.isPlaying,
              let now = session.engine.nowPlaying, now.bpm > 0 else { return nil }
        let beats = (session.engine.currentTime - now.firstBeat) / now.beatLength
        return beats - beats.rounded(.down)
    }

    func stop() {
        session?.stop()
        session = nil
        watching = nil
        relay = nil
        feeding = nil
        wave.url = nil
        wave.playing = false
    }

    func skip() { session?.engine.skipToNext() }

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

/// Barra compacta del DJ: qué hace, qué suena, qué viene, y saltar o salir.
struct DJBar: View {
    @ObservedObject var dj = DJMode.shared

    var body: some View {
        if dj.active {
            HStack(spacing: 12) {
                Image(systemName: "opticaldisc.fill").font(.system(size: 22)).foregroundStyle(Theme.gradient)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Modo DJ · \(dj.listName) · \(dj.phaseText)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let now = dj.current {
                        HStack(spacing: 6) {
                            Text(dj.title(now)).font(.headline).lineLimit(1)
                            Text(dj.details(now)).font(.caption.monospacedDigit()).foregroundStyle(Theme.blue)
                        }
                    }
                    if let next = dj.next {
                        Text("Después: \(dj.title(next))  \(dj.details(next))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                IconButton(symbol: "forward.fill", label: "Siguiente canción") { dj.skip() }
                IconButton(symbol: "xmark", label: "Salir del modo DJ") { dj.stop() }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .glass(16)
            .padding(.horizontal, 14)
        }
    }
}

/// El plato del DJ, al lado del ecualizador. Mientras mezcla, late al ritmo de la canción.
struct DJButton: View {
    @ObservedObject var dj = DJMode.shared
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library

    var body: some View {
        Button { dj.toggle(player: player, library: library) } label: {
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
        .help(dj.active ? "Salir del modo DJ" : "Modo DJ: mezcla lo que suena (o toda tu música) en orden aleatorio, enlazando por ritmo y tono")
        .accessibilityLabel(dj.active ? "Salir del modo DJ" : "Modo DJ")
    }
}
