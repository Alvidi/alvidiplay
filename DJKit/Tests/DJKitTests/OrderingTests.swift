import XCTest
@testable import DJKit

final class OrderingTests: XCTestCase {

    // MARK: - Helpers

    private func track(_ name: String, bpm: Double, key: String? = nil, energy: Double = 0.5,
                       duration: TimeInterval = 240, firstBeat: TimeInterval = 0.1,
                       mixIn: TimeInterval = 8, mixOut: TimeInterval = 210) -> TrackAnalysis {
        TrackAnalysis(fileURL: URL(fileURLWithPath: "/tmp/\(name).mp3"),
                      fileModified: Date(timeIntervalSince1970: 0),
                      duration: duration, bpm: bpm, bpmConfidence: bpm > 0 ? 0.9 : 0,
                      firstBeat: firstBeat, key: key.flatMap { Camelot.parse($0) },
                      keyConfidence: key == nil ? 0 : 0.9, energy: energy, energyCurve: [],
                      mixInPoint: mixIn, mixOutPoint: mixOut)
    }

    /// Lista pseudoaleatoria reproducible.
    private func randomTracks(_ count: Int, seed: UInt64) -> [TrackAnalysis] {
        var rng = SplitMix64(seed: seed)
        return (0..<count).map { i -> TrackAnalysis in
            let bpm = rng.nextUnit() < 0.05 ? 0 : 90 + rng.nextUnit() * 60
            let number = Int(rng.nextUnit() * 12) + 1
            let key = "\(number)\(rng.nextUnit() < 0.5 ? "A" : "B")"
            let duration = 150 + rng.nextUnit() * 200
            return track("r\(i)", bpm: bpm, key: key, energy: rng.nextUnit(),
                         duration: duration, firstBeat: rng.nextUnit() * 0.5,
                         mixIn: rng.nextUnit() * 20, mixOut: duration - 10 - rng.nextUnit() * 30)
        }
    }

    private func assertPermutation(_ set: DJSet, of input: [TrackAnalysis],
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(set.tracks.count, input.count, file: file, line: line)
        XCTAssertEqual(Set(set.tracks.map(\.fileURL)), Set(input.map(\.fileURL)), file: file, line: line)
        XCTAssertEqual(set.transitions.count, max(0, input.count - 1), file: file, line: line)
    }

    /// Comprueba rejilla, rango y longitud de todas las transiciones.
    private func assertTransitionsValid(_ set: DJSet, file: StaticString = #filePath, line: UInt = #line) {
        for (i, t) in set.transitions.enumerated() {
            let a = set.tracks[i], b = set.tracks[i + 1]
            XCTAssertTrue([8, 16, 32].contains(t.lengthBeats), file: file, line: line)
            XCTAssertGreaterThanOrEqual(t.outStart, 0, file: file, line: line)
            XCTAssertGreaterThanOrEqual(t.inStart, 0, file: file, line: line)
            XCTAssertLessThan(t.inStart, b.duration, file: file, line: line)
            let beat = TransitionPlanner.mixBeatSeconds(a, b)
            XCTAssertLessThanOrEqual(t.outStart + Double(t.lengthBeats) * beat, a.duration + 1e-6,
                                     "mezcla más larga que lo que queda", file: file, line: line)
            if a.bpm > 0 {
                let n = (t.outStart - a.firstBeat) / a.beatLength
                XCTAssertEqual(n, n.rounded(), accuracy: 1e-6, "outStart fuera de rejilla", file: file, line: line)
            }
            if b.bpm > 0 {
                let n = (t.inStart - b.firstBeat) / b.beatLength
                XCTAssertEqual(n, n.rounded(), accuracy: 1e-6, "inStart fuera de rejilla", file: file, line: line)
            }
            XCTAssertEqual(t.tempoMatch,
                           SetPlanner.canTempoMatch(a, b, maxStretch: 0.06), file: file, line: line)
        }
    }

    // MARK: - Camelot

    func testCamelotCompatibility() {
        let k = { (s: String) in Camelot.parse(s)! }
        XCTAssertEqual(Camelot.compatibility(k("8A"), k("8A")), 0)
        XCTAssertLessThanOrEqual(Camelot.compatibility(k("8A"), k("9A")), 0.15)
        XCTAssertLessThanOrEqual(Camelot.compatibility(k("8A"), k("7A")), 0.15)
        XCTAssertLessThanOrEqual(Camelot.compatibility(k("12B"), k("1B")), 0.15)   // vuelta de la rueda
        XCTAssertLessThanOrEqual(Camelot.compatibility(k("8A"), k("8B")), 0.15)
        let boost = Camelot.compatibility(k("8A"), k("10A"))
        XCTAssertGreaterThan(boost, 0.15)
        XCTAssertLessThan(boost, 0.6)
        XCTAssertEqual(Camelot.compatibility(k("8A"), k("3B")), 1)
        XCTAssertEqual(Camelot.compatibility(k("8A"), k("2A")), 1)
        XCTAssertEqual(Camelot.compatibility(nil, k("8A")), 0.5)
        XCTAssertEqual(Camelot.compatibility(nil, nil), 0.5)
        XCTAssertNil(Camelot.parse("13A"))
        XCTAssertNil(Camelot.parse("5C"))
        XCTAssertEqual(Camelot.parse(" 11b ")?.description, "11B")
    }

    // MARK: - Casos límite

    func testEmpty() {
        let set = SetPlanner().plan([])
        XCTAssertTrue(set.tracks.isEmpty)
        XCTAssertTrue(set.transitions.isEmpty)
    }

    func testSingleTrack() {
        let t = track("a", bpm: 124)
        let set = SetPlanner().plan([t])
        XCTAssertEqual(set.tracks, [t])
        XCTAssertTrue(set.transitions.isEmpty)
    }

    func testTwoTracks() {
        let input = [track("a", bpm: 124, key: "8A"), track("b", bpm: 126, key: "9A")]
        let set = SetPlanner().plan(input)
        assertPermutation(set, of: input)
        XCTAssertTrue(set.transitions[0].tempoMatch)
        assertTransitionsValid(set)
    }

    func testAllZeroBPM() {
        let input = (0..<5).map { track("z\($0)", bpm: 0, energy: Double($0) / 5) }
        let set = SetPlanner().plan(input)
        assertPermutation(set, of: input)
        XCTAssertTrue(set.transitions.allSatisfy { !$0.tempoMatch })
        XCTAssertTrue(set.transitions.allSatisfy { $0.lengthBeats <= 16 })
        assertTransitionsValid(set)
    }

    func testZeroBPMTrackMixedIn() {
        var input = [120.0, 121, 122, 123].enumerated().map { track("t\($0.offset)", bpm: $0.element) }
        input.insert(track("nobpm", bpm: 0), at: 2)
        let set = SetPlanner().plan(input, options: .init(energyArc: .steady))
        assertPermutation(set, of: input)
        // la canción sin BPM no debe romper el bloque: como mucho 2 transiciones sin tempo
        XCTAssertLessThanOrEqual(set.transitions.filter { !$0.tempoMatch }.count, 2)
        assertTransitionsValid(set)
    }

    // MARK: - Orden

    func testHarmonicOrder() {
        let keys = ["11A", "8A", "10A", "9A", "7A"]
        let input = keys.map { track("k\($0)", bpm: 125, key: $0) }
        let set = SetPlanner().plan(input, options: .init(energyArc: .steady))
        assertPermutation(set, of: input)
        for i in 0..<(set.tracks.count - 1) {
            let c = Camelot.compatibility(set.tracks[i].key, set.tracks[i + 1].key)
            XCTAssertLessThanOrEqual(c, 0.15, "salto armónico en \(i): \(set.tracks.map { $0.key!.description })")
        }
    }

    func testTempoClustersGroupTogether() {
        let bpms: [Double] = [120, 140, 121, 139, 122, 138]
        let input = bpms.enumerated().map { track("c\($0.offset)", bpm: $0.element) }
        let set = SetPlanner().plan(input, options: .init(energyArc: .steady))
        assertPermutation(set, of: input)
        XCTAssertEqual(set.transitions.filter { !$0.tempoMatch }.count, 1)
        assertTransitionsValid(set)
    }

    func testRisingEnergyArc() {
        let energies = [0.9, 0.2, 0.6, 0.4, 0.8, 0.3]
        let input = energies.enumerated().map { track("e\($0.offset)", bpm: 124, energy: $0.element) }
        let set = SetPlanner().plan(input, options: .init(energyArc: .rising))
        XCTAssertLessThan(set.tracks.first!.energy, set.tracks.last!.energy)
        XCTAssertEqual(set.tracks.first!.energy, 0.2)
        XCTAssertEqual(set.tracks.last!.energy, 0.9)
    }

    func testStartWith() {
        let input = randomTracks(12, seed: 7)
        let first = input[5].fileURL
        let set = SetPlanner().plan(input, options: .init(startWith: first))
        XCTAssertEqual(set.tracks.first?.fileURL, first)
        assertPermutation(set, of: input)
    }

    // MARK: - Tempo

    func testHalfDoubleTime() {
        XCTAssertEqual(SetPlanner.tempoFoldFactor(outgoing: 128, incoming: 64), 2)
        XCTAssertEqual(SetPlanner.tempoFoldFactor(outgoing: 70, incoming: 140), 0.5)
        XCTAssertEqual(SetPlanner.foldedStretch(outgoing: 128, incoming: 64)!, 0, accuracy: 1e-9)
        XCTAssertEqual(SetPlanner.playbackRate(outgoing: 128, incoming: 64)!, 1, accuracy: 1e-9)
        XCTAssertEqual(SetPlanner.foldedStretch(outgoing: 128, incoming: 100)!, 0.28, accuracy: 1e-9)
        XCTAssertNil(SetPlanner.foldedStretch(outgoing: 0, incoming: 120))

        let half = SetPlanner().plan([track("a", bpm: 128), track("b", bpm: 64.5)])
        XCTAssertTrue(half.transitions[0].tempoMatch)
        let far = SetPlanner().plan([track("a", bpm: 128), track("b", bpm: 100)])
        XCTAssertFalse(far.transitions[0].tempoMatch)
    }

    // MARK: - Transiciones

    func testTransitionsSnapToGrid() {
        let input = randomTracks(20, seed: 3)
        let set = SetPlanner().plan(input)
        assertPermutation(set, of: input)
        assertTransitionsValid(set)
    }

    func testShortOutroShortensMix() {
        // 120 BPM: 1 beat = 0.5 s; solo 2 s de outro
        let a = track("short", bpm: 120, energy: 0.5, duration: 30, firstBeat: 0, mixIn: 0, mixOut: 28)
        let b = track("next", bpm: 120, energy: 0.5, duration: 200, firstBeat: 0)
        let t = TransitionPlanner.transition(from: a, to: b, notBefore: 0, options: .init())
        XCTAssertEqual(t.lengthBeats, 8)
        XCTAssertLessThanOrEqual(t.outStart + 8 * 0.5, 30 + 1e-9)
        XCTAssertEqual(t.outStart.truncatingRemainder(dividingBy: 0.5), 0, accuracy: 1e-9)
    }

    func testPreferredLengthAndEnergy() {
        let a = track("a", bpm: 120, energy: 0.5, firstBeat: 0)
        let b = track("b", bpm: 120, energy: 0.5, firstBeat: 0)
        let t16 = TransitionPlanner.transition(from: a, to: b, notBefore: 0, options: .init())
        XCTAssertEqual(t16.lengthBeats, 16)
        let t32 = TransitionPlanner.transition(from: a, to: b, notBefore: 0,
                                               options: .init(preferredTransitionBeats: 32))
        XCTAssertEqual(t32.lengthBeats, 32)
        let hot = TransitionPlanner.transition(from: track("h1", bpm: 128, energy: 0.9),
                                               to: track("h2", bpm: 128, energy: 0.9),
                                               notBefore: 0, options: .init())
        XCTAssertEqual(hot.lengthBeats, 8)
    }

    // MARK: - Determinismo y rendimiento

    func testDeterminism() {
        let input = randomTracks(40, seed: 11)
        let p = SetPlanner()
        XCTAssertEqual(p.plan(input), p.plan(input))
        let seeded = SetPlanner.Options(shuffleSeed: 42)
        let s1 = p.plan(input, options: seeded)
        let s2 = p.plan(input, options: seeded)
        XCTAssertEqual(s1, s2)
        assertPermutation(s1, of: input)
        assertTransitionsValid(s1)
    }

    func testLargeListIsFast() {
        let input = randomTracks(300, seed: 99)
        let start = Date()
        let set = SetPlanner().plan(input, options: .init(shuffleSeed: 1))
        let elapsed = Date().timeIntervalSince(start)
        assertPermutation(set, of: input)
        // < 200 ms en release; margen amplio para debug
        XCTAssertLessThan(elapsed, 3.0)

        let big = randomTracks(500, seed: 5)
        assertPermutation(SetPlanner().plan(big), of: big)
    }
}
