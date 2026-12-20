import XCTest
@testable import DJKit

final class MixingTests: XCTestCase {

    private func track(bpm: Double, duration: TimeInterval = 240, firstBeat: TimeInterval = 0,
                       mixIn: TimeInterval = 16, mixOut: TimeInterval = 200) -> TrackAnalysis {
        TrackAnalysis(fileURL: URL(fileURLWithPath: "/tmp/x.mp3"), fileModified: Date(timeIntervalSince1970: 0),
                      duration: duration, bpm: bpm, bpmConfidence: 1, firstBeat: firstBeat, key: nil,
                      keyConfidence: 0, energy: 0.5, energyCurve: [], mixInPoint: mixIn,
                      mixOutPoint: mixOut)
    }

    // MARK: Curvas

    func testEqualPowerEndpointsAndConstantPower() {
        let start = MixMath.equalPower(0)
        XCTAssertEqual(start.out, 1, accuracy: 1e-9)
        XCTAssertEqual(start.in, 0, accuracy: 1e-9)
        let end = MixMath.equalPower(1)
        XCTAssertEqual(end.out, 0, accuracy: 1e-9)
        XCTAssertEqual(end.in, 1, accuracy: 1e-9)
        for p in stride(from: 0.0, through: 1.0, by: 0.1) {
            let g = MixMath.equalPower(p)
            XCTAssertEqual(g.out * g.out + g.in * g.in, 1, accuracy: 1e-9)
        }
        let mid = MixMath.equalPower(0.5)
        XCTAssertEqual(mid.out, mid.in, accuracy: 1e-9)
        // Fuera de rango se recorta
        XCTAssertEqual(MixMath.equalPower(-1).out, 1, accuracy: 1e-9)
        XCTAssertEqual(MixMath.equalPower(2).in, 1, accuracy: 1e-9)
    }

    func testSmoothstep() {
        XCTAssertEqual(MixMath.smoothstep(0), 0)
        XCTAssertEqual(MixMath.smoothstep(1), 1)
        XCTAssertEqual(MixMath.smoothstep(0.5), 0.5, accuracy: 1e-12)
        XCTAssertEqual(MixMath.smoothstep(3), 1)
    }

    // MARK: Tempo

    func testBeatSecondsConversion() {
        XCTAssertEqual(MixMath.beatsToSeconds(16, bpm: 120), 8, accuracy: 1e-12)
        XCTAssertEqual(MixMath.secondsToBeats(8, bpm: 120), 16, accuracy: 1e-12)
        XCTAssertEqual(MixMath.beatsToSeconds(16, bpm: 0), 0)
    }

    func testFoldedRate() {
        XCTAssertEqual(MixMath.foldedRate(targetBPM: 128, sourceBPM: 126)!, 128.0 / 126.0, accuracy: 1e-12)
        // Medio tiempo: 64 -> 128 se pliega a 1
        XCTAssertEqual(MixMath.foldedRate(targetBPM: 128, sourceBPM: 64)!, 1, accuracy: 1e-12)
        // Doble tiempo: 170 -> 87 => 174/170 aprox.
        XCTAssertEqual(MixMath.foldedRate(targetBPM: 87, sourceBPM: 170)!, 174.0 / 170.0, accuracy: 1e-12)
        XCTAssertNil(MixMath.foldedRate(targetBPM: 0, sourceBPM: 120))
        XCTAssertNil(MixMath.foldedRate(targetBPM: 120, sourceBPM: 0))
    }

    func testTempoMatchRateRespectsDeviationAndOutgoingRate() {
        XCTAssertNotNil(MixMath.tempoMatchRate(outBPM: 124, outRate: 1, inBPM: 128, maxDeviation: 0.08))
        XCTAssertNil(MixMath.tempoMatchRate(outBPM: 100, outRate: 1, inBPM: 128, maxDeviation: 0.08))
        // El saliente va a 1.05: el tempo efectivo es 126
        let r = MixMath.tempoMatchRate(outBPM: 120, outRate: 1.05, inBPM: 126, maxDeviation: 0.08)!
        XCTAssertEqual(r, 1, accuracy: 1e-12)
    }

    func testNextBeat() {
        // Rejilla a 120 BPM (0.5 s) empezando en 0.2
        XCTAssertEqual(MixMath.nextBeat(after: 1.0, firstBeat: 0.2, beatLength: 0.5), 1.2, accuracy: 1e-9)
        XCTAssertEqual(MixMath.nextBeat(after: 1.2, firstBeat: 0.2, beatLength: 0.5), 1.2, accuracy: 1e-9)
        XCTAssertEqual(MixMath.nextBeat(after: 0.0, firstBeat: 0.2, beatLength: 0.5), 0.2, accuracy: 1e-9)
        // Sin rejilla devuelve el mismo instante
        XCTAssertEqual(MixMath.nextBeat(after: 3.3, firstBeat: 0, beatLength: 0), 3.3)
    }

    func testWallSecondsAndLateStart() {
        XCTAssertEqual(MixMath.wallSeconds(from: 10, to: 12, rate: 1), 2, accuracy: 1e-12)
        XCTAssertEqual(MixMath.wallSeconds(from: 10, to: 12, rate: 2), 1, accuracy: 1e-12)
        // A tiempo: sin cambios
        let ok = MixMath.lateStart(wall: 1, minLead: 0.1, inStart: 30, inRate: 1.02)
        XCTAssertEqual(ok.wall, 1)
        XCTAssertEqual(ok.inStart, 30)
        // Tarde 0.1 s: arranca 0.2 s (de reloj) más adentro, escalado por el rate
        let late = MixMath.lateStart(wall: -0.1, minLead: 0.1, inStart: 30, inRate: 1.5)
        XCTAssertEqual(late.wall, 0.1, accuracy: 1e-12)
        XCTAssertEqual(late.inStart, 30.3, accuracy: 1e-12)
    }

    // MARK: Graves

    func testBassSwapAmount() {
        // Mezcla de 16 beats, swap de 4 beats (0.25) centrado en 0.5
        XCTAssertEqual(MixMath.bassSwapAmount(progress: 0, width: 0.25), 0)
        XCTAssertEqual(MixMath.bassSwapAmount(progress: 0.375, width: 0.25), 0, accuracy: 1e-12)
        XCTAssertEqual(MixMath.bassSwapAmount(progress: 0.5, width: 0.25), 0.5, accuracy: 1e-12)
        XCTAssertEqual(MixMath.bassSwapAmount(progress: 0.625, width: 0.25), 1, accuracy: 1e-12)
        XCTAssertEqual(MixMath.bassSwapAmount(progress: 0.9, width: 0.25), 1)
        // Anchura 0: escalón
        XCTAssertEqual(MixMath.bassSwapAmount(progress: 0.49, width: 0), 0)
        XCTAssertEqual(MixMath.bassSwapAmount(progress: 0.5, width: 0), 1)
    }

    // MARK: Parámetros y automatización

    func testMakeParamsTempoMatched() {
        let out = track(bpm: 120)
        let inc = track(bpm: 125)
        let t = PlannedTransition(outStart: 180, inStart: 16, lengthBeats: 16, tempoMatch: true)
        let p = MixMath.makeParams(transition: t, outTrack: out, inTrack: inc, outRate: 1, crossfadeSeconds: 8)
        XCTAssertEqual(p.inRate, 120.0 / 125.0, accuracy: 1e-12)
        XCTAssertEqual(p.outLength, 8, accuracy: 1e-12)     // 16 beats a 120
        XCTAssertTrue(p.bassSwap)
        XCTAssertEqual(p.swapWidth, 0.25, accuracy: 1e-12)
        XCTAssertEqual(p.rampStartIn, 16 + 8 * p.inRate, accuracy: 1e-12)
        XCTAssertEqual(p.rampLength, 16 * 60.0 / 125.0, accuracy: 1e-12)
        XCTAssertTrue(p.phaseLock)
    }

    func testMakeParamsFallsBackToCrossfade() {
        let t = PlannedTransition(outStart: 180, inStart: 16, lengthBeats: 16, tempoMatch: true)
        // BPM desconocido
        let p1 = MixMath.makeParams(transition: t, outTrack: track(bpm: 0), inTrack: track(bpm: 125),
                                    outRate: 1, crossfadeSeconds: 8)
        XCTAssertEqual(p1.inRate, 1)
        XCTAssertFalse(p1.bassSwap)
        XCTAssertEqual(p1.outLength, 8, accuracy: 1e-12)
        // BPM demasiado lejos
        let p2 = MixMath.makeParams(transition: t, outTrack: track(bpm: 90), inTrack: track(bpm: 128),
                                    outRate: 1, crossfadeSeconds: 8)
        XCTAssertEqual(p2.inRate, 1)
        XCTAssertFalse(p2.phaseLock)
        // El plan dice que no
        let noMatch = PlannedTransition(outStart: 180, inStart: 16, lengthBeats: 16, tempoMatch: false)
        let p3 = MixMath.makeParams(transition: noMatch, outTrack: track(bpm: 120), inTrack: track(bpm: 121),
                                    outRate: 1.1, crossfadeSeconds: 8)
        XCTAssertEqual(p3.outLength, 8.8, accuracy: 1e-12)  // 8 s de reloj a rate 1.1
    }

    func testAutomationThroughTransition() {
        let t = PlannedTransition(outStart: 100, inStart: 10, lengthBeats: 16, tempoMatch: true)
        let p = MixMath.makeParams(transition: t, outTrack: track(bpm: 120), inTrack: track(bpm: 120),
                                   outRate: 1, crossfadeSeconds: 8)
        // Antes de empezar
        let before = MixMath.automation(p, outPos: 99, inPos: nil, mixDone: false)
        XCTAssertEqual(before.outGain, 1, accuracy: 1e-6)
        XCTAssertEqual(before.inGain, 0, accuracy: 1e-6)
        XCTAssertEqual(before.inLowDB, MixMath.bassCutDB)
        XCTAssertEqual(before.outLowDB, 0)
        // Mitad (8 s de mezcla -> 104)
        let mid = MixMath.automation(p, outPos: 104, inPos: 14, mixDone: false)
        XCTAssertEqual(mid.mixProgress, 0.5, accuracy: 1e-12)
        XCTAssertEqual(mid.outGain, mid.inGain, accuracy: 1e-6)
        XCTAssertEqual(mid.inLowDB, MixMath.bassCutDB / 2, accuracy: 1e-4)
        XCTAssertEqual(mid.outLowDB, MixMath.bassCutDB / 2, accuracy: 1e-4)
        XCTAssertEqual(mid.rampProgress, 0)
        // Final
        let end = MixMath.automation(p, outPos: 108, inPos: 18, mixDone: false)
        XCTAssertEqual(end.mixProgress, 1)
        XCTAssertEqual(end.inGain, 1, accuracy: 1e-6)
        XCTAssertEqual(end.inLowDB, 0)
        XCTAssertEqual(end.outLowDB, MixMath.bassCutDB)
    }

    func testRateRampBackToOne() {
        let t = PlannedTransition(outStart: 100, inStart: 10, lengthBeats: 16, tempoMatch: true)
        let p = MixMath.makeParams(transition: t, outTrack: track(bpm: 120), inTrack: track(bpm: 125),
                                   outRate: 1, crossfadeSeconds: 8)
        // Durante la mezcla el rate es el igualado
        let during = MixMath.automation(p, outPos: 104, inPos: 14, mixDone: false)
        XCTAssertEqual(during.inRate, p.inRate, accuracy: 1e-12)
        // Mezcla terminada pero rampa sin empezar
        let atStart = MixMath.automation(p, outPos: nil, inPos: p.rampStartIn, mixDone: true)
        XCTAssertEqual(atStart.rampProgress, 0)
        XCTAssertEqual(atStart.inRate, p.inRate, accuracy: 1e-12)
        // Mitad de la rampa
        let half = MixMath.automation(p, outPos: nil, inPos: p.rampStartIn + p.rampLength / 2, mixDone: true)
        XCTAssertEqual(half.inRate, (p.inRate + 1) / 2, accuracy: 1e-12)
        // Fin
        let done = MixMath.automation(p, outPos: nil, inPos: p.rampStartIn + p.rampLength * 2, mixDone: true)
        XCTAssertEqual(done.rampProgress, 1)
        XCTAssertEqual(done.inRate, 1, accuracy: 1e-12)
    }

    func testPlainCrossfadeRampCompletesImmediately() {
        let t = PlannedTransition(outStart: 100, inStart: 10, lengthBeats: 16, tempoMatch: false)
        let p = MixMath.makeParams(transition: t, outTrack: track(bpm: 120), inTrack: track(bpm: 90),
                                   outRate: 1, crossfadeSeconds: 8)
        let v = MixMath.automation(p, outPos: nil, inPos: 20, mixDone: true)
        XCTAssertEqual(v.rampProgress, 1)
        XCTAssertEqual(v.inRate, 1)
        XCTAssertEqual(v.inLowDB, 0)
    }

    // MARK: Fase

    func testPhaseErrorAndCorrection() {
        let t = PlannedTransition(outStart: 100, inStart: 10, lengthBeats: 16, tempoMatch: true)
        let p = MixMath.makeParams(transition: t, outTrack: track(bpm: 120), inTrack: track(bpm: 120),
                                   outRate: 1, crossfadeSeconds: 8)
        XCTAssertEqual(MixMath.phaseError(p, outPos: 102, inPos: 12), 0, accuracy: 1e-12)
        XCTAssertEqual(MixMath.phaseError(p, outPos: 102, inPos: 12.01), 0.01, accuracy: 1e-12)
        // Adelantado -> más lento; atrasado -> más rápido
        XCTAssertLessThan(MixMath.phaseCorrectedRate(base: 1, error: 0.01), 1)
        XCTAssertGreaterThan(MixMath.phaseCorrectedRate(base: 1, error: -0.01), 1)
        // Zona muerta y límite
        XCTAssertEqual(MixMath.phaseCorrectedRate(base: 1, error: 0.001), 1)
        XCTAssertEqual(MixMath.phaseCorrectedRate(base: 1, error: 0.2), 1 - MixMath.maxPhaseNudge, accuracy: 1e-12)
        // Error absurdo: no se persigue
        XCTAssertEqual(MixMath.phaseCorrectedRate(base: 1, error: 1), 1)
    }

    // MARK: Respaldo y arranque

    func testFallbackTransition() {
        let a = track(bpm: 120, duration: 240, mixOut: 200)
        let b = track(bpm: 122, mixIn: 12)
        let t = MixMath.fallbackTransition(from: a, to: b)
        XCTAssertEqual(t.outStart, 200)
        XCTAssertEqual(t.inStart, 12)
        XCTAssertEqual(t.lengthBeats, 16)
        XCTAssertTrue(t.tempoMatch)
        // mixOut inválido: se calcula desde el final
        let c = track(bpm: 120, duration: 100, mixOut: 0)
        let t2 = MixMath.fallbackTransition(from: c, to: track(bpm: 90))
        XCTAssertEqual(t2.outStart, 100 - 8 - 1, accuracy: 1e-9)
        XCTAssertFalse(t2.tempoMatch)
    }

    func testStartPosition() {
        let set = DJSet(tracks: [track(bpm: 120), track(bpm: 122, mixIn: 20), track(bpm: 124, mixIn: 5)],
                        transitions: [PlannedTransition(outStart: 200, inStart: 32, lengthBeats: 16, tempoMatch: true)])
        XCTAssertEqual(MixMath.startPosition(index: 0, in: set), 0)
        XCTAssertEqual(MixMath.startPosition(index: 1, in: set), 32)
        // Sin transición planificada: mixInPoint
        XCTAssertEqual(MixMath.startPosition(index: 2, in: set), 5)
        XCTAssertEqual(MixMath.startPosition(index: 9, in: set), 0)
    }
}
