import Foundation

/// Modelo de costes del orden: matriz de transiciones + coste por posición (arco de energía).
/// coste(orden) = Σ edge[o[k] → o[k+1]] + Σ place[o[k] en posición k]
struct CostModel {
    let n: Int
    /// edge[i * n + j] = coste de pasar de i a j (dirigido).
    let edge: [Double]
    /// place[t * n + p] = coste de poner la canción t en la posición p.
    let place: [Double]

    // Pesos
    static let wTempo = 1.0
    static let wKey = 0.7
    static let wStep = 0.4          // salto de energía entre vecinas
    static let wArc = 0.8           // desviación del arco objetivo
    static let halfTimePenalty = 0.1
    static let unknownTempoCost = 0.6
    static let jitter = 0.15        // ruido máximo con semilla
    static let randomSlack = 0.15   // con semilla, cuánto peor que la mejor se acepta para variar

    init(tracks: [TrackAnalysis], options: SetPlanner.Options) {
        let n = tracks.count
        self.n = n
        let maxS = max(options.maxTempoStretch, 0.001)

        var edge = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            let a = tracks[i]
            for j in 0..<n where j != i {
                let b = tracks[j]
                edge[i * n + j] = Self.tempoCost(a.bpm, b.bpm, maxS) * Self.wTempo
                    + Self.keyCost(a, b) * Self.wKey
                    + abs(a.energy - b.energy) * Self.wStep
            }
        }
        self.edge = edge

        // Arco de energía reescalado al rango real de la lista
        let energies = tracks.map { $0.energy }
        let lo = energies.min() ?? 0
        let hi = energies.max() ?? 1
        let mean = energies.reduce(0, +) / Double(max(n, 1))
        var place = [Double](repeating: 0, count: n * n)
        for p in 0..<n {
            let x = n > 1 ? Double(p) / Double(n - 1) : 0
            let target = options.energyArc == .steady
                ? mean
                : lo + (hi - lo) * Self.arc(options.energyArc, x)
            for t in 0..<n {
                place[t * n + p] = abs(energies[t] - target) * Self.wArc
            }
        }
        self.place = place
    }

    // MARK: - Costes por pareja

    /// 0 = mismo tempo; crece cuadrático hasta 0.5 en el límite y explota fuera.
    static func tempoCost(_ a: Double, _ b: Double, _ maxS: Double) -> Double {
        guard let k = SetPlanner.tempoFoldFactor(outgoing: a, incoming: b) else {
            return unknownTempoCost
        }
        let s = abs(a / (b * k) - 1)
        let fold = k == 1 ? 0 : halfTimePenalty
        if s <= maxS {
            let r = s / maxS
            return 0.5 * r * r + fold
        }
        return 1 + 3 * (s - maxS) / maxS + fold
    }

    /// Compatibilidad Camelot atenuada hacia neutral si la confianza es baja.
    static func keyCost(_ a: TrackAnalysis, _ b: TrackAnalysis) -> Double {
        let c = Camelot.compatibility(a.key, b.key)
        guard a.key != nil, b.key != nil else { return c }
        let conf = min(1, min(a.keyConfidence, b.keyConfidence) * 2)
        return 0.5 + (c - 0.5) * conf
    }

    /// Curva objetivo normalizada 0...1 en la posición relativa x (0...1).
    static func arc(_ a: SetPlanner.EnergyArc, _ x: Double) -> Double {
        switch a {
        case .steady:
            return 0.5
        case .rising:
            return 0.15 + 0.85 * x
        case .warmUpPeakCoolDown:
            let peak = 0.7
            if x <= peak { return 0.25 + 0.75 * (x / peak) }
            return 1.0 - 0.45 * ((x - peak) / (1 - peak))
        }
    }

    // MARK: - Búsqueda

    @inline(__always) func e(_ u: Int, _ v: Int) -> Double { edge[u * n + v] }
    @inline(__always) func pl(_ t: Int, _ p: Int) -> Double { place[t * n + p] }

    func totalCost(_ o: [Int]) -> Double {
        var c = 0.0
        for k in 0..<o.count {
            c += pl(o[k], k)
            if k + 1 < o.count { c += e(o[k], o[k + 1]) }
        }
        return c
    }

    /// Voraz desde varios inicios + mejora local; se queda con el mejor.
    func solve(fixedFirst: Int?, seed: UInt64?) -> [Int] {
        var rng: SplitMix64? = seed.map { SplitMix64(seed: $0) }

        var starts: [Int] = []
        if let f = fixedFirst {
            starts = [f]
        } else {
            let count = n <= 150 ? min(n, 4) : 1
            var scored: [(Int, Double)] = []
            scored.reserveCapacity(n)
            for t in 0..<n {
                let noise = (rng?.nextUnit() ?? 0) * Self.jitter
                scored.append((t, pl(t, 0) + noise))
            }
            scored.sort { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
            if rng != nil {
                // Con semilla (modo aleatorio): arranques al azar entre la mejor mitad
                // para empezar, no siempre los mismos, así cada sesión suena distinta.
                var pool = scored.prefix(max(count, (n + 1) / 2)).map { $0.0 }
                starts = []
                while starts.count < count, !pool.isEmpty {
                    let k = Int(rng!.next() % UInt64(pool.count))
                    starts.append(pool.remove(at: k))
                }
            } else {
                starts = scored.prefix(count).map { $0.0 }
            }
        }

        let lo = fixedFirst == nil ? 0 : 1
        var found: [(order: [Int], cost: Double)] = []
        for s in starts {
            var order = greedy(start: s, rng: &rng)
            improve(&order, lo: lo)
            found.append((order, totalCost(order)))
        }
        let bestCost = found.map(\.cost).min() ?? 0
        if rng != nil {
            // Cualquiera de las buenas (hasta un 15 % peor que la mejor), elegida por la semilla.
            let good = found.filter { $0.cost <= bestCost + abs(bestCost) * Self.randomSlack + 1e-12 }
            return good[Int(rng!.next() % UInt64(good.count))].order
        }
        return found.first { $0.cost <= bestCost + 1e-12 }?.order ?? []
    }

    /// Construcción voraz: en cada posición, la siguiente más barata.
    func greedy(start: Int, rng: inout SplitMix64?) -> [Int] {
        var used = [Bool](repeating: false, count: n)
        var order: [Int] = [start]
        order.reserveCapacity(n)
        used[start] = true
        var cur = start
        for p in 1..<n {
            var bestJ = -1
            var bestC = Double.infinity
            for j in 0..<n where !used[j] {
                let noise = (rng?.nextUnit() ?? 0) * Self.jitter
                let c = e(cur, j) + pl(j, p) + noise
                if c < bestC { bestC = c; bestJ = j }
            }
            used[bestJ] = true
            order.append(bestJ)
            cur = bestJ
        }
        return order
    }

    /// 2-opt (invertir tramos) + reubicación de una canción, con ventana limitada.
    func improve(_ order: inout [Int], lo: Int) {
        guard n - lo >= 2 else { return }
        let window = n <= 100 ? n : 40
        let maxPasses = n <= 150 ? 30 : 8
        for _ in 0..<maxPasses {
            var improved = false

            for i in lo..<(n - 1) {
                let jMax = min(n - 1, i + window)
                for j in (i + 1)...jMax where reversalDelta(order, i, j) < -1e-9 {
                    order[i...j].reverse()
                    improved = true
                }
            }

            for a in lo..<n {
                let bLo = max(lo, a - window)
                let bHi = min(n - 1, a + window)
                for b in bLo...bHi where b != a {
                    if moveDelta(order, a, b) < -1e-9 {
                        let x = order.remove(at: a)
                        order.insert(x, at: b)
                        improved = true
                    }
                }
            }

            if !improved { break }
        }
    }

    /// Cambio de coste al invertir o[i...j].
    func reversalDelta(_ o: [Int], _ i: Int, _ j: Int) -> Double {
        var old = 0.0, new = 0.0
        if i > 0 { old += e(o[i - 1], o[i]); new += e(o[i - 1], o[j]) }
        if j < n - 1 { old += e(o[j], o[j + 1]); new += e(o[i], o[j + 1]) }
        for k in i..<j {
            old += e(o[k], o[k + 1])
            new += e(o[k + 1], o[k])
        }
        for k in i...j {
            old += pl(o[k], k)
            new += pl(o[k], i + j - k)
        }
        return new - old
    }

    /// Cambio de coste al mover o[a] a la posición b.
    func moveDelta(_ o: [Int], _ a: Int, _ b: Int) -> Double {
        let x = o[a]
        var old = 0.0, new = 0.0
        if a < b {
            // antes: p, x, o[a+1] … o[b], q   después: p, o[a+1] … o[b], x, q
            if a > 0 { old += e(o[a - 1], x); new += e(o[a - 1], o[a + 1]) }
            old += e(x, o[a + 1])
            new += e(o[b], x)
            if b < n - 1 { old += e(o[b], o[b + 1]); new += e(x, o[b + 1]) }
            old += pl(x, a); new += pl(x, b)
            for k in (a + 1)...b {
                old += pl(o[k], k)
                new += pl(o[k], k - 1)
            }
        } else {
            // antes: p, o[b] … o[a-1], x, q   después: p, x, o[b] … o[a-1], q
            if b > 0 { old += e(o[b - 1], o[b]); new += e(o[b - 1], x) }
            new += e(x, o[b])
            old += e(o[a - 1], x)
            if a < n - 1 { old += e(x, o[a + 1]); new += e(o[a - 1], o[a + 1]) }
            old += pl(x, a); new += pl(x, b)
            for k in b...(a - 1) {
                old += pl(o[k], k)
                new += pl(o[k], k + 1)
            }
        }
        return new - old
    }
}

/// PRNG determinista (SplitMix64).
struct SplitMix64: Sendable {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniforme en [0, 1).
    mutating func nextUnit() -> Double {
        Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }
}
