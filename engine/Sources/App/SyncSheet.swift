import SwiftUI
import UniformTypeIdentifiers

/// «Copiar mis listas a YouTube»: conectar, ver qué se va a hacer y hacerlo.
struct SyncSheet: View {
    @ObservedObject var sync: ListSync
    @ObservedObject var account: YouTubeAccount
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Copiar mis listas a YouTube").font(.title2.bold())
            if !account.ready { setUp } else if !account.connected { connect } else { work }
            if let problem { Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if account.connected, !busy { Button("Desconectar mi cuenta") { Task { await account.disconnect(); sync.reset() } } }
                Spacer()
                Button(finished ? "Cerrar" : "Cancelar", role: .cancel) { account.stopWaiting(); dismiss() }.keyboardShortcut(.cancelAction).disabled(copying)
                if case .plan(let steps) = sync.state, account.connected, steps.contains(where: { $0.changes > 0 }) {
                    Button("Copiar") { Task { await sync.copy() } }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24).frame(width: 540)
        .interactiveDismissDisabled(copying)
        .task { sync.reset(); if account.connected { await sync.look() } }
    }

    private var copying: Bool { if case .copying = sync.state { return true } else { return false } }
    private var busy: Bool { copying || sync.state == .looking }
    private var finished: Bool {
        switch sync.state { case .done: true; case .plan(let s): !s.contains { $0.changes > 0 }; default: false }
    }

    private var setUp: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Google pide preparar el permiso una vez. Es gratis y no hace falta tarjeta.").foregroundStyle(.secondary)
            step(1, "Crea un proyecto y llámalo AlvidiPlay.", "projectcreate")
            step(2, "Activa «YouTube Data API v3».", "apis/library/youtube.googleapis.com")
            step(3, "Rellena los datos de la app, con público «Externo».", "auth/overview")
            step(4, "En «Público», pulsa «Publicar aplicación».", "auth/audience")
            step(5, "Crea un cliente de tipo «Aplicación de escritorio» y descarga su archivo JSON.", "auth/clients")
            Button("Elegir el archivo de Google…", action: pick).buttonStyle(.borderedProminent).padding(.top, 4)
        }
    }

    private func step(_ n: Int, _ text: String, _ path: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.callout.bold()).foregroundStyle(.white).frame(width: 22, height: 22).background(Theme.blue, in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Link("Abrir", destination: URL(string: "https://console.cloud.google.com/" + path)!)
        }
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Se abrirá tu navegador para que Google te pida permiso. Si dice que la app no está verificada, es porque es tuya: entra en «Configuración avanzada» y sigue.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(account.waiting ? "Esperando a Google…" : "Conectar mi cuenta") {
                    problem = nil
                    Task { do { try await account.connect(); NSApp.activate(); await sync.look() } catch { problem = error.localizedDescription } }
                }
                .buttonStyle(.borderedProminent).disabled(account.waiting)
                if account.waiting { ProgressView().controlSize(.small) }
                Spacer()
                Button("Usar otro archivo de Google…", action: pick).disabled(account.waiting)
            }
        }
    }

    @ViewBuilder private var work: some View {
        switch sync.state {
        case .idle, .looking: HStack { ProgressView().controlSize(.small); Text("Mirando qué hay en tu cuenta…") }
        case .plan(let steps):
            if steps.allSatisfy({ $0.changes == 0 }) { Label("Todo está al día.", systemImage: "checkmark.circle.fill") } else {
                Text("Esto es lo que voy a hacer. Las listas serán privadas y lo demás de tu cuenta no se toca.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView { VStack(alignment: .leading, spacing: 10) { ForEach(steps) { row($0) } }.frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
        case .copying(let n, let total):
            ProgressView(value: Double(n), total: Double(max(total, 1))) { Text("Copiando \(min(n + 1, total)) de \(total)…") }
        case .done(let text): Label(text, systemImage: "checkmark.circle.fill").fixedSize(horizontal: false, vertical: true)
        case .failed(let text):
            Text(text).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Button("Volver a mirar") { Task { await sync.look() } }
        }
    }

    private func row(_ s: ListSync.Step) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.name).fontWeight(.medium)
            Text(Self.words(s)).font(.callout).foregroundStyle(.secondary)
        }
    }

    static func words(_ s: ListSync.Step) -> String {
        func songs(_ n: Int) -> String { n == 1 ? "1 canción" : "\(n) canciones" }
        var all: [String] = []
        if s.remote == nil { all.append("Crear con \(songs(s.add.count))") } else if !s.add.isEmpty { all.append("Añadir \(songs(s.add.count))") }
        if s.rename != nil { all.append("Cambiarle el nombre") }
        if !s.remove.isEmpty { all.append("Quitar \(songs(s.remove.count)) que ya no está\(s.remove.count == 1 ? "" : "n") en AlvidiPlay") }
        if s.unknown > 0 { all.append("\(songs(s.unknown)) sin enlace de YouTube no se \(s.unknown == 1 ? "puede" : "pueden") copiar") }
        return all.joined(separator: " · ")
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Usar este archivo"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try account.use(try Data(contentsOf: url)); problem = nil } catch { problem = error.localizedDescription }
    }
}
