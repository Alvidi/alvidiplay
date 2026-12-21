import Foundation

/// Cómo quiere el usuario que pinche el DJ: el ambiente y los efectos de las mezclas.
public struct DJStyle: Codable, Hashable, Sendable {

    /// ¿Qué te apetece?
    public enum Mood: String, Codable, CaseIterable, Sendable {
        case calm       // Tranquilo
        case party      // Fiesta
        case rising     // Subiendo: la energía siempre al alza
        case mixed      // Variado
    }

    public var mood: Mood
    /// Mezclas largas (32 beats) con el cambio de graves bien marcado.
    public var longMixes: Bool
    /// La que entra lo hace tapada (filtro) y se va abriendo.
    public var filterIn: Bool
    /// La que sale se despide con eco.
    public var echoOut: Bool
    /// Subida de tensión antes del cambio: la que sale se va afinando y sube un poco.
    public var riser: Bool
    /// Cortes al ritmo: en canciones rápidas, entrar de golpe en la parte fuerte.
    public var beatCuts: Bool

    public init(mood: Mood = .mixed, longMixes: Bool = false, filterIn: Bool = false,
                echoOut: Bool = false, riser: Bool = false, beatCuts: Bool = false) {
        self.mood = mood; self.longMixes = longMixes; self.filterIn = filterIn
        self.echoOut = echoOut; self.riser = riser; self.beatCuts = beatCuts
    }

    /// Lo que trae cada ambiente de serie (luego se puede cambiar).
    public static func preset(_ mood: Mood) -> DJStyle {
        switch mood {
        case .calm:   DJStyle(mood: .calm, longMixes: true, filterIn: true)
        case .party:  DJStyle(mood: .party, longMixes: false, filterIn: true, echoOut: true, riser: true, beatCuts: true)
        case .rising: DJStyle(mood: .rising, longMixes: false, filterIn: true, riser: true)
        case .mixed:  DJStyle(mood: .mixed, filterIn: true, echoOut: true)
        }
    }

    /// El orden del set según el ambiente.
    public var energyArc: SetPlanner.EnergyArc {
        switch mood {
        case .calm: .steady
        case .party: .warmUpPeakCoolDown
        case .rising: .rising
        case .mixed: .warmUpPeakCoolDown
        }
    }
}
