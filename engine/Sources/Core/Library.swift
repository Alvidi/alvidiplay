import AVFoundation
import Foundation

/// La biblioteca: mira la carpeta del usuario y enseña lo que hay. No hay base de datos aparte:
/// si metes o quitas archivos desde el Finder, la lista cambia sola.
@MainActor
final class Library: ObservableObject {
    nonisolated static let musicFolder = "Música"
    nonisolated static let videoFolder = "Vídeo"
    private static let rootKey = "carpetaBiblioteca"
    private static let videoKey = "carpetaVideo"

    @Published private(set) var root: URL?
    /// Si el vídeo va en otro sitio, cuál. Sin elegir, es la carpeta «Vídeo» de al lado de la música.
    @Published private(set) var videoRoot: URL?
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var folderMissing = false
    @Published private(set) var scanning = false
    @Published private(set) var playlists: [Playlist] = []
    /// Datos de los archivos que no los pueden llevar dentro (mp3, wav, flac…).
    private var overrides: [String: Override] = [:]
    /// Cuándo entró cada archivo en la biblioteca. Se apunta la primera vez que se ve y ya no cambia aunque se edite.
    private var dates: [String: Date] = [:]

    @Published var saveError: String?
    /// Avisa de cada edición: cómo se llamaba el archivo y cómo se llama ahora (puede ser igual).
    var edited: [(String, String) -> Void] = []

    /// Ya se ha leído la carpeta entera al menos una vez.
    private(set) var scanned = false
    private let defaults: UserDefaults?
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var scanTask: Task<Void, Never>?
    private var cache: [String: (stamp: Date, size: Int, track: Track)] = [:]

    /// `fixedRoot` sirve para las pruebas: usa esa carpeta y no toca los ajustes del usuario.
    init(fixedRoot: URL? = nil) {
        if let fixedRoot {
            defaults = nil
            try? open(fixedRoot)
        } else {
            defaults = .standard
            videoRoot = UserDefaults.standard.string(forKey: Self.videoKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
            if let path = UserDefaults.standard.string(forKey: Self.rootKey) {
                let url = URL(fileURLWithPath: path, isDirectory: true)
                // Si la carpeta no está (disco sin conectar, movida…) se avisa; no se crea otra vacía en su sitio.
                if Self.isFolder(url) { try? open(url) } else { root = url; folderMissing = true }
            }
        }
    }

    var music: [Track] { tracks.filter { $0.kind == .music } }
    var videos: [Track] { tracks.filter { $0.kind == .video } }
    var ready: Bool { root != nil && !folderMissing }

    /// Usa esta carpeta como biblioteca y crea dentro «Música» y «Vídeo» si faltan.
    func open(_ folder: URL) throws {
        for name in videoRoot == nil ? [Self.musicFolder, Self.videoFolder] : [Self.musicFolder] {
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
        }
        if folder != root { scanned = false; tracks = []; cache = [:]; load(from: folder) }
        root = folder
        folderMissing = false
        defaults?.set(folder.path, forKey: Self.rootKey)
        rescan()
    }

    func retry() {
        if let root, Self.isFolder(root) { try? open(root) }
    }

    func folder(for kind: Track.Kind) -> URL? {
        if kind == .video, let videoRoot { return videoRoot }
        return root?.appendingPathComponent(kind == .music ? Self.musicFolder : Self.videoFolder, isDirectory: true)
    }

    /// Pone los vídeos en otra carpeta (nil: la de siempre). No mueve ningún archivo.
    func useVideoFolder(_ folder: URL?) throws {
        guard let root else { return }
        let usual = root.appendingPathComponent(Self.videoFolder, isDirectory: true)
        var new = folder?.standardizedFileURL
        if new?.path == usual.standardizedFileURL.path { new = nil }
        if let new {
            let a = new.resolvingSymlinksInPath().path + "/", b = root.appendingPathComponent(Self.musicFolder).resolvingSymlinksInPath().path + "/"
            guard !a.hasPrefix(b), !b.hasPrefix(a) else { throw MediaFinisher.Failure("Esa carpeta se mezcla con la de la música. Elige otra.") }
        } else {
            try FileManager.default.createDirectory(at: usual, withIntermediateDirectories: true)
        }
        videoRoot = new
        defaults?.set(new?.path, forKey: Self.videoKey)
        cache = cache.filter { !$0.key.hasPrefix(Self.videoFolder + "/") }
        rescan(after: 0)
    }

    struct Imported: Sendable { var ids: [String] = [], copied = 0, there = 0, odd: [String] = [], failed: [String] = [] }

    /// Copia archivos (o carpetas enteras) del Mac a la biblioteca: la música a su carpeta y el vídeo a la suya. Los originales no se tocan.
    func importFiles(_ urls: [URL]) async -> Imported {
        guard let music = folder(for: .music), let video = folder(for: .video) else { return Imported() }
        let done = await Task.detached { Self.copy(urls, music: music, video: video) }.value
        rescan(after: 0)
        return done
    }

    nonisolated private static func copy(_ urls: [URL], music: URL, video: URL) -> Imported {
        let fm = FileManager.default
        var done = Imported(), files: [URL] = []
        for url in urls {
            if isFolder(url) {
                let inside = fm.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                // De una carpeta solo se coge lo que se puede reproducir: las portadas y demás no son un error.
                files += (inside?.allObjects as? [URL] ?? []).filter { Track.kind(forExtension: $0.pathExtension) != nil && !isFolder($0) }
                    .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            } else { files.append(url) }
        }
        for url in files {
            guard let kind = Track.kind(forExtension: url.pathExtension) else { done.odd.append(url.lastPathComponent); continue }
            let base = kind == .music ? music : video, top = kind == .music ? musicFolder : videoFolder
            let real = url.resolvingSymlinksInPath().path, home = base.resolvingSymlinksInPath().path + "/"
            if real.hasPrefix(home) { done.there += 1; done.ids.append(top + "/" + real.dropFirst(home.count)); continue }
            let same = base.appendingPathComponent(url.lastPathComponent)
            if fm.contentsEqual(atPath: url.path, andPath: same.path) { done.there += 1; done.ids.append(top + "/" + same.lastPathComponent); continue }
            // Con nombre oculto hasta que está entero, para que no se lea a medias.
            let temp = base.appendingPathComponent(".alvidiplay-\(UUID().uuidString)")
            do {
                try fm.copyItem(at: url, to: temp)
                let final = MediaFinisher.freeURL(folder: base, name: url.deletingPathExtension().lastPathComponent, ext: url.pathExtension)
                try fm.moveItem(at: temp, to: final)
                done.copied += 1; done.ids.append(top + "/" + final.lastPathComponent)
            } catch { try? fm.removeItem(at: temp); done.failed.append(url.lastPathComponent) }
        }
        return done
    }

    func moveToTrash(_ track: Track) throws {
        try FileManager.default.trashItem(at: track.url, resultingItemURL: nil)
        tracks.removeAll { $0.id == track.id }
        dates[track.id] = nil
        rescan()
    }

    // MARK: Editar

    /// Cambia los datos de un archivo y, si se pide, también su nombre. Devuelve cómo ha quedado.
    @discardableResult
    func edit(_ track: Track, tags: TagEditor.Tags, art: TagEditor.Art = .keep, rename: Bool = true) async throws -> Track {
        let fm = FileManager.default
        let folder = track.url.deletingLastPathComponent()
        let before = try fm.attributesOfItem(atPath: track.url.path)
        var fresh: URL?
        if track.writable {
            let temp = folder.appendingPathComponent(".alvidiplay-\(UUID().uuidString)")
            do { try await TagEditor.rewrite(track.url, tags: tags, art: art, to: temp) }
            catch { try? fm.removeItem(at: temp); throw error }
            fresh = temp
        }
        // El viejo se aparta, no se borra, hasta que el nuevo está en su sitio.
        let aside = folder.appendingPathComponent(".alvidiplay-antes-\(UUID().uuidString)")
        var final = track.url
        do {
            try fm.moveItem(at: track.url, to: aside)
            let old = track.url.deletingPathExtension().lastPathComponent
            if rename {
                final = MediaFinisher.freeURL(folder: folder, name: TagEditor.fileName(tags, old: old), ext: track.url.pathExtension)
            }
            try fm.moveItem(at: fresh ?? aside, to: final)
        } catch {
            if !fm.fileExists(atPath: track.url.path) { try? fm.moveItem(at: aside, to: track.url) }
            if let fresh { try? fm.removeItem(at: fresh) }
            throw error
        }
        if fresh != nil { try? fm.removeItem(at: aside) }
        if let created = before[.creationDate] { try? fm.setAttributes([.creationDate: created], ofItemAtPath: final.path) }

        let id = track.id.split(separator: "/").dropLast().joined(separator: "/") + "/" + final.lastPathComponent
        moved(track.id, to: id)
        dates[id] = track.added
        overrides[id] = nil
        if !track.writable { overrides[id] = Override(title: tags.title, artist: tags.artist, album: tags.album) }
        save()
        edited.forEach { $0(track.id, id) }

        var changed = Track(id: id, url: final, kind: track.kind, title: tags.title, artist: tags.artist, album: tags.album,
                            youtube: track.youtube, duration: track.duration, added: track.added, modified: Date())
        if let i = tracks.firstIndex(where: { $0.id == track.id }) {
            changed.added = tracks[i].added
            tracks[i] = changed
        }
        rescan()
        return changed
    }

    /// El archivo tiene otro nombre: todo lo apuntado sobre él le sigue.
    private func moved(_ old: String, to new: String) {
        guard old != new else { return }
        dates[new] = dates.removeValue(forKey: old)
        overrides[new] = overrides.removeValue(forKey: old)
        for i in playlists.indices { playlists[i].items = playlists[i].items.map { $0 == old ? new : $0 } }
    }

    /// Si el usuario ha dicho que sí, junto a sus datos hay un archivo «nombres-al-abrir»: se hace una vez y se quita.
    /// Solo cambia los que se llaman exactamente como los ponía AlvidiPlay; los demás nombres son del usuario.
    private func renameOld(_ tracks: [Track]) -> Bool {
        guard let asked = dataFile("nombres-al-abrir"), FileManager.default.fileExists(atPath: asked.path) else { return false }
        var any = false, renames: [(String, String)] = []
        for track in tracks where !track.artist.isEmpty || !track.album.isEmpty {
            let old = track.url.deletingPathExtension().lastPathComponent
            let new = TagEditor.fileName(track.tags, old: old)
            let ours = [TagEditor.oldFileName(track.tags, old: old), TagEditor.groupFileName(track.tags, old: old), TagEditor.fileName(.init(title: track.title, artist: "", album: ""), old: old)]
            // Si ya hay otra que se llamaría igual, se queda como está: nada de «(2)» por quitar el grupo.
            guard new != old, ours.contains(old), !FileManager.default.fileExists(atPath: track.url.deletingLastPathComponent().appendingPathComponent(new + "." + track.url.pathExtension).path) else { continue }
            let target = MediaFinisher.freeURL(folder: track.url.deletingLastPathComponent(), name: new, ext: track.url.pathExtension)
            guard (try? FileManager.default.moveItem(at: track.url, to: target)) != nil else { continue }
            let id = track.id.split(separator: "/").dropLast().joined(separator: "/") + "/" + target.lastPathComponent
            moved(track.id, to: id)
            renames.append((track.id, id))
            any = true
        }
        if any {
            save()
            // Escuchas, análisis y descargas van por nombre de archivo: se pasan a los nuevos, estén ya abiertos o no.
            for name in ["escuchas.json", "volumen.json", "descargas.json"] { Self.rekey(dataFile(name), renames) }
            renames.forEach { old, new in edited.forEach { $0(old, new) } }
        }
        try? FileManager.default.removeItem(at: asked)
        return any
    }

    /// Cambia los nombres viejos por los nuevos en un archivo de datos: claves de un diccionario o el campo «file» de una lista.
    static func rekey(_ file: URL?, _ renames: [(String, String)]) {
        guard let file, let data = try? Data(contentsOf: file), var root = try? JSONSerialization.jsonObject(with: data) else { return }
        let map = Dictionary(renames, uniquingKeysWith: { a, _ in a })
        if let d = root as? [String: Any] { root = Dictionary(d.map { (map[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { a, _ in a }) }
        else if let list = root as? [[String: Any]] {
            root = list.map { j in var j = j; if let f = j["file"] as? String, let n = map[f] { j["file"] = n }; return j }
        } else { return }
        if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) { try? out.write(to: file, options: .atomic) }
    }

    // MARK: Listas

    struct Playlist: Codable, Identifiable, Equatable { var id = UUID(); var name: String; var items: [String] = [] }
    private struct Override: Codable { var title: String, artist: String, album: String }
    private struct Saved: Codable { var playlists: [Playlist], overrides: [String: Override], dates: [String: Date]? }

    func tracks(in playlist: Playlist) -> [Track] {
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return playlist.items.compactMap { byID[$0] }
    }

    @discardableResult
    func addPlaylist(_ name: String, items: [String] = []) -> UUID {
        let list = Playlist(name: name, items: items)
        playlists.append(list)
        save()
        return list.id
    }

    func update(_ id: UUID, _ change: (inout Playlist) -> Void) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&playlists[i])
        save()
    }

    /// Nunca mete dos veces la misma. Devuelve las que ya estaban.
    @discardableResult
    func add(_ ids: [String], to playlist: UUID) -> [String] {
        let there = Set(playlists.first { $0.id == playlist }?.items ?? [])
        var seen = there
        let new = ids.filter { seen.insert($0).inserted }
        if !new.isEmpty { update(playlist) { $0.items += new } }
        return ids.filter(there.contains)
    }

    /// Sube o baja una lista hasta ese puesto. El orden se guarda.
    func movePlaylist(_ id: UUID, to place: Int) {
        guard let from = playlists.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(place, 0), playlists.count - 1)
        guard to != from else { return }
        playlists.insert(playlists.remove(at: from), at: to)
        save()
    }

    func removePlaylist(_ id: UUID) { playlists.removeAll { $0.id == id }; save() }

    /// De dos repetidas, la que se queda ocupa el sitio de la otra en sus listas (sin salir dos veces).
    func replaceInPlaylists(_ old: String, with new: String) {
        guard old != new, playlists.contains(where: { $0.items.contains(old) }) else { return }
        for i in playlists.indices where playlists[i].items.contains(old) {
            var seen = Set<String>()
            playlists[i].items = playlists[i].items.map { $0 == old ? new : $0 }.filter { $0 != new || seen.insert($0).inserted }
        }
        save()
    }

    /// Aquí van las listas y el historial: una carpeta oculta junto a la música, para que viajen con ella.
    func dataFile(_ name: String, in folder: URL? = nil) -> URL? {
        (folder ?? root)?.appendingPathComponent(".alvidiplay", isDirectory: true).appendingPathComponent(name)
    }

    static func write(_ value: some Encodable, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: file, options: .atomic)
    }

    private func load(from folder: URL) {
        playlists = []; overrides = [:]; dates = [:]
        guard let file = dataFile("biblioteca.json", in: folder), let data = try? Data(contentsOf: file) else { return }
        if let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            playlists = saved.playlists
            overrides = saved.overrides
            dates = saved.dates ?? [:]
        } else {
            // Si no se entiende, se aparta en vez de pisarlo: podría recuperarse a mano.
            try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent()
                .appendingPathComponent("biblioteca-ilegible-\(Int(Date().timeIntervalSince1970)).json"))
        }
    }

    private func save() {
        guard let file = dataFile("biblioteca.json") else { return }
        do { try Self.write(Saved(playlists: playlists, overrides: overrides, dates: dates), to: file) }
        catch { saveError = error.localizedDescription }
    }

    private func applied(_ track: Track) -> Track {
        var t = track
        if let date = dates[track.id] { t.added = date }
        guard let o = overrides[track.id] else { return t }
        t.title = o.title; t.artist = o.artist; t.album = o.album
        return t
    }

    // MARK: Leer la carpeta

    func rescan(after delay: Double = 0.3) {
        guard let root else { return }
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled { return }
            await self?.scan(root)
        }
    }

    private func scan(_ root: URL) async {
        guard Self.isFolder(root) else { folderMissing = true; tracks = []; stopWatching(); return }
        scanning = true
        defer { scanning = false }
        let video = folder(for: .video) ?? root
        let listing = await Task.detached { Self.list(root, video: video) }.value
        if Task.isCancelled { return }
        watch(listing.folders)

        let known = dates
        let present = Set(listing.files.map(\.id))
        // Si el disco de los vídeos no está conectado, se guarda lo suyo para cuando vuelva.
        let noVideo = !Self.isFolder(video)
        dates = dates.filter { present.contains($0.key) || (noVideo && $0.key.hasPrefix(Self.videoFolder + "/")) }
        for file in listing.files where dates[file.id] == nil { dates[file.id] = file.arrived }
        if dates != known { save() }

        var found: [Track] = []
        var stillCopying = false
        for file in listing.files {
            if let hit = cache[file.id], hit.stamp == file.modified, hit.size == file.size {
                found.append(applied(hit.track))
                continue
            }
            let track = await Self.read(file)
            if Task.isCancelled { return }
            if let track {
                cache[file.id] = (file.modified, file.size, track)
                found.append(applied(track))
            } else if Date().timeIntervalSince(file.modified) < 30 {
                stillCopying = true
            }
        }
        // Solo al abrir, cuando todavía no suena nada ni hay cola.
        if tracks.isEmpty, !stillCopying, renameOld(found) { rescan(after: 0); return }
        tracks = found.sorted { $0.added > $1.added }
        scanned = true
        // Un archivo que todavía se está copiando no se puede leer aún: se vuelve a mirar en un momento.
        if stillCopying { rescan(after: 3) }
    }

    private struct File: Sendable {
        let id: String, url: URL, kind: Track.Kind, modified: Date, arrived: Date, size: Int
    }

    nonisolated private static func list(_ root: URL, video: URL) -> (files: [File], folders: [URL]) {
        var files: [File] = []
        var folders = [root]
        for name in [musicFolder, videoFolder] {
            let base = name == videoFolder ? video : root.appendingPathComponent(name, isDirectory: true)
            folders.append(base)
            guard let walker = FileManager.default.enumerator(atPath: base.path) else { continue }
            while let relative = walker.nextObject() as? String {
                let url = base.appendingPathComponent(relative)
                let type = walker.fileAttributes?[.type] as? FileAttributeType
                if url.lastPathComponent.hasPrefix(".") {
                    if type == .typeDirectory { walker.skipDescendants() }
                    continue
                }
                if type == .typeDirectory { folders.append(url); continue }
                guard type == .typeRegular, let kind = Track.kind(forExtension: url.pathExtension) else { continue }
                let a = walker.fileAttributes ?? [:]
                let modified = a[.modificationDate] as? Date ?? .distantPast
                files.append(File(id: name + "/" + relative, url: url, kind: kind, modified: modified,
                                  // La fecha de creación no vale: una canción copiada a mano trae la de hace años.
                                  arrived: (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
                                      ?? a[.creationDate] as? Date ?? modified,
                                  size: (a[.size] as? NSNumber)?.intValue ?? 0))
            }
        }
        return (files, folders)
    }

    nonisolated private static func read(_ file: File) async -> Track? {
        let asset = AVURLAsset(url: file.url)
        guard let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 else { return nil }
        let common = (try? await asset.load(.commonMetadata)) ?? []
        let all = (try? await asset.load(.metadata)) ?? []
        func text(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: common + all, filteredByIdentifier: id).first,
                  let value = try? await item.load(.stringValue) else { return nil }
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        }
        // En los .mp4 el autor va en una etiqueta («perf») que macOS no reconoce como autor.
        var artist = await text(.commonIdentifierArtist)
        if artist == nil { artist = await text(AVMetadataIdentifier("uiso/perf")) }
        return Track(id: file.id, url: file.url, kind: file.kind,
                     title: await text(.commonIdentifierTitle) ?? file.url.deletingPathExtension().lastPathComponent,
                     artist: artist ?? "",
                     album: await text(.commonIdentifierAlbumName) ?? "",
                     youtube: await text(.iTunesMetadataUserComment).flatMap(YouTubeLink.id),
                     duration: duration.seconds, added: file.arrived, modified: file.modified)
    }

    // MARK: Vigilar la carpeta

    private func watch(_ folders: [URL]) {
        stopWatching()
        for folder in folders {
            let fd = Darwin.open(folder.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.rescan() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            watchers.append(source)
        }
    }

    private func stopWatching() {
        watchers.forEach { $0.cancel() }
        watchers = []
    }

    nonisolated static func isFolder(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }
}
