import AppKit

// «AlvidiPlay pruebas» comprueba el motor sin abrir ventanas ni tocar los datos del usuario.
if CommandLine.arguments.dropFirst().first == "pruebas" {
    Task { @MainActor in exit(await SelfTest.run() ? 0 : 1) }
    RunLoop.main.run()
} else if CommandLine.arguments.dropFirst().first == "mcp" {
    MCPServer.run()
} else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "youtube" {
    Task { @MainActor in exit(await SelfTest.youtube(CommandLine.arguments[2], CommandLine.arguments[3]) ? 0 : 1) }
    RunLoop.main.run()
} else if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "volumen" {
    // «AlvidiPlay volumen ARCHIVO…»: cómo suena cada uno y cómo queda igualado. Solo lee.
    Task { @MainActor in
        for path in CommandLine.arguments.dropFirst(2) {
            let url = URL(fileURLWithPath: path)
            guard let a = await Loudness.measure(url), let b = await Loudness.measure(url, gain: a.gain) else { print("sin sonido:", path); continue }
            print(String(format: "%6.1f LUFS, pico %5.1f dB → %+5.1f dB → %6.1f LUFS, pico %5.1f dB  ", a.lufs, a.peak, 20 * log10(a.gain), b.lufs, b.peak) + url.lastPathComponent)
        }
        exit(0)
    }
    RunLoop.main.run()
} else if CommandLine.arguments.count > 3, CommandLine.arguments[1] == "propuestas" {
    // «AlvidiPlay propuestas CARPETA FICHA…»: qué propondría con cada ficha de yt-dlp (.info.json). Solo lee.
    Task { @MainActor in
        await SelfTest.proposals(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true), CommandLine.arguments.dropFirst(3).map { URL(fileURLWithPath: $0) })
        exit(0)
    }
    RunLoop.main.run()
} else if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "arranque" {
    // «AlvidiPlay arranque CARPETA»: cuánto tarda en sonar cada canción, sin ecualizador y con él. En silencio.
    Task { @MainActor in await SelfTest.starts(URL(fileURLWithPath: CommandLine.arguments[2])); exit(0) }
    RunLoop.main.run()
} else if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "applemusic" {
    // «AlvidiPlay applemusic ARCHIVO.xml»: qué encontraría en YouTube Music cada canción de la exportación. No baja nada.
    Task {
        let file = URL(fileURLWithPath: CommandLine.arguments[2]); let export = try AppleMusic.read(try Data(contentsOf: file), name: file.deletingPathExtension().lastPathComponent)
        print("\(export.songs.count) canciones, listas: \(export.playlists.map { "\($0.name) (\($0.songs.count))" }.joined(separator: ", "))")
        let tool = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AlvidiPlay/yt-dlp")
        for song in export.songs.prefix(Int(CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "10") ?? 10) {
            let found = (try? await AppleMusic.search(song, tool: tool) { p, a in Data(try await CommandRunner().run(p, a).output.utf8) }) ?? []
            print(song.artist, "-", song.name, "=>", AppleMusic.judge(song, found))
        }
        exit(0)
    }
    RunLoop.main.run()
} else if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "ecualizador" {
    // «AlvidiPlay ecualizador ARCHIVO…»: qué haría el automático con cada uno y cómo queda. Solo lee.
    Task { @MainActor in
        for path in CommandLine.arguments.dropFirst(2) { await SelfTest.equalized(URL(fileURLWithPath: path)) }
        exit(0)
    }
    RunLoop.main.run()
} else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "nombres" {
    Task { @MainActor in exit(await SelfTest.names(CommandLine.arguments[2]) ? 0 : 1) }
    RunLoop.main.run()
} else if CommandLine.arguments.dropFirst().first == "arrastre" {
    // Nunca pasa a primer plano: si no, se come lo que el usuario esté escribiendo en otro programa.
    NSApplication.shared.setActivationPolicy(.prohibited)
    Task { @MainActor in exit(await DragTest.run() ? 0 : 1) }
    NSApplication.shared.run()
} else {
    AlvidiPlayApp.main()
}
