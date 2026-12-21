import AVFoundation
import Foundation

/// Un plato: player -> time pitch -> EQ -> mixer.
/// Los nodos son `let` y se pueden tocar desde el hilo de automatización.
/// `file`, `trackIndex`, `token` y `format` solo se tocan desde el main actor.
final class Deck: @unchecked Sendable {
    let id: Int
    let player = AVAudioPlayerNode()
    let timePitch = AVAudioUnitTimePitch()
    let eq: AVAudioUnitEQ
    let mixer = AVAudioMixerNode()
    let lowBand: AVAudioUnitEQFilterParameters
    /// Filtro de efectos: paso bajo para «la que entra tapada», paso alto para la subida de tensión.
    let filter: AVAudioUnitEQFilterParameters
    /// Eco de la que sale.
    let delay = AVAudioUnitDelay()

    // Solo main actor
    var file: AVAudioFile?
    var trackIndex: Int?
    var token = 0
    var format: AVAudioFormat?

    // Compartido con el hilo de automatización
    private let lock = NSLock()
    private var segmentStart: TimeInterval = 0
    private var active = false

    init(id: Int) {
        self.id = id
        let e = AVAudioUnitEQ(numberOfBands: 3)
        let bands = e.bands
        eq = e
        lowBand = bands[0]
        filter = bands[2]
        // Todo lo que sigue ya con self inicializado
        lowBand.filterType = .lowShelf
        lowBand.frequency = 150
        lowBand.gain = 0
        lowBand.bypass = false
        bands[1].filterType = .parametric
        bands[1].frequency = 1_000
        bands[1].bandwidth = 1
        bands[1].gain = 0
        bands[1].bypass = false
        bands[2].filterType = .highPass
        bands[2].frequency = 20
        bands[2].bypass = true
        timePitch.rate = 1
        timePitch.pitch = 0
        mixer.outputVolume = 0
        delay.wetDryMix = 0
        delay.feedback = 50
        delay.lowPassCutoff = 6_000
        delay.bypass = true
    }

    /// Quita los efectos (filtro y eco).
    func clearEffects() {
        filter.bypass = true
        delay.wetDryMix = 0
        delay.bypass = true
    }

    func setLowGain(_ db: Float) { lowBand.gain = db }

    /// Deja el plato listo para sonar (rate 1, EQ plano).
    func resetForPlayback(volume: Float) {
        timePitch.rate = 1
        lowBand.gain = 0
        clearEffects()
        mixer.outputVolume = volume
    }

    /// Programa el archivo desde `position` hasta el final. Devuelve false si no hay audio ahí.
    func schedule(from position: TimeInterval,
                  completion: @escaping @Sendable (Int) -> Void) -> Bool {
        guard let file else { return false }
        let sr = file.processingFormat.sampleRate
        guard sr > 0 else { return false }
        let startFrame = AVAudioFramePosition(max(0, position) * sr)
        guard startFrame < file.length else { return false }
        let count = AVAudioFrameCount(clamping: file.length - startFrame)
        guard count > 0 else { return false }
        token += 1
        let tok = token
        lock.lock()
        segmentStart = Double(startFrame) / sr
        active = true
        lock.unlock()
        player.scheduleSegment(file, startingFrame: startFrame, frameCount: count, at: nil,
                               completionCallbackType: .dataPlayedBack) { _ in
            completion(tok)
        }
        return true
    }

    /// Para el plato e invalida los callbacks pendientes.
    func stop() {
        token += 1
        lock.lock()
        active = false
        lock.unlock()
        player.stop()
        mixer.outputVolume = 0
    }

    /// Posición actual en el archivo (s). nil si no suena. Seguro desde cualquier hilo.
    func position() -> TimeInterval? {
        renderAnchor()?.position
    }

    /// Posición en el archivo y host time del mismo ciclo de render.
    func renderAnchor() -> (position: TimeInterval, hostTime: UInt64)? {
        lock.lock()
        let start = segmentStart
        let isActive = active
        lock.unlock()
        guard isActive,
              let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
              let pt = player.playerTime(forNodeTime: nodeTime),
              pt.isSampleTimeValid, pt.sampleRate > 0 else { return nil }
        // El player rinde muestras del archivo: con time pitch su reloj avanza a `rate`.
        let pos = start + Double(pt.sampleTime) / pt.sampleRate
        let host = nodeTime.isHostTimeValid ? nodeTime.hostTime : mach_absolute_time()
        return (pos, host)
    }
}

/// Plan que ejecuta el hilo de automatización.
struct AutomationPlan: Sendable {
    var id: Int
    var outDeck: Int
    var inDeck: Int
    var params: TransitionParams
    var mixDone = false
    var phaseErrorEMA: Double = 0
}

/// Lo que el hilo de automatización le cuenta al main actor (~16 Hz).
struct AutomationReport: Sendable {
    var planID: Int?
    var mixProgress: Double
    var rampProgress: Double
}

/// Temporizador de ~50 Hz en su propia cola que aplica volumen/EQ/rate.
final class MixAutomator: @unchecked Sendable {
    private let decks: [Deck]
    private let queue = DispatchQueue(label: "DJKit.MixAutomator", qos: .userInteractive)
    private let lock = NSLock()
    private var plan: AutomationPlan?
    private var reportHandler: (@Sendable (AutomationReport) -> Void)?
    private var timer: DispatchSourceTimer?     // solo main actor
    private var tickCount = 0                   // solo en `queue`

    static let interval: DispatchTimeInterval = .milliseconds(20)
    static let reportEvery = 3

    init(decks: [Deck]) { self.decks = decks }

    func setReportHandler(_ handler: @escaping @Sendable (AutomationReport) -> Void) {
        lock.lock(); reportHandler = handler; lock.unlock()
    }

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func setPlan(_ p: AutomationPlan) {
        lock.lock(); plan = p; lock.unlock()
    }

    /// Tras volver, el hilo ya no toca los platos (se puede escribir en ellos sin carrera).
    func clearPlan() {
        lock.lock(); plan = nil; lock.unlock()
    }

    func markMixDone() {
        lock.lock(); plan?.mixDone = true; lock.unlock()
    }

    private func tick() {
        lock.lock()
        var report = AutomationReport(planID: nil, mixProgress: 0, rampProgress: 0)
        if var p = plan {
            let out = decks[p.outDeck]
            let inc = decks[p.inDeck]
            let outPos = p.mixDone ? nil : out.position()
            let inPos = inc.position()
            var v = MixMath.automation(p.params, outPos: outPos, inPos: inPos, mixDone: p.mixDone)
            // Corrección de fase solo con ambos sonando y la mezcla ya arrancada.
            if p.params.phaseLock, !p.mixDone, let o = outPos, let i = inPos,
               v.mixProgress > 0.02, v.mixProgress < 1 {
                let err = MixMath.phaseError(p.params, outPos: o, inPos: i)
                if abs(err) < MixMath.phaseMaxError {
                    p.phaseErrorEMA = p.phaseErrorEMA * 0.85 + err * 0.15
                }
                v.inRate = MixMath.phaseCorrectedRate(base: v.inRate, error: p.phaseErrorEMA)
            }
            if !p.mixDone {
                out.mixer.outputVolume = v.outGain
                out.setLowGain(v.outLowDB)
            }
            if !p.mixDone {
                if let hz = v.outFilterHz { out.filter.frequency = hz; out.filter.bypass = false }
                if p.params.echo { out.delay.bypass = false; out.delay.wetDryMix = v.outEchoWet }
            }
            if let hz = v.inFilterHz { inc.filter.frequency = hz; inc.filter.bypass = false }
            else if p.params.filterIn { inc.filter.bypass = true }
            inc.mixer.outputVolume = v.inGain
            inc.setLowGain(v.inLowDB)
            inc.timePitch.rate = Float(v.inRate)
            plan = p
            report = AutomationReport(planID: p.id, mixProgress: v.mixProgress,
                                      rampProgress: v.rampProgress)
        }
        let handler = reportHandler
        lock.unlock()

        tickCount += 1
        if tickCount % Self.reportEvery == 0 { handler?(report) }
    }
}

/// Cómo se enchufa un plato. El eco va después del volumen del plato: así, cuando la que sale
/// baja, su eco sigue sonando unos segundos y se oye de verdad.
enum DeckWiring {
    static func connectChain(_ engine: AVAudioEngine, _ d: Deck, _ format: AVAudioFormat?) {
        engine.connect(d.player, to: d.timePitch, format: format)
        engine.connect(d.timePitch, to: d.eq, format: format)
        engine.connect(d.eq, to: d.mixer, format: format)
    }
    static func connectOutput(_ engine: AVAudioEngine, _ d: Deck) {
        let main = engine.mainMixerNode.outputFormat(forBus: 0)
        let f = main.sampleRate > 0 ? main : nil
        engine.connect(d.mixer, to: d.delay, format: f)
        engine.connect(d.delay, to: engine.mainMixerNode, format: f)
    }
}
