import Foundation
import Combine

/// Punto de entrada único para la app: le das las canciones de una lista
/// y se encarga de analizar, ordenar y mezclar. La UI solo observa esto.
@MainActor
public final class DJSession: ObservableObject {

    public enum Phase: Equatable, Sendable {
        case idle
        case analyzing(done: Int, total: Int)
        case playing
        case finished
        case failed(String)
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var set: DJSet?

    public let engine: DJMixEngine
    private let analyzer: TrackAnalyzer
    private let planner = SetPlanner()
    private var startTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    /// - Parameter cacheDirectory: carpeta para guardar los análisis (p. ej. Application Support/AlvidiPlay/DJCache).
    public init(cacheDirectory: URL) {
        self.analyzer = TrackAnalyzer(cacheDirectory: cacheDirectory)
        self.engine = DJMixEngine()
        engine.setFinished
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.phase = .finished }
            .store(in: &cancellables)
        // Reenvía los cambios del motor para que la UI se refresque.
        engine.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// Arranca el modo DJ con los archivos de una lista.
    /// - Parameter style: el ambiente y los efectos elegidos; cambian el orden y cómo se mezcla.
    public func start(with urls: [URL], options: SetPlanner.Options = .init(), style: DJStyle? = nil) {
        var options = options
        if let style {
            options.energyArc = style.energyArc
            if style.longMixes { options.preferredTransitionBeats = 32 }
            engine.style = style
        }
        stop()
        guard !urls.isEmpty else { phase = .failed("La lista está vacía"); return }
        phase = .analyzing(done: 0, total: urls.count)
        // La caja débil es una constante: así el cierre de progreso (que corre
        // en otro hilo) no captura una variable, cosa que Swift no permite.
        let box = WeakSessionBox(self)
        let onProgress: @Sendable (Int, Int) -> Void = { done, total in
            Task { @MainActor in box.session?.reportProgress(done: done, total: total) }
        }
        startTask = Task { [weak self, analyzer] in
            let analyses = await analyzer.analyzeAll(urls, progress: onProgress)
            guard let self, !Task.isCancelled else { return }
            guard !analyses.isEmpty else {
                self.phase = .failed("No se pudo analizar ninguna canción")
                return
            }
            let planned = self.planner.plan(analyses, options: options)
            self.set = planned
            self.engine.load(planned)
            self.engine.play()
            self.phase = .playing
        }
    }

    private func reportProgress(done: Int, total: Int) {
        guard case .analyzing = phase else { return }
        phase = .analyzing(done: done, total: total)
    }

    public func stop() {
        startTask?.cancel()
        startTask = nil
        engine.stop()
        phase = .idle
    }
}

/// Referencia débil inmutable a la sesión, para pasarla entre hilos.
private final class WeakSessionBox: @unchecked Sendable {
    weak var session: DJSession?
    init(_ session: DJSession) { self.session = session }
}
