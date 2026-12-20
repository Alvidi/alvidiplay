#if os(macOS)
import Foundation

/// Por dónde hablan los agentes con la app abierta: un enchufe de archivo que solo puede abrir este usuario del Mac.
/// No hay ningún puerto de red. Cada encargo es una línea JSON de ida y otra de vuelta.
enum AgentPort {
    static var path: String {
        ProcessInfo.processInfo.environment["ALVIDIPLAY_ENCHUFE"]
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AlvidiPlay/agentes.sock").path
    }

    private static func address(_ path: String) -> sockaddr_un? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        return a
    }

    private static func with<T>(_ a: sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var a = a
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    static func connect() -> Int32? {
        guard let a = address(path) else { return nil }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        guard with(a, { Darwin.connect(s, $0, $1) }) == 0 else { close(s); return nil }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        return s
    }

    static func send(_ data: Data, to s: Int32) -> Bool {
        var rest = (data + [10])[...]
        while !rest.isEmpty {
            let n = rest.withUnsafeBytes { write(s, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return false }
            rest = rest.dropFirst(n)
        }
        return true
    }

    static func line(from s: Int32) -> Data? {
        var all = Data(), piece = [UInt8](repeating: 0, count: 65_536)
        while all.count < 8_000_000 {
            let n = read(s, &piece, piece.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            all.append(contentsOf: piece[..<n])
            if let cut = all.firstIndex(of: 10) { return all[..<cut] }
        }
        return nil
    }

    /// Atiende encargos mientras la app está abierta. Devuelve cómo dejar de hacerlo.
    static func listen(_ answer: @escaping @Sendable (Data) async -> Data) -> (() -> Void)? {
        let path = path
        // Si ya hay otra AlvidiPlay atendiendo, no se le quita el sitio.
        if let other = connect() { close(other); return nil }
        unlink(path)
        guard let a = address(path) else { return nil }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        let mask = umask(0o177) // solo este usuario
        let bound = with(a) { Darwin.bind(s, $0, $1) }
        umask(mask)
        guard bound == 0, Darwin.listen(s, 8) == 0 else { close(s); return nil }
        let source = DispatchSource.makeReadSource(fileDescriptor: s, queue: .global())
        source.setEventHandler {
            let c = accept(s, nil, nil)
            guard c >= 0 else { return }
            var on: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
            var limit = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            DispatchQueue.global().async {
                guard let asked = line(from: c) else { close(c); return }
                Task { let back = await answer(asked); _ = send(back, to: c); close(c) }
            }
        }
        source.setCancelHandler { close(s); unlink(path) }
        source.resume()
        return { source.cancel() }
    }
}
#endif
