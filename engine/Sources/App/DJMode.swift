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
        self.session = session
        session.start(with: music.map(\.url))
    }

    func stop() {
        session?.stop()
        session = nil
        watching = nil
        relay = nil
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
                Image(systemName: "dial.medium.fill").font(.system(size: 22)).foregroundStyle(Theme.gradient)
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
