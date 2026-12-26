import AVFoundation
import Foundation
import ImageIO

/// Pruebas del motor. Usan archivos creados en el momento y un descargador de mentira: no salen a internet.
@MainActor
enum SelfTest {
    private static var failures = 0
    private static func check(_ ok: Bool, _ what: String) {
        print((ok ? "bien   " : "FALLA  ") + what)
        if !ok { failures += 1 }
    }
    private static func wait(_ seconds: Double = 15, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if done() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
        return done()
    }
    private static func tracks(_ url: URL, _ type: AVMediaType) async -> Int {
        (try? await AVURLAsset(url: url).loadTracks(withMediaType: type).count) ?? -1
    }

    static func run() async -> Bool {
        let fm = FileManager.default
        let box = fm.temporaryDirectory.appendingPathComponent("AlvidiPlay-pruebas-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: box) }
        do {
            try fm.createDirectory(at: box, withIntermediateDirectories: true)
            links()
            problems()
            check(DownloadTool.isNewer("2026.08.19", than: "2026.07.04"), "versión nueva")
            check(DownloadTool.isNewer("2026.08.19.1", than: "2026.08.19"), "versión con número detrás")
            check(!DownloadTool.isNewer("2026.08.19", than: "2026.08.19"), "misma versión")
            check(MediaFinisher.safeName("../AC/DC: \"Hola\"\n") == "-AC-DC- \"Hola\"-", "nombre de archivo seguro")
            check(MediaFinisher.safeName(String(repeating: "ñ", count: 400)).utf8.count <= 200, "nombre largo")

            let samples = box.appendingPathComponent("muestras")
            try fm.createDirectory(at: samples, withIntermediateDirectories: true)
            try makeAudio(samples.appendingPathComponent("a.m4a"), seconds: 2)
            try makeAudio(samples.appendingPathComponent("a.wav"), seconds: 2, wav: true)
            try makePicture(samples.appendingPathComponent("c.jpg"))
            try await makeVideo(samples.appendingPathComponent("v.mp4"), seconds: 2)
            try await downloads(box, samples)
            try await playback(box)
            equalizer()
            guesses()
            repeated()
            listing()
            await repeatedSaved(box, samples)
            await habits(box, samples)
            try appleMusic()
            try await appleMusicCalm(box)
            try await loudness(box)
            try await links(box, samples)
            try await folders(box, samples)
            try await editing(box, samples)
        } catch { check(false, "error inesperado: \(error)") }
        print(failures == 0 ? "TODO BIEN" : "\(failures) FALLOS")
        return failures == 0
    }

    /// «AlvidiPlay youtube ENLACE CARPETA»: prueba los tres modos con YouTube de verdad, con el yt-dlp instalado.
    static func youtube(_ link: String, _ folder: String) async -> Bool {
        let library = Library(fixedRoot: URL(fileURLWithPath: folder, isDirectory: true))
        let down = Downloader(library: library, tool: DownloadTool())
        check(down.tool.status == .ready, "yt-dlp instalado (\(down.tool.version ?? "?"))")
        for mode in DownloadMode.allCases { check(down.add(link, mode: mode) == 1, "acepta el enlace: \(mode.label)") }
        check(await wait(300) { down.jobs.allSatisfy { !$0.active } }, "terminan")
        for job in down.jobs {
            check(job.state == .done, "\(job.mode.label): \(job.state) «\(job.title)»")
            if !job.log.isEmpty { print(job.log) }
        }
        _ = await wait { library.tracks.count >= 3 }
        for t in library.tracks {
            let art = await ArtworkStore.shared.image(for: t, pixels: 600)
            print("\(t.id) | \(t.title) | \(t.artist) | \(clockText(t.duration)) | sonido \(await tracks(t.url, .audio)) vídeo \(await tracks(t.url, .video)) | carátula \(art.map { "\($0.width)x\($0.height)" } ?? "no")")
        }
        return failures == 0
    }

    private static func links() {
        let id = "dQw4w9WgXcQ"
        for good in ["https://www.youtube.com/watch?v=\(id)&list=PL1&t=3s", "youtu.be/\(id)?si=x", "https://music.youtube.com/watch?v=\(id)",
                     "https://m.youtube.com/shorts/\(id)", "https://www.youtube.com/live/\(id)"] {
            check(YouTubeLink.id(good) == id, "enlace \(good)")
        }
        for bad in ["https://youtube.com.malo.es/watch?v=\(id)", "https://vimeo.com/1", "--exec", "https://www.youtube.com/playlist?list=PL1", "hola"] {
            check(YouTubeLink.id(bad) == nil, "rechaza \(bad)")
        }
        check(YouTubeLink.ids(in: "youtu.be/\(id)\nyoutu.be/\(id) youtu.be/aaaaaaaaaaa").count == 2, "varios enlaces sin repetir")
    }

    private static func problems() {
        check(.from("ERROR: [youtube] x: nsig extraction failed") == DownloadProblem.youtubeChanged, "detecta cambio de YouTube")
        check(.from("ERROR: unable to download video data: HTTP Error 403: Forbidden") == DownloadProblem.youtubeChanged, "detecta 403")
        check(.from("ERROR: [youtube] x: Private video. please report this issue") == DownloadProblem.unavailable, "detecta vídeo privado")
        check(.from("ERROR: [youtube] x: This video is unavailable") == DownloadProblem.unavailable, "detecta vídeo que no existe")
        check(.from("ERROR: Failed to resolve 'www.youtube.com'") == DownloadProblem.network, "detecta sin conexión")
        check(.from("ERROR: Sign in to confirm you’re not a bot") == DownloadProblem.blocked, "detecta bloqueo")
    }

    private static func downloads(_ box: URL, _ samples: URL) async throws {
        let fm = FileManager.default
        // Imita a yt-dlp: mismas opciones, mismas líneas y mismos archivos.
        let fake = box.appendingPathComponent("yt-dlp")
        let script = """
        #!/bin/sh
        while [ $# -gt 0 ]; do case "$1" in -f) F="$2"; shift;; -P) D="$2"; shift;; --) U="$2"; shift;; esac; shift; done
        case "$U" in *roto0000000) echo "ERROR: [youtube] nsig extraction failed" >&2; exit 1;; *freno000000) echo "ERROR: Sign in to confirm you're not a bot" >&2; exit 1;; *lento000000) exec sleep 60;; esac
        echo "ALVIDI-TITULO|Canción / de prueba"
        case "$F" in *bestvideo*) cp "$MUESTRAS/v.mp4" "$D/137.mp4"; echo "ALVIDI-AVANCE|50|100|NA"; echo "ALVIDI-AVANCE|100|100|NA";; esac
        case "$F" in *bestaudio*) cp "$MUESTRAS/a.m4a" "$D/140.m4a"; echo "ALVIDI-AVANCE|1|100|NA"; echo "ALVIDI-AVANCE|100|100|NA";; esac
        echo '{"title":"Canción / de prueba","uploader":"Alvidi - Topic"}' > "$D/140.info.json"
        """
        try script.replacingOccurrences(of: "$MUESTRAS", with: samples.path).write(to: fake, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let root = box.appendingPathComponent("Biblioteca")
        let library = Library(fixedRoot: root)
        check(Library.isFolder(root.appendingPathComponent("Música")) && Library.isFolder(root.appendingPathComponent("Vídeo")), "crea Música y Vídeo")
        let down = Downloader(library: library, tool: DownloadTool(binary: fake))
        check([0, 2, 3, 9, 10].map(down.pause(after:)) == [5, 5, 20, 20, 60], "con muchas en cola descansa más entre una y otra")
        down.rest = 0.2; down.midRest = 0.2; down.longRest = 0.2
        for mode in DownloadMode.allCases { down.add("youtu.be/aaaaaaaaaaa", mode: mode) }
        check(await wait { down.jobs.allSatisfy { !$0.active } }, "terminan las tres descargas")
        for j in down.jobs where j.state != .done { check(false, "\(j.mode.label): \(j.state) \(j.log)") }
        check(await wait { library.tracks.count == 3 }, "la biblioteca ve los tres archivos (ve \(library.tracks.count))")

        let song = root.appendingPathComponent("Música/Canción - de prueba - Alvidi.m4a")
        let film = root.appendingPathComponent("Vídeo/Canción - de prueba - Alvidi.mp4")
        let mute = root.appendingPathComponent("Vídeo/Canción - de prueba - Alvidi (sin sonido).mp4")
        let counts = [await tracks(song, .audio), await tracks(song, .video), await tracks(film, .audio), await tracks(film, .video),
                      await tracks(mute, .audio), await tracks(mute, .video)]
        check(counts == [1, 0, 1, 1, 0, 1], "cada modo guarda las pistas que toca \(counts)")
        check(library.music.first?.title == "Canción / de prueba" && library.tracks.allSatisfy { $0.artist == "Alvidi" }, "título y autor dentro del archivo")

        down.add("youtu.be/roto0000000", mode: .audio)
        check(await wait { down.youtubeChanged && down.tool.updateAvailable }, "avisa de que YouTube ha cambiado y hace falta actualizar")
        await down.updateAndRetry()
        check(!down.tool.updateAvailable, "actualizar quita el aviso de versión")
        check(down.jobs.first?.active == true, "al actualizar repite lo que había fallado")
        check(await wait { down.youtubeChanged && !down.tool.updateAvailable }, "si sigue fallando con la última, avisa sin ofrecer actualizar")
        down.add("youtu.be/lento000000", mode: .audio)
        check(await wait { down.jobs.first?.state == .downloading }, "empieza la lenta")
        if let id = down.jobs.first?.id { down.cancel(id) }
        down.add("youtu.be/aaaaaaaaaaa", mode: .audio)
        check(await wait { down.jobs.first?.state == .done }, "tras cancelar sigue con la siguiente")
        check(!down.youtubeChanged, "el aviso se quita cuando vuelve a funcionar")
        check(await wait { library.music.count == 2 }, "no pisa un archivo con el mismo nombre")

        down.rest = 0.2; down.longRest = 0.2; down.cooldowns = [1.5]
        down.add("youtu.be/freno000000", mode: .audio)
        check(await wait { down.pausedUntil != nil && down.jobs.first?.state == .waiting }, "si YouTube frena, la cola espera sin perder la descarga")
        check(await wait { if case .failed(.blocked) = down.jobs.first?.state { return true } else { return false } }, "reintenta sola y, si sigue frenado, lo dice: \(down.jobs.first.map { "\($0.state) \($0.log)" } ?? "") pausa \(String(describing: down.pausedUntil))")
        let again = Downloader(library: library, tool: DownloadTool(binary: fake))
        check(await wait { again.jobs.count == down.jobs.count && again.jobs.first?.video == "freno000000" }, "el historial sigue ahí al volver a abrir")

        // Si una se da por fallida por el freno, las demás no van detrás de golpe.
        down.cooldowns = [30]
        down.add("youtu.be/freno000000 youtu.be/roto0000000", mode: .audio)
        check(await wait { down.jobs.dropFirst().first?.state == .failed(.blocked) }, "la frenada se da por fallida")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        check(down.jobs.first?.state == .waiting && down.pausedUntil != nil, "y la siguiente de la cola espera")
        down.resumeNow()
        check(await wait { down.jobs.first?.state == .failed(.youtubeChanged) }, "«Probar ya» sigue con ella")

        // Meter y quitar archivos a mano, como desde el Finder.
        let hand = root.appendingPathComponent("Música/a mano.m4a")
        try fm.copyItem(at: samples.appendingPathComponent("a.m4a"), to: hand)
        check(await wait { library.music.contains { $0.title == "a mano" } }, "ve un archivo metido a mano")
        try fm.removeItem(at: hand)
        check(await wait { !library.music.contains { $0.title == "a mano" } }, "ve que se ha quitado")
    }

    private static func groups() {
        let names = ["Dragon ball GT", "Dragon Ball GT", "Dragon Ball GT", "Dragon Ball Z", "Pokémon", "Arcane", "Secret Level", "Star Wars", "Star Trek", "", "Space Jam"]
        let tracks = names.enumerated().map { n, g in Track(id: "\(n)", url: URL(fileURLWithPath: "/\(n).m4a"), kind: .music, title: "\(n)", artist: "", album: g, duration: 1, added: .now) }
        let all = Groups.all(in: tracks), worlds = Groups.worlds(all).map(\.name)
        func count(_ g: String) -> Int? { all.first { $0.id == Groups.key(g) }?.count }
        check(count("Dragon Ball") == 4 && count("dragonball gt") == 3 && count("Dragon Ball Z") == 1 && all.contains { $0.name == "Dragon Ball GT" }, "junta los grupos del mismo mundo \(all.map { "\($0.name) \($0.count)" })")
        check(worlds == ["Arcane", "Dragon Ball", "Pokémon", "Secret Level", "Space Jam", "Star Trek", "Star Wars"] || worlds == ["Arcane", "Dragon ball", "Pokémon", "Secret Level", "Space Jam", "Star Trek", "Star Wars"], "no junta lo que no tiene que ver \(worlds)")
        check(Groups.belongs("DragonBall Z", to: "Dragon Ball") && !Groups.belongs("Dragon Ball", to: "Dragon Ball Z") && !Groups.belongs("Dragon Balls", to: "Dragon Ball"), "Z entra en Dragon Ball y no al revés")
    }

    /// Meter archivos del Mac y tener los vídeos en otra carpeta.
    private static func folders(_ box: URL, _ samples: URL) async throws {
        let fm = FileManager.default, root = box.appendingPathComponent("Carpetas"), films = box.appendingPathComponent("Mis vídeos"), from = box.appendingPathComponent("Fuera")
        try fm.createDirectory(at: films, withIntermediateDirectories: true)
        try fm.createDirectory(at: from.appendingPathComponent("Disco/Cara B"), withIntermediateDirectories: true)
        let song = from.appendingPathComponent("suelta.m4a"), clip = from.appendingPathComponent("clip.mp4"), text = from.appendingPathComponent("nota.txt")
        try fm.copyItem(at: samples.appendingPathComponent("a.m4a"), to: song)
        try fm.copyItem(at: samples.appendingPathComponent("a.wav"), to: from.appendingPathComponent("Disco/Cara B/dentro.wav"))
        try fm.copyItem(at: samples.appendingPathComponent("v.mp4"), to: clip)
        try Data("hola".utf8).write(to: text)
        try Data("portada".utf8).write(to: from.appendingPathComponent("Disco/portada.jpg"))
        let library = Library(fixedRoot: root)
        do { try library.useVideoFolder(root.appendingPathComponent("Música/Vídeos")); check(false, "no deja mezclar las carpetas") } catch { check(library.videoRoot == nil, "no deja mezclar las carpetas") }
        try library.useVideoFolder(films)
        let r = await library.importFiles([song, from.appendingPathComponent("Disco"), clip, text])
        check(r.copied == 3 && r.odd == ["nota.txt"] && r.failed.isEmpty && r.ids == ["Música/suelta.m4a", "Música/dentro.wav", "Vídeo/clip.mp4"], "copia lo arrastrado y dice lo que no vale \(r)")
        check(fm.fileExists(atPath: films.appendingPathComponent("clip.mp4").path) && !fm.fileExists(atPath: root.appendingPathComponent("Vídeo/clip.mp4").path) && fm.fileExists(atPath: song.path), "el vídeo va a su carpeta y el original se queda")
        check(await wait { library.tracks.count == 3 } && library.videos.first?.url.path.hasPrefix(films.path) == true, "y salen en la biblioteca")
        let again = await library.importFiles([song, films.appendingPathComponent("clip.mp4")])
        check(again.copied == 0 && again.there == 2 && again.ids == ["Música/suelta.m4a", "Vídeo/clip.mp4"], "no copia dos veces lo mismo \(again)")
        if let v = library.videos.first {
            let added = v.added, list = library.addPlaylist("Con vídeo", items: [v.id])
            let new = try await library.edit(v, tags: .init(title: "Otro", artist: "", album: ""))
            check(new.id == "Vídeo/Otro.mp4" && fm.fileExists(atPath: films.appendingPathComponent("Otro.mp4").path), "editar un vídeo de la otra carpeta")
            let away = box.appendingPathComponent("Desconectado")
            try fm.moveItem(at: films, to: away); library.rescan(after: 0)
            check(await wait { library.videos.isEmpty } && library.ready && library.music.count == 2, "sin el disco de los vídeos, la música sigue")
            try fm.moveItem(at: away, to: films); library.rescan(after: 0)
            check(await wait { library.videos.count == 1 } && library.videos.first?.added == added && library.playlists.first { $0.id == list }.map { library.tracks(in: $0).count } == 1, "y al volver está todo como estaba")
        }
        try library.useVideoFolder(nil)
        check(await wait { library.videos.isEmpty } && library.music.count == 2 && fm.fileExists(atPath: films.appendingPathComponent("Otro.mp4").path), "volver a la de siempre no borra nada")
    }

    /// El enlace de YouTube de cada canción: se guarda al bajarla y sigue ahí después de editarla.
    private static func links(_ box: URL, _ samples: URL) async throws {
        let root = box.appendingPathComponent("Enlaces"), page = YouTubeLink.page("jNQXAC9IVRw")
        let library = Library(fixedRoot: root)
        for (file, mode, folder) in [("a.m4a", DownloadMode.audio, "Música"), ("v.mp4", .videoOnly, "Vídeo")] {
            _ = try await MediaFinisher.finish([samples.appendingPathComponent(file)], mode: mode, info: .init(title: "Enlazada", artist: "", source: page), into: root.appendingPathComponent(folder))
        }
        check(await wait { library.tracks.count == 2 } && library.tracks.allSatisfy { $0.youtube == "jNQXAC9IVRw" }, "guarda el enlace de YouTube en canciones y vídeos")
        for t in library.tracks {
            let new = try await library.edit(t, tags: .init(title: "Otra", artist: "Alguien", album: "Grupo"))
            check(new.youtube == "jNQXAC9IVRw", "el enlace sigue al editar (\(t.kind.rawValue))")
        }
        let fresh = Library(fixedRoot: root)
        check(await wait { fresh.tracks.count == 2 } && fresh.tracks.allSatisfy { $0.youtube == "jNQXAC9IVRw" && $0.title == "Otra" }, "y sigue dentro del archivo")
        let stays = ["https://www.youtube.com/watch?v=a", "https://music.youtube.com/", "https://accounts.google.com/x", "https://accounts.google.es/x", "https://consent.youtube.com/m"]
        let leaves = ["https://example.com/", "https://youtube.com.malo.com/", "https://accounts.google.malo.com/", "https://notyoutube.com/", "file:///etc/hosts", "javascript:alert(1)"]
        for u in stays + leaves { check(Browser.stays(URL(string: u)!) == stays.contains(u), "YouTube se queda en la app y lo demás no: \(u)") }
    }

    private static func editing(_ box: URL, _ samples: URL) async throws {
        let fm = FileManager.default
        check(TagEditor.split("Queen – Bohemian Rhapsody (Official Video Remastered) | Canal") ?? ("", "") == ("Queen", "Bohemian Rhapsody"), "separa artista y canción")
        groups()
        check(TagEditor.split("Sin guion") == nil, "no separa si no hay guion")
        let root = box.appendingPathComponent("Editar")
        let library = Library(fixedRoot: root)
        try fm.copyItem(at: samples.appendingPathComponent("a.m4a"), to: root.appendingPathComponent("Música/uno.m4a"))
        try fm.copyItem(at: samples.appendingPathComponent("v.mp4"), to: root.appendingPathComponent("Vídeo/dos (sin sonido).mp4"))
        try fm.copyItem(at: samples.appendingPathComponent("a.wav"), to: root.appendingPathComponent("Música/tres.wav"))
        check(await wait { library.tracks.count == 3 }, "lee los tres")
        guard let one = library.tracks.first(where: { $0.title == "uno" }), let two = library.videos.first,
              let three = library.tracks.first(where: { $0.title == "tres" }) else { return }
        let list = library.addPlaylist("Mi lista", items: [one.id, two.id, three.id])

        check(library.tracks.allSatisfy { abs($0.added.timeIntervalSinceNow) < 120 }, "fecha en que se añadió")

        let player = Player(remote: false)
        player.volume = 0
        player.play(one, in: [one])
        _ = await wait(5) { player.clock.time > 0.2 }
        let picture = try Data(contentsOf: samples.appendingPathComponent("c.jpg"))
        let a = try await library.edit(one, tags: .init(title: "Canción", artist: "AC/DC", album: "Disco"), art: .replace(picture))
        player.replace(one.id, with: a)
        let b = try await library.edit(two, tags: .init(title: "Clip", artist: "Grupo", album: "Disco"), art: .replace(picture))
        let c = try await library.edit(three, tags: .init(title: "Onda", artist: "Grupo", album: "Disco"))
        check([a, b, c].map(\.id) == ["Música/Canción - AC-DC.m4a", "Vídeo/Clip - Grupo (sin sonido).mp4", "Música/Onda - Grupo.wav"], "el archivo cambia de nombre \([a, b, c].map(\.id))")
        check(!fm.fileExists(atPath: one.url.path) && !fm.fileExists(atPath: two.url.path), "no deja el archivo viejo")
        let t = player.clock.time
        check(await wait(4) { player.clock.time > t + 0.3 || player.clock.time >= 1.9 || !player.playing }, "sigue sonando mientras se edita")
        player.stop()

        // Otra biblioteca nueva sobre la misma carpeta: lo que se lee viene de los archivos, no de la memoria.
        let fresh = Library(fixedRoot: root)
        check(await wait { fresh.tracks.count == 3 }, "tres tras volver a abrir")
        check(Set(fresh.tracks.map { $0.title + "|" + $0.artist + "|" + $0.album }) == ["Canción|AC/DC|Disco", "Clip|Grupo|Disco", "Onda|Grupo|Disco"],
              "los datos están guardados \(fresh.tracks.map(\.tags))")
        check(fresh.playlists.first?.id == list && fresh.playlists.first.map { fresh.tracks(in: $0).count } == 3, "la lista sigue a los archivos renombrados")
        check(fresh.tracks.first { $0.title == "Canción" }?.added == one.added, "editar no cambia la fecha en que se añadió")
        func find(_ text: String) -> Set<String> { Set(matching(text, fresh.tracks).map(\.title)) }
        check(find("acdc") == ["Canción"] && find("cancion") == ["Canción"] && find("GRU") == ["Clip", "Onda"] && find("onda grupo") == ["Onda"]
              && find("disc").count == 3 && find("nada").isEmpty
              && find("cansion") == ["Canción"] && find("gurpo") == ["Clip", "Onda"] && find("cancoin") == ["Canción"] && find("xyz").isEmpty && find("perro").isEmpty, "el buscador encuentra trozos, sin acentos ni signos")
        check({
            let name = SortOrder(column: .title, up: true), back = name.pressed(.title)
            return name.sorted(fresh.tracks).map(\.title) == ["Canción", "Clip", "Onda"] && back.sorted(fresh.tracks).map(\.title) == ["Onda", "Clip", "Canción"]
                && name.pressed(.added) == .init(column: .added, up: false) && SortOrder(rawValue: back.rawValue) == back
                && SortOrder.cycle(nil, .title) == name && SortOrder.cycle(name, .title) == back && SortOrder.cycle(back, .title) == nil
        }(), "ordena")
        guard let song = fresh.tracks.first(where: { $0.title == "Canción" }), let clip = fresh.videos.first else { return }
        check(await ArtworkStore.shared.image(for: song, pixels: 100) != nil, "carátula nueva")
        check(abs(song.duration - one.duration) < 0.1 && abs(clip.duration - two.duration) < 0.1, "misma duración")
        let bare = try await fresh.edit(song, tags: .init(title: "canción", artist: "AC/DC", album: ""), art: .remove)
        check(bare.url.lastPathComponent == "canción - AC-DC.m4a", "sin grupo, solo canción y artista")
        check(await ArtworkStore.shared.image(for: bare, pixels: 100) == nil, "carátula quitada")
        let upper = try await fresh.edit(bare, tags: .init(title: "Canción", artist: "AC/DC", album: ""))
        check(upper.url.lastPathComponent == "Canción - AC-DC.m4a", "cambia solo una mayúscula sin añadir un 2")
        try await oldNames(fresh, list)
        fresh.update(list) { $0.items.reverse() }
        fresh.removePlaylist(list)
        check(Library(fixedRoot: root).playlists.isEmpty, "borrar la lista")
        let left = try fm.contentsOfDirectory(atPath: root.appendingPathComponent("Música").path).filter { $0.hasPrefix(".") }
        check(left.isEmpty, "no deja restos \(left)")
    }

    /// Una biblioteca con los nombres de antes («Artista - Canción» o con el grupo al final) pasa a los de ahora sin perder listas ni fechas.
    private static func oldNames(_ now: Library, _ list: UUID) async throws {
        let fm = FileManager.default
        let old = now.root!.deletingLastPathComponent().appendingPathComponent("Antigua")
        try fm.copyItem(at: now.root!, to: old)
        let data = old.appendingPathComponent(".alvidiplay/biblioteca.json")
        var text = try String(contentsOf: data, encoding: .utf8)
        for (new, before) in [("Canción - AC-DC.m4a", "AC-DC - Canción.m4a"), ("Onda - Grupo.wav", "Onda - Grupo - Disco.wav")] {
            try fm.moveItem(at: old.appendingPathComponent("Música/" + new), to: old.appendingPathComponent("Música/" + before))
            text = text.replacingOccurrences(of: new, with: before)
        }
        // Este lo puso el usuario a su manera.
        try fm.moveItem(at: old.appendingPathComponent("Vídeo/Clip - Grupo (sin sonido).mp4"), to: old.appendingPathComponent("Vídeo/el mío.mp4"))
        text = text.replacingOccurrences(of: "Clip - Grupo (sin sonido).mp4", with: "el mío.mp4")
        try text.write(to: data, atomically: true, encoding: .utf8)
        let untouched = Library(fixedRoot: old)
        check(await wait(15, until: { untouched.tracks.count == 3 }) && untouched.tracks.contains { $0.id == "Música/AC-DC - Canción.m4a" }, "sin permiso no cambia ningún nombre")
        try Data(#"{"Música/AC-DC - Canción.m4a": {"count": 3, "last": 0}}"#.utf8).write(to: old.appendingPathComponent(".alvidiplay/escuchas.json"))
        try Data().write(to: old.appendingPathComponent(".alvidiplay/nombres-al-abrir"))
        let library = Library(fixedRoot: old)
        check(await wait { library.tracks.count == 3 }, "lee la biblioteca antigua")
        let items = library.playlists.first { $0.id == list }?.items ?? []
        check(items == ["Música/Canción - AC-DC.m4a", "Vídeo/el mío.mp4", "Música/Onda - Grupo.wav"] && library.tracks.map(\.id).sorted() == items.sorted(), "pone los nombres de ahora \(items)")
        let plays = (try? JSONSerialization.jsonObject(with: Data(contentsOf: old.appendingPathComponent(".alvidiplay/escuchas.json")))) as? [String: Any]
        check(plays?["Música/Canción - AC-DC.m4a"] != nil && plays?["Música/AC-DC - Canción.m4a"] == nil, "las escuchas siguen a los nombres nuevos")
        check(library.tracks.first { $0.title == "Onda" }?.album == "Disco" && library.tracks.allSatisfy { t in now.tracks.contains { $0.title == t.title && $0.added == t.added } }, "conserva datos y fechas")
    }

    /// «AlvidiPlay nombres COPIA»: abre una copia de una biblioteca y enseña cómo quedan archivos y listas.
    static func names(_ path: String) async -> Bool {
        let library = Library(fixedRoot: URL(fileURLWithPath: path))
        guard await wait(15, until: { !library.tracks.isEmpty }) else { return false }
        for t in library.tracks { print(t.id, "|", t.title, "|", t.artist, "|", t.album) }
        for p in library.playlists { print(p.name, library.tracks(in: p).map(\.title)) }
        return true
    }

    private static func playback(_ box: URL) async throws {
        let library = Library(fixedRoot: box.appendingPathComponent("Biblioteca"))
        check(await wait { library.tracks.count == 4 }, "vuelve a leer la biblioteca")
        let player = Player(remote: false)
        player.volume = 0
        let list = library.tracks
        guard list.count == 4 else { return }
        player.play(list[0], in: list)
        check(await wait(6) { player.clock.time > 0.3 }, "reproduce")
        check(await wait(8) { player.index == 1 && player.playing }, "pasa sola a la siguiente")
        player.pause()
        player.toggleShuffle()
        check(player.current?.id == list[1].id && player.queue.count == 4, "aleatorio no cambia lo que suena")
        player.toggleShuffle()
        check(player.queue == list, "quitar aleatorio recupera el orden")
        player.forget(list[0].id)
        check(player.current?.id == list[1].id && player.queue.count == 3, "quitar una anterior no cambia lo que suena")
        player.stop()
    }

    private static func crossfade(_ songs: [Track], equalized: Bool = false) async {
        let player = Player(remote: false)
        if equalized { let s = Equalizer.solve(EqualizerStore.Mode.rock.curve!, spectrum: nil); player.soundFor = { _ in s }; print("       con ecualizador:") }
        // Fundido: la siguiente entra antes de que acabe la otra y, al terminar, queda sola a su volumen.
        if songs.count >= 2 {
            player.volume = 0.01; player.fadeSeconds = { 3 }
            player.play(songs[0], in: songs)
            let before = player.av
            check(await wait(10) { player.fading }, "empieza el fundido")
            check(player.index == 1 && player.av !== before && before.rate > 0 && player.clock.time < 1, "suenan las dos a la vez")
            var loudest: Float = 0, lowest: Float = 1
            while player.fading { let v = hypot(player.av.volume, player.fadingVolume); loudest = max(loudest, v); lowest = min(lowest, v); try? await Task.sleep(nanoseconds: 50_000_000) }
            check(loudest < 0.0106 && lowest > 0.0094, "sin baches de volumen \(lowest) \(loudest)")
            check(player.av.volume == 0.01 && before.currentItem == nil && player.playing && player.index == 1, "queda sola la nueva")
            player.play(songs[0], in: songs)
            check(await wait(10) { player.fading }, "otro fundido")
            player.pause()
            check(!player.fading && player.av.rate == 0 && player.av.volume == 0.01, "pausar a mitad no deja nada sonando")
            player.fadeSeconds = { 0 }; player.volume = 0; player.stop()
        } else { check(false, "faltan canciones para el fundido") }
    }

    private static func guesses() {
        func song(_ title: String, _ artist: String, _ group: String) -> Track {
            let name = "Música/" + title + ".m4a"
            return Track(id: name, url: URL(fileURLWithPath: "/nada/" + name), kind: .music, title: title, artist: artist, album: group, duration: 60, added: .distantPast)
        }
        let mine = [song("A", "John Williams", "Star Wars"), song("B", "John Williams", "Star Wars"), song("C", "John Williams", "Star Wars"), song("D", "Samuel Kim Music", "Arcane"), song("E", "Otro", "Dragon Ball GT")]
        func say(_ s: Guess.Source, _ title: String, _ artist: String, _ group: String, _ what: String, among: [Track]? = nil) {
            let t = Guess.tags(s, among: among ?? mine)
            check(t == .init(title: title, artist: artist, album: group), "propone \(what)" + (t == .init(title: title, artist: artist, album: group) ? "" : ": \(t)"))
        }
        say(.init(title: "Duel", channel: "Un canal", tags: ["star", "wars", "score"]), "Duel", "John Williams", "Star Wars", "el grupo por las etiquetas y su artista de siempre")
        say(.init(title: "Star Wars Trap Remix", channel: "Trap Nation", tags: ["star wars"]), "Star Wars Trap Remix", "Trap Nation", "Star Wars", "el canal si es una versión")
        say(.init(title: "Linkin Park - Numb (Official Music Video) [4K]", channel: "Linkin Park", tags: ["numb"]), "Numb", "Linkin Park", "", "artista y canción, sin inventar grupo")
        say(.init(title: "Disposal Unit", channel: "X - Topic", track: "Disposal Unit", artist: "Jesper Kyd", album: "Darktide (Original Soundtrack)"), "Disposal Unit", "Jesper Kyd", "Darktide", "el grupo por la banda sonora")
        say(.init(title: "Test Drive (How to Train Your Dragon Theme)", channel: "Pianista"), "Test Drive", "Pianista", "How to Train Your Dragon", "un grupo nuevo", among: [])
        say(.init(title: "Hit 'Em High", channel: "DJ", tags: ["a", "b", "c", "d", "dragon ball gt busta"]), "Hit 'Em High", "DJ", "", "nada por una etiqueta suelta")
        say(.init(title: "", channel: ""), "", "", "", "nada sin datos")
    }

    private static func song(_ title: String, _ artist: String = "", seconds: Double = 200, youtube: String? = nil, kind: Track.Kind = .music, file: String? = nil) -> Track {
        let name = (kind == .music ? "Música/" : "Vídeo/") + (file ?? title) + (kind == .music ? ".m4a" : ".mp4")
        return Track(id: name, url: URL(fileURLWithPath: "/nada/" + name), kind: kind, title: title, artist: artist, youtube: youtube, duration: seconds, added: .distantPast)
    }

    /// Canciones que parecen la misma.
    private static func repeated() {
        func ids(_ g: [Duplicates.Group]) -> [[String]] { g.map { $0.tracks.map(\.title).sorted() } }
        let a = song("ARCANE- Goodbye", seconds: 251, file: "a"), b = song("ARCANE- Goodbye", seconds: 252.5, file: "b")
        check(ids(Duplicates.find([a, b])) == [["ARCANE- Goodbye", "ARCANE- Goodbye"]], "dos «ARCANE- Goodbye» son repetidas")
        let c = song("Goodbye (Official Video)", "Arcane - Topic", seconds: 250)
        check(Duplicates.find([a, c]).count == 1, "da igual dónde vaya el artista, mayúsculas, signos y «(Official Video)»")
        check(Duplicates.find([song("Canción", "Él", seconds: 100), song("cancion", "", seconds: 102)]).count == 1, "sin artista, con el mismo nombre")
        check(Duplicates.find([song("Goodbye", "Arcane", seconds: 200), song("Goodbye", "Adele", seconds: 200)]).isEmpty, "mismo nombre de otro artista no")
        check(Duplicates.find([song("Goodbye", "Arcane", seconds: 200), song("Goodbye", "Arcane", seconds: 210, file: "x")]).isEmpty, "con otra duración no")
        check(Duplicates.find([song("Uno", seconds: 100, youtube: "dQw4w9WgXcQ"), song("Otro", seconds: 300, youtube: "dQw4w9WgXcQ")]).first?.reason == "Del mismo vídeo de YouTube", "mismo vídeo de YouTube")
        check(Duplicates.find([song("Uno", youtube: "dQw4w9WgXcQ"), song("Uno", youtube: "dQw4w9WgXcQ", kind: .video)]).isEmpty, "una canción y su vídeo no")
        check(Duplicates.find([song("Hola"), song("Hola (2)", file: "h2"), song("hola!", file: "h3")]).first?.tracks.count == 3, "tres juntas en un grupo")
        check(Duplicates.find([a, b], apart: [Duplicates.pair(b.id, a.id)]).isEmpty, "«No son repetidas» se respeta")
    }

    /// El listado para Excel o Numbers.
    private static func listing() {
        var t = song("Hola, \"mundo\"", "Yo; tú", seconds: 125, youtube: "dQw4w9WgXcQ", file: "hola")
        t.added = Date(timeIntervalSince1970: 0)
        let v = song("Vídeo", kind: .video)
        let csv = Listing.csv([t, v], playlists: [.init(name: "Fiesta", items: [t.id, t.id]), .init(name: "Otra", items: [t.id])], timeZone: TimeZone(identifier: "UTC")!)
        let lines = csv.dropFirst().components(separatedBy: "\r\n")
        check(csv.hasPrefix("\u{FEFF}"), "el listado empieza con la marca UTF-8")
        check(lines.first == "Canción;Artista;Tipo;Duración;Listas;Código de YouTube;Enlace de YouTube;Archivo;Añadida", "columnas del listado")
        check(lines.count > 1 && lines[1] == "\"Hola, \"\"mundo\"\"\";\"Yo; tú\";música;2:05;\"Fiesta, Otra\";dQw4w9WgXcQ;https://www.youtube.com/watch?v=dQw4w9WgXcQ;/nada/Música/hola.m4a;1970-01-01 00:00", "fila con comas, comillas y listas: \(lines.count > 1 ? lines[1] : "")")
        check(lines.count > 2 && lines[2].hasPrefix("Vídeo;;vídeo;3:20;;;;"), "un vídeo sin YouTube ni listas")
        check(Listing.field("a\nb") == "\"a\nb\"" && Listing.field("normal") == "normal", "saltos de línea entre comillas")
    }

    /// «No son repetidas» se guarda con la biblioteca, y al quedarse con una, ocupa el sitio de la otra en las listas.
    private static func repeatedSaved(_ box: URL, _ samples: URL) async {
        let root = box.appendingPathComponent("repetidas"), library = Library(fixedRoot: root)
        for n in ["Goodbye", "Goodbye (2)", "Otra"] { try? FileManager.default.copyItem(at: samples.appendingPathComponent("a.m4a"), to: root.appendingPathComponent("Música/\(n).m4a")) }
        library.rescan()
        guard await wait(until: { library.tracks.count == 3 }) else { return check(false, "faltan canciones para las repetidas") }
        let repeats = Repeats(library: library)
        repeats.refresh()
        let found = repeats.groups.map { $0.tracks.map(\.id).sorted() }
        check(found == [["Música/Goodbye (2).m4a", "Música/Goodbye.m4a"]], "encuentra las repetidas de la carpeta \(found)")
        let list = library.addPlaylist("Lista", items: ["Música/Goodbye (2).m4a", "Música/Otra.m4a", "Música/Goodbye.m4a"])
        library.replaceInPlaylists("Música/Goodbye (2).m4a", with: "Música/Goodbye.m4a")
        check(library.playlists.first { $0.id == list }?.items == ["Música/Goodbye.m4a", "Música/Otra.m4a"], "la que se queda ocupa su sitio en las listas")
        if let g = repeats.groups.first { repeats.notRepeated(g) }
        check(repeats.groups.isEmpty, "«No son repetidas» las quita")
        let again = Repeats(library: library)
        again.refresh()
        check(again.groups.isEmpty && !again.apart.isEmpty, "y se recuerda")
    }

    /// Escuchas, ideas y orden de lo descargado.
    private static func habits(_ box: URL, _ samples: URL) async {
        let root = box.appendingPathComponent("habitos"), library = Library(fixedRoot: root)
        for n in ["uno", "dos", "tres"] { try? FileManager.default.copyItem(at: samples.appendingPathComponent("a.m4a"), to: root.appendingPathComponent("Música/\(n).m4a")) }
        library.rescan()
        guard await wait(until: { library.tracks.count == 3 }), let one = library.tracks.first(where: { $0.title == "uno" }), let two = library.tracks.first(where: { $0.title == "dos" }),
              let three = library.tracks.first(where: { $0.title == "tres" }) else { return check(false, "faltan canciones") }
        let listening = Listening(library: library), player = Player(remote: false)
        player.volume = 0; player.heard = { listening.add($0) }
        player.play(one, in: [one])
        check(await wait(6) { listening.plays[one.id] != nil }, "apunta lo que se escucha")
        player.stop()
        player.play(two, in: [two]); player.seek(to: 1.7)
        _ = await wait(1.5) { false }
        check(listening.plays[two.id] == nil && listening.plays[one.id]?.count == 1, "saltar por la canción no cuenta")
        player.stop()
        listening.add(one); listening.add(two, at: Date().addingTimeInterval(60))
        check(Taste.recent(library.tracks, listening.plays).map(\.id) == [two.id, one.id] && Taste.favorites(library.tracks, listening.plays).map(\.id) == [one.id], "recientes y favoritas")
        do {
            // Se guardan todas las fechas, sin recortar.
            let start = Date().addingTimeInterval(-700 * 3600)
            for i in 0..<600 { listening.add(three, at: start.addingTimeInterval(Double(i) * 3600)) }
            check(listening.plays[three.id]?.count == 600 && listening.plays[three.id]?.times?.count == 600, "no se recortan las fechas de escucha")
            check(Listening(library: library).plays[three.id]?.times?.count == 600, "y se guardan todas")
        }
        do {
            // Un miércoles a las ocho de la tarde, en Madrid, con semanas de lunes a domingo.
            var cal = Taste.calendar; cal.timeZone = TimeZone(identifier: "Europe/Madrid")!
            func at(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 12) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: h))! }
            let now = at(2027, 3, 10, 20), d = 86_400.0
            let p: [String: Listening.Plays] = [
                one.id: .init(count: 4, last: now.addingTimeInterval(-d), times: [-40, -40, -40, -1].map { now.addingTimeInterval($0 * d) }),
                two.id: .init(count: 2, last: now.addingTimeInterval(-d), times: [-2, -1].map { now.addingTimeInterval($0 * d) })
            ]
            let week = Taste.top(library.tracks, p, .week, now: now, calendar: cal), ever = Taste.top(library.tracks, p, .ever, now: now, calendar: cal)
            check(week.map(\.track.id) == [two.id, one.id] && week.map(\.plays) == [2, 1] && week.allSatisfy { $0.move == .new }, "tu top de la semana")
            check(ever.map(\.track.id) == [one.id, two.id] && ever.map(\.move) == [.same, .new], "tu top de siempre, con lo que sube")
            check(Taste.summary(library.tracks, p, [], .week, now: now, calendar: cal).seconds == 3 * (library.tracks.first { $0.id == one.id }?.duration ?? 0), "tiempo escuchando")
            // Listas automáticas, con canciones de mentira: fechas y escuchas a medida.
            func song(_ name: String, _ days: Double, _ kind: Track.Kind = .music) -> Track {
                Track(id: name, url: one.url, kind: kind, title: name, artist: "", duration: 1, added: now.addingTimeInterval(-days * d))
            }
            let fresh = song("nueva", 2), mid = song("media", 40), old = song("vieja", 300), never = song("nunca", 200), loved = song("querida", 400)
            let video = song("vídeo", 1, .video)
            let all = [fresh, mid, old, never, loved, video]
            let q: [String: Listening.Plays] = [
                fresh.id: .init(count: 1, last: now.addingTimeInterval(-d)),
                old.id: .init(count: 2, last: now.addingTimeInterval(-90 * d)),
                loved.id: .init(count: 9, last: now.addingTimeInterval(-70 * d)),
                video.id: .init(count: 20, last: now)
            ]
            check(Taste.smart(.recent, all, q, now: now).map(\.id) == ["nueva", "media", "nunca", "vieja", "querida"], "añadidas hace poco, sin vídeos")
            check(Taste.smart(.most, all, q, now: now).map(\.id) == ["querida", "vieja", "nueva"], "las más escuchadas")
            check(Taste.smart(.forgotten, all, q, now: now).map(\.id) == ["querida", "vieja", "nunca"], "las que hace tiempo que no suenan")

            // Estadísticas, con canciones de mentira y escuchas a medida.
            func tune(_ name: String, _ artist: String, _ kind: Track.Kind = .music) -> Track {
                Track(id: name, url: one.url, kind: kind, title: name, artist: artist, duration: 60, added: at(2025, 1, 1))
            }
            let a = tune("a", "Ana"), b = tune("b", "Bea"), c = tune("c", "Ana"), e = tune("e", "Ana"), clip = tune("clip", "Bea", .video)
            let songs = [a, b, c, e, clip]
            func heard(_ times: [Date], count: Int? = nil, last: Date? = nil) -> Listening.Plays {
                .init(count: count ?? times.count, last: last ?? times.max()!, times: times)
            }
            let s: [String: Listening.Plays] = [
                // En bucle: tres veces el 2 de mayo de 2026. Esta semana, lunes y martes por la noche.
                a.id: heard([at(2026, 5, 1, 10), at(2026, 5, 2, 10), at(2026, 5, 2, 11), at(2026, 5, 2, 12), at(2027, 3, 8, 22), at(2027, 3, 9, 22)]),
                // Tres veces este miércoles por la mañana: la ganadora de la semana.
                b.id: heard([at(2026, 6, 1, 15), at(2027, 3, 10, 9), at(2027, 3, 10, 10), at(2027, 3, 10, 11)]),
                // De antes de apuntar las fechas: cinco escuchas, todas el día de la última.
                c.id: .init(count: 5, last: at(2025, 12, 31, 23)),
                // Dos con fecha y dos sin ella (cuentan el día de la última, el martes de la semana pasada). Nueva este mes.
                e.id: heard([at(2027, 3, 1, 8), at(2027, 3, 2, 8)], count: 4),
                clip.id: heard((0..<9).map { _ in at(2027, 3, 9, 3) })
            ]
            check(Taste.years(s, now: now, calendar: cal) == [2027, 2026, 2025], "los años con escuchas")
            check(Taste.top(songs, s, .year, year: 2026, now: now, calendar: cal).map(\.track.id) == ["a", "b"], "el top de 2026")
            check(Taste.top(songs, s, .year, year: 2027, now: now, calendar: cal).map(\.track.id) == ["e", "b", "a"], "el top de 2027, sin vídeos")
            let y25 = Taste.top(songs, s, .year, year: 2025, now: now, calendar: cal)
            check(y25.map(\.track.id) == ["c"] && y25.first?.plays == 5, "las escuchas sin fecha cuentan el año de la última")
            let y26 = Taste.stats(songs, s, .year, year: 2026, now: now, calendar: cal)
            check(y26.artists.map(\.name) == ["Ana", "Bea"] && y26.artists.map(\.plays) == [4, 1], "artistas del año")
            check(y26.loop == Taste.Loop(track: a, times: 3, day: cal.startOfDay(for: at(2026, 5, 2))), "en bucle")
            check(Taste.stats(songs, s, .year, year: 2025, now: now, calendar: cal).part == nil, "sin hora apuntada no hay hora favorita")
            check(Taste.winner(songs, s, now: now, calendar: cal).map { [$0.track.id, "\($0.plays)"] } == ["b", "3"], "ganadora de la semana")
            let past = Taste.winners(songs, s, now: now, calendar: cal)
            check(past.map(\.track.id) == ["e"] && past.first?.week == at(2027, 3, 1, 0) && past.first?.plays == 4, "ganadoras de las semanas anteriores \(past.map(\.week))")
            let wk = Taste.stats(songs, s, .week, now: now, calendar: cal)
            check(wk.streak == 3 && wk.bestStreak == 3, "racha de días seguidos \(wk.streak) \(wk.bestStreak)")
            check(Taste.stats(songs, s, .ever, now: now.addingTimeInterval(2 * d), calendar: cal).streak == 0, "la racha se rompe al saltarse un día")
            // El vídeo (nueve veces de madrugada) no cuenta: las cifras son de canciones, como el top.
            check(wk.part == .morning && wk.weekday == 4, "hora y día favoritos, sin vídeos \(String(describing: wk.part)) \(String(describing: wk.weekday))")
            check(wk.plays == 5 && wk.songs == 2 && wk.seconds == 5 * 60, "escuchas, canciones y tiempo de la semana, sin vídeos")
            let ghost: [String: Listening.Plays] = s.merging(["borrada": heard([at(2027, 3, 9, 4)])]) { a, _ in a }
            let hours = StatsData.clock(songs, ghost, .week, year: 2027, now: now).hours
            check(hours.reduce(0) { $0 + $1.value } == 5, "a qué hora, sin vídeos ni canciones borradas")
            check(wk.discoveries.isEmpty && Taste.stats(songs, s, .month, now: now, calendar: cal).discoveries.map(\.id) == ["e"], "descubrimientos del mes")
            check(Taste.firstHeard(s[a.id]) == at(2026, 5, 1, 10) && Taste.firstHeard(s[c.id]) == at(2025, 12, 31, 23), "la primera vez que la escuchaste")
        }
        if let new = try? await library.edit(one, tags: .init(title: "Nueva", artist: "Alguien & Cía", album: "Mundo")) {
            check(listening.plays[new.id]?.count == 2 && listening.plays[one.id] == nil, "al cambiar el nombre no se pierden las escuchas")
            check(Listening(library: library).plays == listening.plays, "y quedan guardadas")
            var linked = new; linked.youtube = "jNQXAC9IVRw"
            let ideas = Taste.ideas([linked, two], listening.plays, turn: 3)
            check(ideas.map(\.url.absoluteString) == ["https://music.youtube.com/watch?v=jNQXAC9IVRw&list=RDAMVMjNQXAC9IVRw", "https://music.youtube.com/search?q=Mundo", "https://music.youtube.com/search?q=Alguien%20%26%20C%C3%ADa"], "ideas para descubrir \(ideas.map(\.url.absoluteString))")
            check(ideas.allSatisfy { Browser.stays($0.url) }, "que se abren dentro de la app")
        } else { check(false, "editar") }
    }

    /// Cada propuesta se hace como si esa canción aún no estuviera.
    static func proposals(_ folder: URL, _ files: [URL]) async {
        let library = Library(fixedRoot: folder)
        _ = await wait(20) { library.scanned }
        var hits = 0, total = 0
        for file in files {
            guard let source = (try? Data(contentsOf: file)).flatMap(Downloader.source) else { continue }
            let id = file.deletingPathExtension().lastPathComponent
            let mine = library.tracks.first { $0.youtube?.contains(id) == true }
            let t = Guess.tags(source, among: library.tracks.filter { $0.id != mine?.id }), alone = Guess.tags(source, among: [])
            if let mine { total += 1; if Groups.key(mine.album) == Groups.key(t.album) { hits += 1 } }
            print("YouTube:  \(source.title) | \(source.channel)\n  suyo:   \(mine?.title ?? "-") | \(mine?.artist ?? "-") | \(mine?.album ?? "-")\n  digo:   \(t.title) | \(t.artist) | \(t.album)\n  de cero: \(alone.title) | \(alone.artist) | \(alone.album)")
        }
        print("grupo acertado: \(hits) de \(total)")
    }

    private static func equalizer() {
        for m in EqualizerStore.Mode.allCases {
            guard let want = m.curve else { continue }
            let got = Equalizer.response(Equalizer.solve(want, spectrum: nil).filters)
            check(zip(want, got).allSatisfy { abs($0 - $1) < 0.5 }, "\(m.rawValue): suena la curva que se ve")
        }
        func sound(_ n: Int, _ f: (Int) -> Float) -> [Float] { (0..<n).map(f) }
        func run(_ x: [Float], _ s: Equalizer.Setting, boost: Double = 1, piece: Int = 1024) -> [Float] {
            var l = x, r = x
            let p = Equalizer.Processor()
            p.set(s, boost: boost); p.prepare(rate: 48_000)
            l.withUnsafeMutableBufferPointer { l in r.withUnsafeMutableBufferPointer { r in
                for at in stride(from: 0, to: x.count, by: piece) { p.run(l.baseAddress! + at, r.baseAddress! + at, count: min(piece, x.count - at)) }
            } }
            return l
        }
        func level(_ x: [Float]) -> Double { 20 * log10((x.suffix(24_000).reduce(0.0) { $0 + Double($1) * Double($1) } / 24_000).squareRoot()) }
        var seed: UInt64 = 7
        let noise = sound(96_000) { _ in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 23) - 1 }
        check(run(noise, .init()) == noise, "apagado no cambia ni una muestra")
        let curve = EqualizerStore.Mode.bass.curve!, s = Equalizer.solve(curve, spectrum: nil)
        for (n, hz) in [(1, 62.5), (5, 1000.0)] {
            let tone = sound(96_000) { Float(0.1 * sin(2 * .pi * hz * Double($0) / 48_000)) }
            check(abs(level(run(tone, s)) - level(tone) - curve[n] - s.trim) < 0.4, "\(hz) Hz cambia lo que toca")
        }
        let hot = run(noise, Equalizer.solve([10, 10, 10, 0, 0, 0, 0, 10, 10, 10], width: 1.2, spectrum: nil), boost: 3)
        check(hot.allSatisfy { abs($0) <= 0.892 } && hot.contains { abs($0) > 0.8 }, "nunca satura, ni pidiéndole demasiado")
        check(Equalizer.automatic(Equalizer.typical).allSatisfy { abs($0) < 0.05 }, "una canción equilibrada se queda como está")
        let dull = Equalizer.automatic(zip(Equalizer.typical, [0, 0, 0, 0, 0, -2, -5, -9, -12, -15]).map(+))
        check(dull[8] > 1.5 && dull.allSatisfy { $0 <= 4 && $0 >= -3.5 } && dull[1] < 0, "una apagada gana agudos, sin pasarse")
        var meter = Equalizer.Meter()
        for i in 0..<48_000 { let x = Float(sin(2 * .pi * 1000 * Double(i) / 48_000)); meter.add(x, x, rate: 48_000) }
        check(meter.finish().map { m in m.indices.max { m[$0] < m[$1] } == 5 && m[5] > -0.5 } ?? false, "mide bien el reparto")
        let store = EqualizerStore(defaults: nil)
        store.on = true; store.mode = .rock; store.move(0, to: 30, from: nil)
        check(store.mode == .manual && store.curve(nil)[0] == Equalizer.range && store.curve(nil)[1] == EqualizerStore.Mode.rock.curve![1], "mover una barra parte de lo que se ve")
    }

    /// El ecualizador enganchado a un reproductor de verdad.
    /// «Auto» se queda puesto al cerrar; tocar una barra lo quita y pulsarlo trae otra vez lo recomendado.
    private static func automatic(_ track: Track) {
        let box = "alvidiplay.pruebas.\(UUID().uuidString)", saved = UserDefaults(suiteName: box)!
        defer { saved.removePersistentDomain(forName: box) }
        let spectrum: [Double] = [-33, -13, -8, -5, -4, -10, -14, -22, -37, -54]
        func open() -> EqualizerStore { let s = EqualizerStore(defaults: saved); s.spectrum = { _ in spectrum }; return s }
        let a = open(); a.on = true
        let best = a.curve(track)
        check(a.mode == .auto && best.contains { $0 != 0 }, "Auto viene puesto y propone algo")
        check(open().on && open().mode == .auto, "Auto sigue puesto al volver a abrir")
        a.move(3, to: 6, from: track)
        check(a.mode == .manual && a.curve(track)[3] == 6 && a.curve(track)[8] == best[8], "tocar una barra quita Auto")
        a.mode = .auto
        check(a.curve(track) == best, "pulsar Auto trae lo recomendado")
    }

    /// Leer una exportación de la app Música y saber qué encontrado es la misma canción.
    /// La búsqueda de Apple Music con un descargador de mentira que apunta cada consulta.
    private static func appleMusicCalm(_ box: URL) async throws {
        let fm = FileManager.default, fake = box.appendingPathComponent("yt-dlp-busca"), log = box.appendingPathComponent("consultas.txt")
        try """
        #!/bin/sh
        for U in "$@"; do :; done
        echo "$U" >> "\(log.path)"
        case "$U" in *Freno*) echo "ERROR: Sign in to confirm you're not a bot" >&2; exit 1;; esac
        echo '{"entries":[{"id":"aaaaaaaaaaa","title":"Uno","artist":"Alguien","duration":100}]}'
        """.write(to: fake, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        func asked() -> Int { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").count }
        let library = Library(fixedRoot: box.appendingPathComponent("Calma")), down = Downloader(library: library, tool: DownloadTool(binary: fake))
        check(await wait { library.ready }, "Música: biblioteca lista para buscar")
        down.cooldowns = [2]
        let songs = ["Uno", "Dos", "Freno", "Tres", "Cuatro"].map { AppleMusic.Song(name: $0, artist: "Alguien", seconds: 100) }
        let work = AppleMusicImport()
        work.rest = 0.5; work.export = AppleMusic.Export(songs: songs)
        let start = Date()
        await work.search(library: library, downloader: down, tool: fake)
        check(asked() == 3 && Date().timeIntervalSince(start) >= 1, "Música: de una en una, con pausa, y si YouTube frena para sin insistir (\(asked()) consultas)")
        check(work.rows.map(\.failed) == [false, false, true, true, true] && work.problem?.contains("bajar el ritmo") == true && down.pausedUntil != nil, "Música: dice que YouTube frena y las descargas también esperan")
        await work.search(library: library, downloader: down, tool: fake)
        check(asked() == 3, "Música: mientras dura el freno no pregunta nada")
        check(await wait { down.pausedUntil == nil }, "Música: el aviso se quita solo, aunque no haya nada en cola")
        let later = AppleMusicImport()
        later.rest = 0; later.export = AppleMusic.Export(songs: Array(songs.prefix(2)))
        await later.search(library: library, downloader: down, tool: fake)
        check(asked() == 3 && later.rows.allSatisfy { $0.verdict != nil }, "Música: al abrir la app otra vez recuerda lo encontrado")
    }

    private static func appleMusic() throws {
        func t(_ id: Int, _ name: String, _ artist: String, _ ms: Int, _ extra: [String: Any] = [:]) -> (String, [String: Any]) {
            ("\(id)", ["Track ID": id, "Name": name, "Artist": artist, "Album": "Disco", "Total Time": ms].merging(extra) { $1 })
        }
        let file: [String: Any] = [
            "Tracks": Dictionary(uniqueKeysWithValues: [t(1, "Time", "Hans Zimmer", 275_000), t(2, "Bohemian Rhapsody (Remastered 2011)", "Queen", 354_000),
                                                         t(3, "Un vídeo", "Alguien", 200_000, ["Has Video": true]), t(4, "Canción de Álvaro", "Señor Ñandú", 180_000)]),
            "Playlists": [["Name": "Biblioteca", "Master": true, "Playlist Items": [["Track ID": 1]]],
                          ["Name": "Música", "Distinguished Kind": 4, "Playlist Items": [["Track ID": 1]]],
                          ["Name": "Lo mejor", "Playlist Items": [["Track ID": 2], ["Track ID": 1], ["Track ID": 3], ["Track ID": 99]]]],
        ]
        let e = try AppleMusic.read(try PropertyListSerialization.data(fromPropertyList: file, format: .xml, options: 0))
        check(e.songs.map(\.name) == ["Time", "Bohemian Rhapsody (Remastered 2011)", "Canción de Álvaro"] && e.songs[0].seconds == 275, "Música: lee las canciones, sin vídeos")
        check(e.playlists.count == 1 && e.playlists[0].name == "Lo mejor" && e.playlists[0].songs.map(\.name) == ["Bohemian Rhapsody (Remastered 2011)", "Time"], "Música: solo sus listas, en su orden")
        check((try? AppleMusic.read(Data("hola".utf8))) == nil, "Música: avisa si el archivo no es suyo")
        let txt = "Nombre\tArtista\tÁlbum\tDuración\tTipo\r...Baby One More Time\tBritney Spears\tDisco\t211\tArchivo de audio AAC\rUn clip\tAlguien\t\t100\tArchivo de vídeo MPEG-4\r"
        let l = try AppleMusic.read(txt.data(using: .utf16)!, name: "1- All")
        check(l.songs == [AppleMusic.Song(name: "...Baby One More Time", artist: "Britney Spears", album: "Disco", seconds: 211)] && l.playlists.first?.name == "1- All", "Música: lee la lista exportada como texto")
        let time = e.songs[0], queen = e.songs[1]
        let good = AppleMusic.Candidate(id: "jgyShFzdB_Q", title: "Time", artist: "Hans Zimmer", seconds: 276)
        let other = AppleMusic.Candidate(id: "6kDaf9aTXqQ", title: "Afraid of Time", artist: "Hans Zimmer", seconds: 153)
        let cover = AppleMusic.Candidate(id: "aaaaaaaaaaa", title: "Time (Piano Cover)", artist: "Alguien", seconds: 240)
        check(AppleMusic.judge(time, [other, good, cover]) == .sure(good), "Música: elige la buena entre parecidas")
        let q = AppleMusic.Candidate(id: "fJ9rUzIMcZQ", title: "Bohemian Rhapsody", artist: "Queen", seconds: 355)
        check(AppleMusic.judge(queen, [q]) == .sure(q), "Música: «Remastered 2011» no estorba")
        check(AppleMusic.judge(time, [cover]) != .sure(cover), "Música: una versión de otro no se da por buena")
        let lp = AppleMusic.Song(name: "Faint", artist: "LINKIN PARK", album: "Meteora", seconds: 162)
        let mine = [Track(id: "faint", url: URL(fileURLWithPath: "/m/Faint - Linkin Park - Linkin Park.m4a"), kind: .music, title: "Faint", artist: "", album: "Linkin Park", duration: 162, added: .now)]
        check(AppleMusic.have(lp, in: mine) && !AppleMusic.have(AppleMusic.Song(name: "Faint", artist: "Otro", seconds: nil), in: mine), "Música: la que ya tienes se salta")
        check(AppleMusic.similar(AppleMusic.Song(name: "Faint", artist: "Otro", seconds: nil), in: mine) != nil && AppleMusic.similar(AppleMusic.Song(name: "Numb", artist: "LINKIN PARK", seconds: nil), in: mine) == nil, "Música: avisa de la que se parece")
        let tribute = AppleMusic.Candidate(id: "c", title: "Faint", artist: "Linkin Park Tribute Band", seconds: 162)
        let real = AppleMusic.Candidate(id: "d", title: "Faint", artist: "Linkin Park", album: "Meteora", seconds: 163)
        check(AppleMusic.judge(lp, [tribute, real]) == .sure(real), "Música: el original antes que un tributo")
        check(AppleMusic.judge(lp, [tribute]) != .sure(tribute), "Música: un tributo nunca se marca solo")
        check(AppleMusic.judge(lp, [AppleMusic.Candidate(id: "e", title: "Faint (Live)", artist: "Linkin Park", seconds: 170)]) != .sure(real), "Música: el directo tampoco")
        check(AppleMusic.judge(lp, [AppleMusic.Candidate(id: "f", title: "Faint", artist: "Linkin Park", seconds: 200)]).isSure == false, "Música: si dura distinto, que lo mire él")
        let far = AppleMusic.Candidate(id: "b", title: "Nada que ver", artist: "Otro", seconds: 30)
        check(AppleMusic.judge(time, [far]) == .doubtful([far]) && AppleMusic.judge(time, []) == .missing, "Música: sin la oficial propone lo más parecido, sin marcar")
        check(AppleMusic.searchPage(e.songs[2]).absoluteString == "https://music.youtube.com/search?q=Se%C3%B1or%20%C3%91and%C3%BA%20Canci%C3%B3n%20de%20%C3%81lvaro#songs", "Música: busca por artista y nombre")
    }

    private static func equalizedPlayback(_ track: Track) async {
        automatic(track)
        let player = Player(remote: false), store = EqualizerStore(defaults: nil)
        player.volume = 0
        player.soundFor = { store.on ? store.setting($0) : nil }
        store.changed = { player.updateGain() }
        player.play(track, in: [track])
        _ = await wait(5) { player.clock.time > 0.2 }
        check(player.processor == nil, "apagado, ni se engancha")
        store.mode = .bass; store.on = true
        check(await wait(5) { (player.processor?.frames ?? 0) > 4000 }, "se enciende mientras suena")
        let t = player.clock.time
        check(await wait(5) { player.clock.time > t + 0.3 || !player.playing }, "y sigue sonando")
        // Una fuerte con el volumen igualado: lo baja el ecualizador y el reproductor no lo baja otra vez.
        player.volume = 0.01
        player.gainFor = { _ in 0.25 }
        player.play(track, in: [track])
        check(await wait(5) { (player.processor?.frames ?? 0) > 4000 && player.clock.time > 0.1 } && abs(player.av.volume - 0.01) < 0.0001, "el volumen de la canción lo pone el ecualizador")
        store.on = false
        let u = player.clock.time
        check(await wait(5) { player.clock.time > u + 0.2 || !player.playing }, "se apaga sin cortar")
        player.stop()
        store.on = true
        player.play(track, in: [track]); player.pause()
        _ = await wait(1) { false }
        check(player.av.rate == 0 && !player.playing, "pausar nada más empezar deja todo en silencio")
        player.stop()
    }

    /// Milisegundos desde que se pide la canción hasta que corre.
    private static func delay(_ player: Player, _ track: Track, _ list: [Track]) async -> Double {
        let from = Date()
        player.play(track, in: list)
        while player.av.currentTime().seconds < 0.01, Date().timeIntervalSince(from) < 5 { try? await Task.sleep(nanoseconds: 1_000_000) }
        return Date().timeIntervalSince(from) * 1000 - player.av.currentTime().seconds * 1000
    }
    static func starts(_ folder: URL) async {
        let library = Library(fixedRoot: folder), loudness = LoudnessStore(library: library, defaults: nil), player = Player(remote: false), store = EqualizerStore(defaults: nil)
        guard await wait(60, until: { library.scanned && loudness.pending == 0 && !library.music.isEmpty }) else { print("no ha acabado de leer la carpeta"); return }
        player.volume = 0
        store.spectrum = { loudness.level($0)?.spectrum }
        player.gainFor = { loudness.gain($0) }
        player.soundFor = { store.on ? store.setting($0) : nil }
        var off: [Double] = [], on: [Double] = []
        for round in 0..<3 { for t in library.music {
            // Unas veces antes y otras después, para que el disco no favorezca a ninguno.
            for first in round % 2 == 0 ? [false, true] : [true, false] {
                store.on = first
                let ms = await delay(player, t, library.music)
                if first { on.append(ms) } else { off.append(ms) }
                player.stop()
            }
        } }
        func text(_ all: [Double]) -> String { let s = all.sorted(); return String(format: "mitad %.0f ms, peor %.0f ms", s[s.count / 2], s.last ?? 0) }
        print("\(library.music.count) canciones, tres veces cada una"); print("sin ecualizador:", text(off)); print("con automático: ", text(on))
    }

    /// Lo que haría el automático con un archivo, medido de verdad después de pasarlo por el ecualizador.
    static func equalized(_ url: URL) async {
        guard let a = await Loudness.measure(url), let spectrum = a.spectrum else { print("sin sonido:", url.lastPathComponent); return }
        func text(_ x: [Double]) -> String { x.map { String(format: "%6.1f", $0) }.joined() }
        let curve = Equalizer.automatic(spectrum), p = Equalizer.Processor()
        p.set(Equalizer.solve(curve, spectrum: spectrum), boost: Double(a.gain))
        let b = await Loudness.measure(url, through: p)
        print(url.lastPathComponent.prefix(60)); print("  reparto", text(spectrum)); print("  curva  ", text(curve))
        print(String(format: "  volumen %.1f → %.1f LUFS, pico %.1f → %.1f dB, freno máximo %.1f dB (%.2f %% del tiempo)", a.lufs, b?.lufs ?? 0, a.peak, b?.peak ?? 0,
                     p.worst, 100 * Double(p.held) / Double(max(1, p.frames))))
    }

    /// Un tono de 1 kHz a tope en los dos lados mide 0 LUFS según la norma, así que los demás se saben de antemano.
    private static func loudness(_ box: URL) async throws {
        let root = box.appendingPathComponent("Volumen"), music = root.appendingPathComponent("Música")
        let library = Library(fixedRoot: root)
        func tone(_ name: String, db: Double, spike: Bool = false) throws {
            let file = try AVAudioFile(forWriting: music.appendingPathComponent(name), settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2])
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000 * 5)!
            buffer.frameLength = buffer.frameCapacity
            for c in 0..<2 { for i in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![c][i] = spike && i == 100_000 ? 0.5 : Float(pow(10, db / 20) * sin(2 * .pi * 1000 * Double(i) / 48_000))
            } }
            try file.write(from: buffer)
        }
        try tone("fuerte.wav", db: -6); try tone("floja.wav", db: -24); try tone("floja con golpe.wav", db: -24, spike: true)
        library.rescan()
        let store = LoudnessStore(library: library, defaults: nil)
        check(await wait(20, until: { library.tracks.count == 3 && library.tracks.allSatisfy { store.level($0) != nil } }), "mide las tres")
        func gain(_ name: String) -> Double { library.tracks.first { $0.title == name }.flatMap { store.gain($0) }.map { 20 * log10(Double($0)) } ?? .nan }
        check(abs(gain("fuerte") + 10) < 0.2, "baja la fuerte \(gain("fuerte"))")
        check(abs(gain("floja") - 8) < 0.2, "sube la floja \(gain("floja"))")
        check(abs(gain("floja con golpe") - 4.5) < 0.2, "no la sube tanto si fuera a saturar \(gain("floja con golpe"))")
        await crossfade(library.music)
        await crossfade(library.music, equalized: true)
        guard let quiet = library.tracks.first(where: { $0.title == "floja" }), let loud = library.tracks.first(where: { $0.title == "fuerte" }), let g = store.gain(quiet) else { return }
        let after = await Loudness.measure(quiet.url, gain: g)
        await equalizedPlayback(quiet)
        check(abs((after?.lufs ?? 0) - Loudness.target) < 0.2, "queda en \(after?.lufs ?? 0) LUFS")

        let player = Player(remote: false)
        player.volume = 0.5
        player.gainFor = { store.gain($0) }
        store.changed = { player.updateGain() }
        player.play(loud, in: [loud, quiet])
        check(abs(player.av.volume - 0.5 * store.gain(loud)!) < 0.001 && player.av.currentItem?.audioMix == nil, "el reproductor baja la fuerte")
        player.next()
        check(await wait(5) { player.av.currentItem?.audioMix != nil } && player.av.volume == 0.5, "y sube la floja")
        store.on = false
        check(await wait(5) { player.av.currentItem?.audioMix == nil } && player.av.volume == 0.5 && player.gain == 1, "apagado, vuelve al volumen original")
        player.stop()

        let list = library.addPlaylist("L", items: [loud.id])
        check(library.add([loud.id, quiet.id], to: list) == [loud.id] && library.playlists.first?.items == [loud.id, quiet.id], "la repetida no entra en la lista")
    }

    private static func makePicture(_ url: URL) throws {
        let c = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(red: 1, green: 0.3, blue: 0.2, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let d = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, nil)
        guard CGImageDestinationFinalize(d) else { throw MediaFinisher.Failure("sin imagen") }
    }

    private static func makeAudio(_ url: URL, seconds: Double, wav: Bool = false) throws {
        let rate = 44_100.0
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: wav ? kAudioFormatLinearPCM : kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2])
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate * seconds))!
        buffer.frameLength = buffer.frameCapacity
        for c in 0..<2 { for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][i] = 0.2 * sinf(Float(i) * 2 * .pi * 440 / Float(rate)) } }
        try file.write(from: buffer)
    }

    private static func makeVideo(_ url: URL, seconds: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MediaFinisher.Failure("sin vídeo") }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(seconds * 10) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var pixel: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixel)
            CVPixelBufferLockBaseAddress(pixel!, [])
            memset(CVPixelBufferGetBaseAddress(pixel!)!, Int32(frame * 10), CVPixelBufferGetDataSize(pixel!))
            CVPixelBufferUnlockBaseAddress(pixel!, [])
            adaptor.append(pixel!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }
}
