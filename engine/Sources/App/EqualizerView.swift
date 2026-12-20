import SwiftUI

/// El botón de la barra de abajo. Azul cuando está encendido.
struct EqualizerButton: View {
    @EnvironmentObject private var equalizer: EqualizerStore
    @State private var open = false
    var body: some View {
        IconButton(symbol: "slider.vertical.3", label: "Ecualizador", size: 14, active: equalizer.on) { open = true }
            .popover(isPresented: $open, arrowEdge: .top) { EqualizerPanel() }
    }
}

struct EqualizerPanel: View {
    @EnvironmentObject private var equalizer: EqualizerStore
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var loudness: LoudnessStore

    var body: some View {
        let curve = equalizer.curve(player.current), words = equalizer.words(player.current)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ecualizador").font(.headline)
                    Text(loudness.pending > 0 ? "Analizando \(loudness.pending) más…" : "Para todas las canciones").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Ecualizador", isOn: $equalizer.on).toggleStyle(.switch).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    AutoButton(on: equalizer.mode == .auto) { equalizer.mode = .auto }
                    Menu(equalizer.mode == .auto ? "Otros sonidos" : equalizer.mode.rawValue) {
                        ForEach(EqualizerStore.Mode.allCases.filter { $0 != .auto }) { m in Button(m.rawValue) { equalizer.mode = m } }
                    }
                }
                VStack(spacing: 6) {
                    HStack(spacing: 0) {
                        ForEach(curve.indices, id: \.self) { n in
                            Bar(value: curve[n], name: Self.name(n)) { equalizer.move(n, to: $0, from: player.current) }.frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 110)
                    HStack { Text("Graves"); Spacer(); Text("Medios"); Spacer(); Text("Agudos") }.font(.caption).foregroundStyle(.secondary)
                }
                if !words.isEmpty { Text(words).font(.callout).foregroundStyle(.secondary) }
                if equalizer.mode == .manual, equalizer.curve(nil).contains(where: { $0 != 0 }) { Button("Poner a cero") { equalizer.reset() } }
                Toggle(isOn: $equalizer.enhance) {
                    Text("Realce")
                    Text("Más cuerpo y más amplitud.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!equalizer.on).opacity(equalizer.on ? 1 : 0.45)
        }
        .padding(18).frame(width: 320)
        .tint(Theme.blue)
    }

    /// Azul mientras manda él. Al tocar una barra se apaga; al pulsarlo vuelve lo recomendado para cada canción.
    private struct AutoButton: View {
        let on: Bool
        let action: () -> Void
        var body: some View {
            Button(action: action) {
                Label("Auto", systemImage: "wand.and.stars").fontWeight(.semibold).foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background { if on { Capsule().fill(Theme.gradient) } else { Capsule().fill(.primary.opacity(0.1)) } }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            .help("Ajusta cada canción sola")
        }
    }

    private static func name(_ n: Int) -> String {
        let hz = Equalizer.bands[n]
        return hz >= 1000 ? "\(Int(hz / 1000)) kHz" : "\(Int(hz)) Hz"
    }

    /// Una barra que se sube y se baja. El centro es «como está».
    private struct Bar: View {
        let value: Double, name: String
        let set: (Double) -> Void
        var body: some View {
            GeometryReader { g in
                let h = g.size.height, reach = h / 2 - 7, y = h / 2 - CGFloat(value / Equalizer.range) * reach
                ZStack(alignment: .top) {
                    Capsule().fill(.primary.opacity(0.12)).frame(width: 4).frame(maxWidth: .infinity)
                    Capsule().fill(Theme.gradient).frame(width: 4, height: abs(y - h / 2)).offset(y: min(y, h / 2)).frame(maxWidth: .infinity)
                    Circle().fill(.white).shadow(radius: 2, y: 1).frame(width: 14, height: 14).offset(y: y - CGFloat(7)).frame(maxWidth: .infinity)
                }
                .animation(.snappy(duration: 0.25), value: value)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    let db = Double((h / 2 - d.location.y) / reach) * Equalizer.range
                    set(abs(db) < 0.6 ? 0 : (db * 2).rounded() / 2)
                })
            }
            .help("\(name): \(value.formatted(.number.precision(.fractionLength(0...1)).sign(strategy: .always(includingZero: false)))) dB")
            .accessibilityElement().accessibilityLabel(name).accessibilityValue("\(value.formatted(.number.precision(.fractionLength(0...1)))) decibelios")
            .accessibilityAdjustableAction { set(value + ($0 == .increment ? 1 : -1)) }
        }
    }
}
