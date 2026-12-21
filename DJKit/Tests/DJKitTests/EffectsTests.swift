import XCTest
@testable import DJKit

/// Efectos del modo DJ («¿Qué te apetece?»): la matemática pura y cómo cambian el plan.
final class EffectsTests: XCTestCase {

    private func track(bpm: Double, energy: Double, curve: [Float] = [], duration: TimeInterval = 240,
                       firstBeat: TimeInterval = 0.1, mixIn: TimeInterval = 4) -> TrackAnalysis {
        TrackAnalysis(fileURL: URL(fileURLWithPath: "/tmp/x.mp3"), fileModified: Date(timeIntervalSince1970: 0),
                      duration: duration, bpm: bpm, bpmConfidence: 0.9, firstBeat: firstBeat,
                      key: nil, keyConfidence: 0, energy: energy, energyCurve: curve,
                      mixInPoint: mixIn, mixOutPoint: duration - 30)
    }

    private func params(filterIn: Bool = false, riser: Bool = false, echo: Bool = false) -> TransitionParams {
        var p = TransitionParams(outStart: 100, outLength: 10, inStart: 0, inRate: 1, outRate: 1,
                                 bassSwap: false, swapWidth: 0, rampStartIn: 0, rampLength: 0, phaseLock: false)
        p.filterIn = filterIn; p.riser = riser; p.echo = echo
        return p
    }

    func testFilterInOpensAndThenBypasses() {
        let a = MixMath.filterInHz(0)!, b = MixMath.filterInHz(0.4)!, c = MixMath.filterInHz(0.84)!
        XCTAssertEqual(a, 250, accuracy: 1)
        XCTAssertLessThan(b, 1_000)            // a media mezcla todavía suena tapada
        XCTAssertLessThan(a, b)
        XCTAssertLessThan(b, c)
        XCTAssertLessThanOrEqual(c, 18_000)
        XCTAssertNil(MixMath.filterInHz(0.85))
        XCTAssertNil(MixMath.filterInHz(1))
    }

    func testRiserClimbsThenHolds() {
        XCTAssertEqual(MixMath.riserHz(0), 20, accuracy: 0.01)
        XCTAssertLessThan(MixMath.riserHz(0.2), MixMath.riserHz(0.4))
        XCTAssertEqual(MixMath.riserHz(0.7), 1_200, accuracy: 0.5)
        XCTAssertEqual(MixMath.riserHz(0.9), 1_200, accuracy: 0.5)
    }

    func testEchoBuildsThenOutgoingIsCut() {
        XCTAssertEqual(MixMath.echoWet(0), 0)
        XCTAssertEqual(MixMath.echoWet(0.25), 0)
        XCTAssertGreaterThan(MixMath.echoWet(0.4), 0)
        XCTAssertEqual(MixMath.echoWet(0.6), 60, accuracy: 0.01)
        XCTAssertEqual(MixMath.echoWet(1), 60, accuracy: 0.01)
        // La que sale sigue entera mientras crece el eco y se corta antes del final.
        XCTAssertEqual(MixMath.echoOutGain(0.4), 1, accuracy: 1e-9)
        XCTAssertGreaterThan(MixMath.echoOutGain(0.6), 0.5)
        XCTAssertEqual(MixMath.echoOutGain(0.85), 0, accuracy: 1e-9)
        XCTAssertEqual(MixMath.echoTime(bpm: 120), 0.375, accuracy: 1e-9)
        XCTAssertEqual(MixMath.echoTime(bpm: 0), 0.3, accuracy: 1e-9)
    }

    func testAutomationAppliesOnlyChosenEffects() {
        let none = MixMath.automation(params(), outPos: 105, inPos: 5, mixDone: false)
        XCTAssertNil(none.inFilterHz)
        XCTAssertNil(none.outFilterHz)
        XCTAssertEqual(none.outEchoWet, 0)

        let all = MixMath.automation(params(filterIn: true, riser: true, echo: true), outPos: 103, inPos: 3, mixDone: false)
        XCTAssertNotNil(all.inFilterHz)
        XCTAssertNotNil(all.outFilterHz)
        let late = MixMath.automation(params(echo: true), outPos: 109, inPos: 9, mixDone: false)
        XCTAssertGreaterThan(late.outEchoWet, 0)
        XCTAssertEqual(late.outGain, 0, accuracy: 1e-6)
        let plain = MixMath.automation(params(), outPos: 105, inPos: 5, mixDone: false)
        let echoed = MixMath.automation(params(echo: true), outPos: 105, inPos: 5, mixDone: false)
        XCTAssertGreaterThan(echoed.outGain, plain.outGain)

        // Con la mezcla hecha ya no queda nada puesto.
        let done = MixMath.automation(params(filterIn: true, riser: true, echo: true), outPos: nil, inPos: 20, mixDone: true)
        XCTAssertNil(done.inFilterHz)
        XCTAssertNil(done.outFilterHz)
        XCTAssertEqual(done.outEchoWet, 0)
    }

    func testDropPointFindsRiseOnABar() {
        // Tranquila hasta el segundo 60 y de golpe fuerte.
        var curve = [Float](repeating: 0.3, count: 200)
        for i in 60..<200 { curve[i] = 0.9 }
        let t = track(bpm: 120, energy: 0.7, curve: curve, duration: 200)
        let drop = MixMath.dropPoint(t)!
        let bar = 4 * t.beatLength
        XCTAssertLessThanOrEqual(drop, 60)
        XCTAssertGreaterThan(drop, 60 - bar)
        let bars = (drop - t.firstBeat) / bar
        XCTAssertEqual(bars, bars.rounded(), accuracy: 1e-9)
    }

    func testDropPointNilWithoutClearRise() {
        XCTAssertNil(MixMath.dropPoint(track(bpm: 120, energy: 0.7, curve: [Float](repeating: 0.8, count: 200), duration: 200)))
        XCTAssertNil(MixMath.dropPoint(track(bpm: 120, energy: 0.7, curve: [Float](repeating: 0.2, count: 200), duration: 200)))
        XCTAssertNil(MixMath.dropPoint(track(bpm: 0, energy: 0.7, curve: [Float](repeating: 0.2, count: 200), duration: 200)))
    }

    func testBeatCutOnlyForFastStrongTracksWithStyle() {
        var curve = [Float](repeating: 0.3, count: 200)
        for i in 50..<200 { curve[i] = 0.95 }
        let a = track(bpm: 128, energy: 0.8), b = track(bpm: 126, energy: 0.8, curve: curve, duration: 200)
        let planned = PlannedTransition(outStart: 180, inStart: 4, lengthBeats: 16, tempoMatch: true)

        let cut = DJMixEngine.styled(planned, from: a, to: b, style: DJStyle(beatCuts: true))
        XCTAssertEqual(cut.lengthBeats, 2)
        XCTAssertGreaterThan(cut.inStart, 40)
        XCTAssertEqual(cut.outStart, planned.outStart)

        XCTAssertEqual(DJMixEngine.styled(planned, from: a, to: b, style: DJStyle()), planned)
        let slow = track(bpm: 90, energy: 0.8)
        XCTAssertEqual(DJMixEngine.styled(planned, from: slow, to: b, style: DJStyle(beatCuts: true)), planned)
    }

    func testEffectsGetLongEnoughMixes() {
        let a = track(bpm: 120, energy: 0.5), b = track(bpm: 118, energy: 0.5)
        let short = PlannedTransition(outStart: 150, inStart: 4, lengthBeats: 8, tempoMatch: true)
        let fx = DJMixEngine.styled(short, from: a, to: b, style: DJStyle(echoOut: true))
        XCTAssertEqual(fx.lengthBeats, 16)
        XCTAssertEqual(fx.outStart, 150 - 8 * 0.5, accuracy: 1e-9)   // empieza antes, no se come el final
        XCTAssertEqual(DJMixEngine.styled(short, from: a, to: b, style: DJStyle(longMixes: true)).lengthBeats, 32)
        XCTAssertEqual(DJMixEngine.styled(short, from: a, to: b, style: DJStyle()), short)
    }

    func testEffectMixesEndBeforeTheSongFadesAway() {
        // Suena fuerte hasta el segundo 200 y luego se apaga; la mezcla planeada empezaba en el 196.
        var curve = [Float](repeating: 0.8, count: 220)
        for i in 200..<220 { curve[i] = 0.02 }
        let a = track(bpm: 120, energy: 0.6, curve: curve, duration: 220), b = track(bpm: 118, energy: 0.6)
        XCTAssertEqual(MixMath.audibleEnd(a)!, 200, accuracy: 1e-9)
        let planned = PlannedTransition(outStart: 196, inStart: 4, lengthBeats: 16, tempoMatch: true)
        let fx = DJMixEngine.styled(planned, from: a, to: b, style: DJStyle(filterIn: true))
        XCTAssertLessThanOrEqual(fx.outStart + 16 * 0.5, 200 + 1e-9)
        XCTAssertEqual(fx.outStart, 192, accuracy: 1e-9)              // 8 beats antes: sigue en el compás
        XCTAssertEqual(DJMixEngine.styled(planned, from: a, to: b, style: DJStyle()), planned)
    }

    func testPresetsAndArcs() {
        XCTAssertTrue(DJStyle.preset(.party).beatCuts)
        XCTAssertFalse(DJStyle.preset(.calm).beatCuts)
        XCTAssertTrue(DJStyle.preset(.calm).longMixes)
        XCTAssertEqual(DJStyle.preset(.rising).energyArc, .rising)
        XCTAssertEqual(DJStyle.preset(.calm).energyArc, .steady)
        let s = DJStyle.preset(.party)
        XCTAssertEqual(try JSONDecoder().decode(DJStyle.self, from: JSONEncoder().encode(s)), s)
    }
}
