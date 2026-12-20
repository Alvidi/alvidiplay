import Foundation

/// Utilidades de la rueda Camelot para mezcla armónica.
public enum Camelot {

    /// Compatibilidad armónica entre dos tonalidades: 0 = perfecta … 1 = choca.
    /// nil en cualquiera de las dos = neutral (0.5).
    public static func compatibility(_ a: CamelotKey?, _ b: CamelotKey?) -> Double {
        guard let a, let b else { return 0.5 }
        // pasos hacia arriba en la rueda (0...11) y distancia circular (0...6)
        let up = (((b.number - a.number) % 12) + 12) % 12
        let dist = min(up, 12 - up)
        let sameMode = a.isMajor == b.isMajor

        if sameMode {
            switch dist {
            case 0: return 0.0                     // misma tonalidad
            case 1: return 0.1                     // vecino ±1
            case 2: return up == 2 ? 0.35 : 0.45   // +2 = subida de energía
            default: return up == 7 ? 0.45 : 1.0   // +7 = subida de semitono
            }
        } else {
            switch dist {
            case 0: return 0.15                    // relativa mayor/menor
            case 1: return 0.55                    // diagonal
            default: return 1.0
            }
        }
    }

    /// Parsea "8A", "12B"… Devuelve nil si el texto no es válido.
    public static func parse(_ text: String) -> CamelotKey? {
        let s = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard let last = s.last, last == "A" || last == "B",
              let num = Int(s.dropLast()), (1...12).contains(num) else { return nil }
        return CamelotKey(number: num, isMajor: last == "B")
    }
}
