#if os(macOS)
import CryptoKit
import Foundation

/// El programa que sabe hablar con YouTube (yt-dlp). Va aparte de la app porque YouTube cambia cada poco
/// y así se actualiza solo esa pieza.
@MainActor
final class DownloadTool: ObservableObject {
    enum Status: Equatable { case missing, ready, working(String) }

    @Published private(set) var status: Status = .missing
    @Published private(set) var version: String?
    @Published private(set) var latest: String?
    @Published private(set) var lastError: String?

    let binary: URL
    private let defaults = UserDefaults.standard
    private let testing: Bool
    private static let versionKey = "versionDescargador", checkedKey = "ultimaRevisionDescargador", latestKey = "ultimaVersionDescargador"
    private static let release = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/"
    private static let asset = "yt-dlp_macos"

    /// `binary` solo se da en las pruebas: ni consulta GitHub ni toca los ajustes.
    init(binary: URL? = nil) {
        testing = binary != nil
        self.binary = binary ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AlvidiPlay/yt-dlp")
        if FileManager.default.isExecutableFile(atPath: self.binary.path) {
            status = .ready
            if binary == nil {
                version = defaults.string(forKey: Self.versionKey)
                latest = defaults.string(forKey: Self.latestKey)
            } else {
                version = "2026.01.01"
                latest = "2026.12.12"
            }
        }
    }

    /// Las versiones son fechas («2026.08.19»), a veces con un número detrás.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    var updateAvailable: Bool {
        guard status == .ready, let version, let latest else { return false }
        return Self.isNewer(latest, than: version)
    }

    /// Una vez al día como mucho; `force` cuando acaba de fallar una descarga.
    func checkForUpdate(force: Bool = false) async {
        guard status == .ready, !testing else { return }
        let last = defaults.object(forKey: Self.checkedKey) as? Date ?? .distantPast
        guard force || Date().timeIntervalSince(last) > 86_400 else { return }
        if let tag = try? await Self.latestTag() {
            latest = tag
            defaults.set(tag, forKey: Self.latestKey)
            defaults.set(Date(), forKey: Self.checkedKey)
        }
    }

    /// Descarga (o actualiza) yt-dlp de su página oficial y comprueba su huella antes de usarlo.
    func install() async {
        if case .working = status { return }
        if testing { version = latest; return }
        let hadOne = FileManager.default.isExecutableFile(atPath: binary.path)
        status = .working(hadOne ? "Actualizando…" : "Descargando…")
        lastError = nil
        do {
            let sums = try await Self.fetch(Self.release + "SHA2-256SUMS")
            guard let line = String(decoding: sums, as: UTF8.self).split(separator: "\n")
                .first(where: { $0.split(separator: " ").last.map(String.init) == Self.asset }),
                let expected = line.split(separator: " ").first.map(String.init) else {
                throw MediaFinisher.Failure("No encuentro la huella de seguridad de yt-dlp.")
            }
            let data = try await Self.fetch(Self.release + Self.asset)
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == expected.lowercased() else {
                throw MediaFinisher.Failure("El archivo descargado no coincide con el oficial, así que no lo he instalado.")
            }
            let folder = binary.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let fresh = folder.appendingPathComponent("yt-dlp.nuevo")
            try data.write(to: fresh, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fresh.path)
            status = .working("Comprobando…")
            let run = try await CommandRunner().run(fresh, ["--ignore-config", "--version"])
            let found = run.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard run.status == 0, !found.isEmpty else { throw MediaFinisher.Failure("yt-dlp no arranca en este Mac.") }
            if hadOne { _ = try FileManager.default.replaceItemAt(binary, withItemAt: fresh) }
            else { try FileManager.default.moveItem(at: fresh, to: binary) }
            version = found
            defaults.set(found, forKey: Self.versionKey)
            status = .ready
            await checkForUpdate(force: true)
        } catch {
            lastError = error.localizedDescription
            status = hadOne ? .ready : .missing
        }
    }

    private static func latestTag() async throws -> String {
        struct Release: Decodable { let tag_name: String }
        let data = try await fetch("https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest")
        return try JSONDecoder().decode(Release.self, from: data).tag_name
    }

    private static func fetch(_ address: String) async throws -> Data {
        var request = URLRequest(url: URL(string: address)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("AlvidiPlay", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw MediaFinisher.Failure("GitHub no responde ahora mismo. Prueba en un rato.")
        }
        return data
    }

    /// YouTube obliga a ejecutar un poco de JavaScript; yt-dlp necesita para eso Deno o Node en el Mac.
    nonisolated static func javaScriptRuntime() -> String? {
        let home = NSHomeDirectory()
        for (name, paths) in [("deno", ["/opt/homebrew/bin/deno", "/usr/local/bin/deno", home + "/.deno/bin/deno"]),
                              ("node", ["/opt/homebrew/bin/node", "/usr/local/bin/node"])] {
            if let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return "\(name):\(path)" }
        }
        return nil
    }
}

/// Lanza un programa y va dando sus líneas según salen.
final class CommandRunner: @unchecked Sendable {
    struct Result: Sendable { let status: Int32, output: String, errors: String }
    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false

    func run(_ program: URL, _ arguments: [String], onLine: (@Sendable (String) -> Void)? = nil) async throws -> Result {
        let out = Pipe(), err = Pipe()
        process.executableURL = program
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        return try await withCheckedThrowingContinuation { done in
            let group = DispatchGroup()
            let texts = Texts()
            let once = Once()
            let finish: @Sendable () -> Void = { [process] in
                if once.first() { done.resume(returning: Result(status: process.terminationStatus, output: texts.output, errors: texts.errors)) }
            }
            // El aviso de que ha acabado se pide antes de arrancar. Con `waitUntilExit` se perdía a veces y la cola se quedaba parada.
            group.enter()
            process.terminationHandler = { _ in
                group.leave()
                // Si algo que lanzó él sigue vivo con la salida abierta, no se espera para siempre.
                DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: finish)
            }
            lock.lock()
            if cancelled { lock.unlock(); group.leave(); done.resume(throwing: CancellationError()); return }
            do { try process.run() } catch { lock.unlock(); group.leave(); done.resume(throwing: error); return }
            lock.unlock()
            for (pipe, isError) in [(out, false), (err, true)] {
                DispatchQueue.global().async(group: group) {
                    var pending = Data()
                    func flush(_ line: Data) {
                        let text = String(decoding: line, as: UTF8.self)
                        texts.add(text, error: isError)
                        if !isError { onLine?(text) }
                    }
                    while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
                        pending.append(chunk)
                        while let cut = pending.firstIndex(of: 10) {
                            flush(pending[pending.startIndex..<cut])
                            pending = Data(pending[pending.index(after: cut)...])
                        }
                    }
                    if !pending.isEmpty { flush(pending) }
                }
            }
            group.notify(queue: .global(), execute: finish)
        }
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        guard process.isRunning else { return }
        process.terminate()
        // Si no hace caso, se corta del todo.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if used { return false }; used = true; return true }
    }

    private final class Texts: @unchecked Sendable {
        private let lock = NSLock()
        private var o = "", e = ""
        func add(_ line: String, error: Bool) {
            lock.lock(); defer { lock.unlock() }
            if error { e += line + "\n" } else { o += line + "\n" }
        }
        var output: String { lock.lock(); defer { lock.unlock() }; return o }
        var errors: String { lock.lock(); defer { lock.unlock() }; return e }
    }
}
#endif
