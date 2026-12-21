import AVFoundation
import Combine
import Foundation

/// Aviso de cambio de canción (para la UI de "sonando ahora").
public struct DJTrackChange: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case started    // arranque en frío (play, reinicio)
        case mixed      // mitad de una transición mezclada
        case skipped    // el usuario saltó
        case cut        // corte duro (fallo o fin de canción sin mezcla)
    }
    public let index: Int
    public let track: TrackAnalysis
    public let reason: Reason
}

/// Lo que la interfaz necesita para enseñar la mezcla: qué viene, cuánto falta y cómo va.
public struct DJMixStatus: Sendable, Equatable {
    /// Canción que entra en la próxima mezcla (o en la que está en marcha).
    public var nextIndex: Int?
    /// Segundos de reloj (ya contando la velocidad del plato) hasta que empiece la mezcla. nil si ya mezcla o no se sabe.
    public var secondsToMix: TimeInterval?
    /// Segundo de la canción que suena en el que empieza la mezcla (para marcarlo en la línea de tiempo).
    public var mixStartsAt: TimeInterval?
    /// 0…1 mientras mezcla; nil si no.
    public var progress: Double?
    /// Canción que sale durante la mezcla.
    public var fromIndex: Int?
    public init() {}
}

/// Motor de mezcla: reproduce un `DJSet` como una sesión continua con dos platos.
@MainActor
public final class DJMixEngine: ObservableObject {

    // MARK: Estado publicado
    @Published public private(set) var currentIndex: Int = 0
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var currentTime: TimeInterval = 0
    @Published public private(set) var isTransitioning: Bool = false
    @Published public private(set) var nowPlaying: TrackAnalysis?
    @Published public private(set) var volume: Float = 1
    @Published public private(set) var failedIndices: Set<Int> = []
    @Published public private(set) var lastError: String?
    /// Cómo va la próxima mezcla. Cambia como mucho unas 10 veces por segundo.
    @Published public private(set) var mix = DJMixStatus()

    /// Emite cada vez que cambia la canción principal.
    public let trackChanged = PassthroughSubject<DJTrackChange, Never>()
    /// Emite al acabar el set.
    public let setFinished = PassthroughSubject<Void, Never>()
    public var onTrackChange: ((DJTrackChange) -> Void)?
    public var onSetFinished: (() -> Void)?

    public private(set) var djSet: DJSet?
    /// Efectos de las mezclas. Se aplica desde la próxima mezcla.
    public var style = DJStyle()

    // MARK: Ajustes
    let armLead: TimeInterval = 1.5            // cuánto antes de outStart se programa el entrante
    let minLead: TimeInterval = 0.1            // margen mínimo para play(at:)
    let lateTolerance: TimeInterval = 0.25     // más tarde que esto: se re-planifica al siguiente beat
    let quickLead: TimeInterval = 0.25         // margen del mix rápido al saltar
    let quickMixBeats = 8
    let plainCrossfadeSeconds: TimeInterval = 8
    let quickCrossfadeSeconds: TimeInterval = 2.5

    // MARK: Internos
    private enum State { case stopped, playing, paused }

    private struct PendingTransition {
        var deckID: Int
        var index: Int
        var transition: PlannedTransition
        var crossfadeSeconds: TimeInterval
    }

    private struct ActivePlan {
        var id: Int
        var outDeck: Int
        var inDeck: Int
        var inIndex: Int
        var startHost: UInt64
        var source: PendingTransition   // para desarmar si se pausa antes de arrancar
        var swapped = false             // currentIndex ya apunta al entrante
        var mixDone = false             // el saliente ya se ha quitado
    }

    private final class ObserverBox: @unchecked Sendable {
        var token: NSObjectProtocol?
    }

    private let engine = AVAudioEngine()
    private let decks: [Deck]
    private let automator: MixAutomator
    private let observerBox = ObserverBox()
    private var mainDeckID = 0
    private var state: State = .stopped
    private var pending: PendingTransition?
    private var activePlan: ActivePlan?
    private var planCounter = 0
    private var resumePosition: TimeInterval?

    public init() {
        let d = [Deck(id: 0), Deck(id: 1)]
        decks = d
        automator = MixAutomator(decks: d)
        let defaultFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)
        for deck in d {
            engine.attach(deck.player)
            engine.attach(deck.timePitch)
            engine.attach(deck.eq)
            engine.attach(deck.delay)
            engine.attach(deck.mixer)
            connectChain(deck, format: defaultFormat)
            connectOutput(deck)
        }
        engine.mainMixerNode.outputVolume = volume
        engine.prepare()

        automator.setReportHandler { [weak self] report in
            Task { @MainActor [weak self] in self?.handleReport(report) }
        }
        observerBox.token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleConfigurationChange() }
        }
    }

    deinit {
        automator.stop()
        if let token = observerBox.token { NotificationCenter.default.removeObserver(token) }
    }

    // MARK: API pública

    /// Carga un set (para lo que esté sonando).
    public func load(_ set: DJSet) {
        stopInternal()
        for d in decks { d.file = nil; d.trackIndex = nil }
        djSet = set
        failedIndices = []
        lastError = nil
        resumePosition = nil
        currentIndex = 0
        currentTime = 0
        nowPlaying = set.tracks.first
    }

    public func play() {
        guard let set = djSet, !set.tracks.isEmpty else { return }
        switch state {
        case .playing:
            return
        case .paused:
            guard ensureEngineRunning() else { return }
            // Los dos platos siguen a la vez, en el mismo ciclo, justo donde se quedaron.
            for id in pausedDecks { decks[id].player.play() }
            pausedDecks = []
            state = .playing
            isPlaying = true
            automator.start()
        case .stopped:
            let index = min(max(currentIndex, 0), set.tracks.count - 1)
            startTrack(index: index, position: resumePosition, reason: .started)
        }
    }

    public func pause() {
        guard state == .playing else { return }
        // Si el entrante está programado pero aún no ha sonado, se desarma (su host time caducaría).
        if let plan = activePlan, !plan.mixDone, mach_absolute_time() < plan.startHost {
            automator.clearPlan()
            decks[plan.inDeck].stop()
            // El saliente sigue tal cual (sin tocar su rate).
            decks[plan.outDeck].mixer.outputVolume = 1
            decks[plan.outDeck].setLowGain(0)
            activePlan = nil
            pending = plan.source
            isTransitioning = false
        }
        // Se pausan los platos, no el motor: así su reloj se para de verdad y, al seguir,
        // la posición y la mezcla siguen donde iban (con el motor en pausa, el reloj seguía corriendo).
        automator.stop()
        pausedDecks = decks.indices.filter { decks[$0].player.isPlaying }
        for id in pausedDecks { decks[id].player.pause() }
        state = .paused
        isPlaying = false
    }

    public func stop() {
        stopInternal()
        resumePosition = nil
        currentTime = 0
    }

    /// Salta a la siguiente con una mezcla rápida (8 beats) en vez de un corte.
    public func skipToNext() {
        guard let set = djSet else { return }
        if state == .playing, let plan = activePlan, !plan.mixDone {
            // Ya estaba entrando la siguiente: terminar esa mezcla ya.
            finishPlanImmediately()
            return
        }
        let next = currentIndex + 1
        guard next < set.tracks.count else {
            if state == .playing { finishSet() }
            return
        }
        skip(to: next)
    }

    /// Salta a una canción concreta (mezcla rápida si está sonando).
    public func skip(to index: Int) {
        guard let set = djSet, set.tracks.indices.contains(index) else { return }
        switch state {
        case .playing:
            if let plan = activePlan, !plan.mixDone {
                let target = plan.inIndex
                finishPlanImmediately()
                if index == target { return }
            }
            guard index != currentIndex else { return }
            quickMix(to: index)
        case .paused, .stopped:
            stopInternal()
            resumePosition = nil
            currentTime = 0
            setCurrent(index, reason: .skipped)
        }
    }

    /// Volumen general 0...1.
    public func setVolume(_ value: Float) {
        let v = min(max(value, 0), 1)
        volume = v
        engine.mainMixerNode.outputVolume = v
    }

    // MARK: Grafo

    private func connectChain(_ deck: Deck, format: AVAudioFormat?) {
        DeckWiring.connectChain(engine, deck, format)
        deck.format = format
    }

    private func connectOutput(_ deck: Deck) {
        // El mixer del plato convierte del sample rate del archivo al del mezclador principal.
        DeckWiring.connectOutput(engine, deck)
    }

    private func ensureEngineRunning() -> Bool {
        guard !engine.isRunning else { return true }
        do {
            try engine.start()
            return true
        } catch {
            lastError = "No se pudo arrancar el audio: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: Platos

    /// Abre la canción `index` en el plato (el plato queda parado).
    private func open(_ index: Int, on deck: Deck) -> Bool {
        guard let set = djSet, set.tracks.indices.contains(index) else { return false }
        deck.stop()
        if deck.trackIndex == index, deck.file != nil { return true }
        do {
            let file = try AVAudioFile(forReading: set.tracks[index].fileURL)
            let f = file.processingFormat
            if deck.format != f { connectChain(deck, format: f) }
            deck.file = file
            deck.trackIndex = index
            return true
        } catch {
            deck.file = nil
            deck.trackIndex = nil
            return false
        }
    }

    private func schedule(_ deck: Deck, from position: TimeInterval) -> Bool {
        let id = deck.id
        return deck.schedule(from: position) { [weak self] token in
            Task { @MainActor [weak self] in self?.segmentFinished(deckID: id, token: token) }
        }
    }

    private func markFailed(_ index: Int) {
        failedIndices.insert(index)
    }

    private func setCurrent(_ index: Int, reason: DJTrackChange.Reason) {
        guard let set = djSet, set.tracks.indices.contains(index) else { return }
        currentIndex = index
        let track = set.tracks[index]
        nowPlaying = track
        let change = DJTrackChange(index: index, track: track, reason: reason)
        trackChanged.send(change)
        onTrackChange?(change)
    }

    // MARK: Reproducción

    /// Arranque en frío de una canción en el plato principal.
    @discardableResult
    private func startTrack(index: Int, position: TimeInterval?, reason: DJTrackChange.Reason) -> Bool {
        guard let set = djSet else { return false }
        guard ensureEngineRunning() else { return false }
        automator.clearPlan()
        activePlan = nil
        pending = nil
        isTransitioning = false
        for d in decks { d.stop() }
        let deck = decks[mainDeckID]
        var i = index
        var pos = position
        while i < set.tracks.count {
            if open(i, on: deck) {
                let start = pos ?? MixMath.startPosition(index: i, in: set)
                deck.resetForPlayback(volume: 1)
                if schedule(deck, from: start) {
                    deck.player.play()
                    state = .playing
                    isPlaying = true
                    resumePosition = nil
                    currentTime = start
                    automator.start()
                    setCurrent(i, reason: reason)
                    prepareNext()
                    return true
                }
            }
            markFailed(i)
            i += 1
            pos = nil
        }
        finishSet()
        return false
    }

    /// Carga la siguiente canción en el otro plato y deja la transición pendiente.
    private func prepareNext(startingAt start: Int? = nil) {
        pending = nil
        guard let set = djSet, let mainIndex = decks[mainDeckID].trackIndex else { return }
        let other = decks[1 - mainDeckID]
        var j = start ?? mainIndex + 1
        while j < set.tracks.count {
            if open(j, on: other) { break }
            markFailed(j)
            j += 1
        }
        guard j < set.tracks.count else { return }
        let transition: PlannedTransition
        if j == mainIndex + 1, mainIndex < set.transitions.count {
            transition = Self.styled(set.transitions[mainIndex], from: set.tracks[mainIndex], to: set.tracks[j], style: style)
        } else {
            transition = MixMath.fallbackTransition(from: set.tracks[mainIndex], to: set.tracks[j])
        }
        pending = PendingTransition(deckID: other.id, index: j, transition: transition,
                                    crossfadeSeconds: style.longMixes ? 2 * plainCrossfadeSeconds : plainCrossfadeSeconds)
    }

    /// Programa el entrante para que arranque justo cuando el saliente pase por outStart.
    private func arm(_ p: PendingTransition) {
        guard let set = djSet else { return }
        let out = decks[mainDeckID]
        let inc = decks[p.deckID]
        guard let outIndex = out.trackIndex else { return }
        if activePlan != nil {
            // Rampa anterior sin terminar: se congela el rate actual.
            automator.clearPlan()
            activePlan = nil
        }
        // Posición y host time del mismo ciclo de render; si no hay, se reintenta en el siguiente tick.
        guard let anchor = out.renderAnchor() else { return }
        let outTrack = set.tracks[outIndex]
        let inTrack = set.tracks[p.index]
        let outRate = Double(out.timePitch.rate)
        var transition = p.transition
        var wall = MixMath.wallSeconds(from: anchor.position, to: transition.outStart, rate: outRate)
        if wall < -lateTolerance {
            // Nos hemos pasado (seek, hipo del main thread...): al siguiente beat.
            transition.outStart = MixMath.nextBeat(after: anchor.position + 2 * minLead * outRate,
                                                   firstBeat: outTrack.firstBeat,
                                                   beatLength: outTrack.beatLength)
            wall = MixMath.wallSeconds(from: anchor.position, to: transition.outStart, rate: outRate)
        }
        // Cortes al ritmo: dos beats si van al mismo tempo; si no, un fundido de medio segundo.
        let isCut = transition.lengthBeats <= 2
        var params = MixMath.makeParams(transition: transition, outTrack: outTrack, inTrack: inTrack,
                                        outRate: outRate, crossfadeSeconds: isCut ? 0.6 : p.crossfadeSeconds)
        // Efectos elegidos en «¿Qué te apetece?». En los cortes no hay tiempo para filtros.
        params.filterIn = style.filterIn && !isCut
        params.riser = style.riser && !isCut
        params.echo = style.echoOut
        params.echoTime = MixMath.echoTime(bpm: outTrack.bpm)
        if style.longMixes, params.bassSwap, transition.lengthBeats >= 32 {
            params.swapWidth = min(params.swapWidth, 2 / Double(transition.lengthBeats))   // cambio de graves seco
        }
        let start = MixMath.lateStart(wall: wall, minLead: minLead, inStart: params.inStart,
                                      inRate: params.inRate)

        inc.resetForPlayback(volume: 0)
        inc.timePitch.rate = Float(params.inRate)
        if params.bassSwap { inc.setLowGain(MixMath.bassCutDB) }
        if params.filterIn {
            inc.filter.filterType = .lowPass
            inc.filter.frequency = MixMath.filterInHz(0) ?? 350
            inc.filter.bypass = false
        }
        out.clearEffects()
        if params.riser { out.filter.filterType = .highPass; out.filter.frequency = 20; out.filter.bypass = false }
        if params.echo { out.delay.delayTime = params.echoTime; out.delay.wetDryMix = 0; out.delay.bypass = false }
        guard schedule(inc, from: start.inStart) else {
            // No hay audio en ese punto: probamos con la siguiente.
            markFailed(p.index)
            inc.stop()
            prepareNext(startingAt: p.index + 1)
            return
        }
        let host = anchor.hostTime &+ AVAudioTime.hostTime(forSeconds: start.wall)
        inc.player.play(at: AVAudioTime(hostTime: host))

        planCounter += 1
        activePlan = ActivePlan(id: planCounter, outDeck: out.id, inDeck: inc.id, inIndex: p.index,
                                startHost: host, source: p)
        automator.setPlan(AutomationPlan(id: planCounter, outDeck: out.id, inDeck: inc.id,
                                         params: params))
        pending = nil
        isTransitioning = true
    }

    /// Mezcla rápida hacia `target` empezando en el próximo beat.
    private func quickMix(to target: Int) {
        guard let set = djSet else { return }
        let out = decks[mainDeckID]
        guard let outIndex = out.trackIndex else {
            startTrack(index: target, position: nil, reason: .skipped)
            return
        }
        if activePlan != nil {
            automator.clearPlan()
            activePlan = nil
        }
        let other = decks[1 - mainDeckID]
        var j = target
        while j < set.tracks.count {
            if open(j, on: other) { break }
            markFailed(j)
            j += 1
        }
        guard j < set.tracks.count else { return }
        let outTrack = set.tracks[outIndex]
        let inTrack = set.tracks[j]
        let pos = out.position() ?? currentTime
        let outRate = Double(out.timePitch.rate)
        let inStart: TimeInterval
        if j == outIndex + 1, outIndex < set.transitions.count {
            inStart = set.transitions[outIndex].inStart
        } else {
            inStart = inTrack.mixInPoint
        }
        let tempoMatch = MixMath.tempoMatchRate(outBPM: outTrack.bpm, outRate: outRate,
                                                inBPM: inTrack.bpm,
                                                maxDeviation: MixMath.maxTempoDeviation) != nil
        let outStart = MixMath.nextBeat(after: pos + quickLead * outRate,
                                        firstBeat: outTrack.firstBeat,
                                        beatLength: outTrack.beatLength)
        let transition = PlannedTransition(outStart: outStart, inStart: max(0, inStart),
                                           lengthBeats: quickMixBeats, tempoMatch: tempoMatch)
        let p = PendingTransition(deckID: other.id, index: j, transition: transition,
                                  crossfadeSeconds: quickCrossfadeSeconds)
        pending = p
        arm(p)   // si no hay reloj de render todavía, se arma en el siguiente tick
    }

    /// Termina la mezcla en curso de golpe (el entrante pasa a ser el principal).
    private func finishPlanImmediately() {
        guard let plan = activePlan else { return }
        automator.clearPlan()
        activePlan = nil
        isTransitioning = false
        if !plan.mixDone { decks[plan.outDeck].stop() }
        mainDeckID = plan.inDeck
        let inc = decks[plan.inDeck]
        if mach_absolute_time() < plan.startHost {
            // Aún no había sonado: arrancarlo ya.
            inc.stop()
            inc.resetForPlayback(volume: 1)
            guard schedule(inc, from: plan.source.transition.inStart) else {
                markFailed(plan.inIndex)
                startTrack(index: plan.inIndex + 1, position: nil, reason: .cut)
                return
            }
            inc.player.play()
        } else {
            inc.mixer.outputVolume = 1
            inc.setLowGain(0)
            inc.clearEffects()
            // Sin la rampa de después de la mezcla, se quedaría a otro tempo el resto de la canción.
            inc.timePitch.rate = 1
        }
        if !plan.swapped { setCurrent(plan.inIndex, reason: .skipped) }
        prepareNext()
    }

    /// Fin de la mezcla: se quita el saliente y se prepara la siguiente.
    private func completeMix() {
        guard var plan = activePlan, !plan.mixDone else { return }
        automator.markMixDone()
        decks[plan.outDeck].stop()
        decks[plan.inDeck].clearEffects()
        plan.mixDone = true
        if !plan.swapped {
            plan.swapped = true
            mainDeckID = plan.inDeck
            setCurrent(plan.inIndex, reason: .mixed)
        }
        activePlan = plan
        isTransitioning = false
        prepareNext()
    }

    /// Fin de la rampa de tempo: el entrante queda a rate 1 y sin automatización.
    private func finishRamp() {
        guard let plan = activePlan else { return }
        automator.clearPlan()
        let inc = decks[plan.inDeck]
        inc.timePitch.rate = 1
        inc.mixer.outputVolume = 1
        inc.setLowGain(0)
        activePlan = nil
    }

    /// Corte duro al pendiente (el principal se acabó sin poder mezclar).
    private func cut(to p: PendingTransition) {
        automator.clearPlan()
        activePlan = nil
        pending = nil
        isTransitioning = false
        decks[mainDeckID].stop()
        mainDeckID = p.deckID
        let d = decks[p.deckID]
        d.stop()
        d.resetForPlayback(volume: 1)
        guard schedule(d, from: p.transition.inStart) else {
            markFailed(p.index)
            startTrack(index: p.index + 1, position: nil, reason: .cut)
            return
        }
        d.player.play()
        setCurrent(p.index, reason: .cut)
        prepareNext()
    }

    /// La transición planificada, cambiada según el estilo: cortes al ritmo en canciones rápidas y fuertes.
    nonisolated static func styled(_ t: PlannedTransition, from a: TrackAnalysis, to b: TrackAnalysis, style: DJStyle) -> PlannedTransition {
        var t = t
        if style.beatCuts, MixMath.wantsCut(a, b), let drop = MixMath.dropPoint(b) {
            t.inStart = drop
            t.lengthBeats = 2
            return t
        }
        let effects = style.longMixes || style.filterIn || style.riser || style.echoOut
        guard effects else { return t }
        let beat = TransitionPlanner.mixBeatSeconds(a, b)
        // Con efectos, la mezcla tiene que durar lo bastante para oírlos: 16 beats como poco (32 con mezclas largas).
        let least = style.longMixes ? 32 : 16
        if t.lengthBeats < least {
            // Se adelanta el inicio para no comerse el final de la canción.
            t.outStart -= Double(least - t.lengthBeats) * beat
            t.lengthBeats = least
        }
        // Y tiene que pasar mientras la que sale aún suena: si la mezcla cae en el silencio o en el
        // desvanecido propio del final de la canción, lo único que se oye es un fundido.
        if let end = MixMath.audibleEnd(a) {
            let over = t.outStart + Double(t.lengthBeats) * beat - end
            if over > 0 { t.outStart -= (over / beat).rounded(.up) * beat }
        }
        t.outStart = max(0, t.outStart)
        return t
    }

    /// Resume para la interfaz el estado de la mezcla, redondeado a décimas para no publicar de más.
    private func publishMix(_ r: AutomationReport?) {
        var m = DJMixStatus()
        func tenth(_ x: Double) -> Double { (x * 10).rounded() / 10 }
        if let plan = activePlan, !plan.mixDone {
            m.nextIndex = plan.inIndex
            m.fromIndex = decks[plan.outDeck].trackIndex
            if !plan.swapped { m.mixStartsAt = tenth(plan.source.transition.outStart) }
            let now = mach_absolute_time()
            if now < plan.startHost {
                // Armada pero aún no suena el entrante: sigue la cuenta atrás.
                m.secondsToMix = tenth(AVAudioTime.seconds(forHostTime: plan.startHost - now))
            } else {
                let p = (r?.planID == plan.id ? r?.mixProgress : nil) ?? mix.progress ?? 0
                m.progress = (min(max(p, 0), 1) * 50).rounded() / 50
            }
        } else if let p = pending, state == .playing {
            let main = decks[mainDeckID]
            m.nextIndex = p.index
            m.mixStartsAt = tenth(p.transition.outStart)
            if let pos = main.position() {
                let wall = MixMath.wallSeconds(from: pos, to: p.transition.outStart, rate: Double(main.timePitch.rate))
                m.secondsToMix = tenth(max(0, wall))
            }
        }
        if m != mix { mix = m }
    }

    private func finishSet() {
        stopInternal()
        resumePosition = nil
        currentTime = 0
        setFinished.send(())
        onSetFinished?()
    }

    private var pausedDecks: [Int] = []

    private func stopInternal() {
        pausedDecks = []
        automator.stop()
        automator.clearPlan()
        activePlan = nil
        pending = nil
        for d in decks { d.stop() }
        if engine.isRunning { engine.stop() }
        state = .stopped
        isPlaying = false
        isTransitioning = false
        mix = DJMixStatus()
    }

    // MARK: Eventos

    /// Tick del automatizador (~16 Hz, ya en el main actor).
    private func handleReport(_ r: AutomationReport) {
        guard state == .playing else { return }
        if let pos = decks[mainDeckID].position() { currentTime = max(0, pos) }
        defer { publishMix(r) }

        if var plan = activePlan {
            if r.planID == plan.id {
                if !plan.swapped && r.mixProgress >= 0.5 {
                    plan.swapped = true
                    mainDeckID = plan.inDeck
                    activePlan = plan
                    setCurrent(plan.inIndex, reason: .mixed)
                }
                if !plan.mixDone && r.mixProgress >= 1 {
                    completeMix()
                } else if plan.mixDone && r.rampProgress >= 1 {
                    finishRamp()
                }
            }
            // Mientras se mezcla no se arma la siguiente.
            if let current = activePlan, !current.mixDone { return }
        }

        guard let p = pending else { return }
        let main = decks[mainDeckID]
        guard let pos = main.position() else { return }
        let wall = MixMath.wallSeconds(from: pos, to: p.transition.outStart,
                                       rate: Double(main.timePitch.rate))
        if wall <= armLead { arm(p) }
    }

    /// Un segmento terminó de sonar (o se paró).
    private func segmentFinished(deckID: Int, token: Int) {
        guard state == .playing, decks[deckID].token == token else { return }
        if let plan = activePlan, plan.outDeck == deckID, !plan.mixDone {
            // El saliente se quedó sin audio antes de acabar la mezcla.
            completeMix()
            return
        }
        guard deckID == mainDeckID else { return }
        // El principal se acabó sin mezcla: corte a la siguiente o fin del set.
        if let plan = activePlan {
            automator.clearPlan()
            if !plan.mixDone { decks[plan.outDeck].stop() }
            activePlan = nil
            isTransitioning = false
        }
        if pending == nil { prepareNext() }
        if let p = pending {
            cut(to: p)
        } else {
            finishSet()
        }
    }

    /// Cambio de dispositivo/formato: se reconstruye y se sigue donde íbamos.
    private func handleConfigurationChange() {
        guard djSet != nil else { return }
        let wasState = state
        let index = currentIndex
        let pos = currentTime
        automator.stop()
        automator.clearPlan()
        activePlan = nil
        pending = nil
        isTransitioning = false
        for d in decks { d.stop() }
        if engine.isRunning { engine.stop() }
        let hw = engine.outputNode.outputFormat(forBus: 0)
        engine.connect(engine.mainMixerNode, to: engine.outputNode,
                       format: hw.sampleRate > 0 ? hw : nil)
        for d in decks { connectOutput(d) }
        engine.prepare()
        state = .stopped
        isPlaying = false
        switch wasState {
        case .playing:
            startTrack(index: index, position: pos, reason: .started)
        case .paused:
            resumePosition = pos
        case .stopped:
            break
        }
    }
}
