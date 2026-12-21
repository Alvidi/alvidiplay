import AVFoundation
import AppKit
import SwiftUI

/// «AlvidiPlay arrastre --carpeta COPIA»: coge canciones de la lista y las suelta en la barra lateral sin usar el ratón.
/// Trabaja sobre la ventana de verdad, colocada fuera de la pantalla. Hay que darle una copia, nunca la biblioteca del usuario.
@MainActor
enum DragTest {
    private final class Drag: NSObject, NSDraggingInfo {
        let board: NSPasteboard, window: NSWindow
        var point: NSPoint
        init(_ b: NSPasteboard, _ w: NSWindow, _ p: NSPoint) { board = b; window = w; point = p }
        var draggingDestinationWindow: NSWindow? { window }
        var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
        var draggingLocation: NSPoint { point }
        var draggedImageLocation: NSPoint { point }
        var draggedImage: NSImage? { nil }
        var draggingPasteboard: NSPasteboard { board }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 7 }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
            var stop = ObjCBool(false)
            let found = board.readObjects(forClasses: classes, options: searchOptions) ?? []
            for (i, object) in found.enumerated() where !stop.boolValue {
                let item = (object as? NSPasteboardWriting).map(NSDraggingItem.init(pasteboardWriter:)) ?? NSDraggingItem(pasteboardWriter: "x" as NSString)
                item.draggingFrame = NSRect(x: point.x, y: point.y, width: 40, height: 40)
                block(item, i, &stop)
            }
        }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func resetSpringLoading() {}
    }

    private static func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// Altura de la primera lista en la barra lateral, contada desde arriba. Se mide al empezar: encima pueden salir listas automáticas o «Repetidas».
    private static var firstList: CGFloat = 373

    static func run() async -> Bool {
        let model = AppModel()
        guard CommandLine.arguments.contains("--carpeta") else { print("Falta --carpeta"); return false }
        let root = RootView().environmentObject(model).environmentObject(model.library).environmentObject(model.player)
            .environmentObject(model.tool).environmentObject(model.downloader).environmentObject(model.loudness).environmentObject(model.equalizer).environmentObject(model.listening)
        let window = SeenWindow(contentRect: NSRect(x: -4000, y: 0, width: 1120, height: 740), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -4000, y: 0))
        window.orderBack(nil)
        var stole = false
        var front = NSWorkspace.shared.frontmostApplication
        let mine = ProcessInfo.processInfo.processIdentifier
        let follow = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != mine { front = app }
            }
        }
        defer { NSWorkspace.shared.notificationCenter.removeObserver(follow) }
        let watch = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            // Si macOS la pone delante igualmente, se devuelve el sitio al momento a quien lo tenía.
            MainActor.assumeIsolated { stole = true; NSApp.deactivate(); front?.activate() }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        var ok = true
        func check(_ good: Bool, _ what: String) { print((good ? "bien   " : "FALLA  ") + what); ok = ok && good }
        check(model.screen == .home, "se abre en Inicio")
        await pause(1)
        // Las filas de las listas son las únicas de la barra lateral que aceptan canciones soltadas.
        let targets = all(host).filter { !$0.registeredDraggedTypes.isEmpty }.map { $0.convert($0.bounds, to: nil) }.filter { $0.minX < 260 && $0.height < 60 }
        if let top = targets.map(\.midY).max() { firstList = 740 - top }
        print("primera lista a", Int(firstList), targets.map { Int($0.midY) })
        if let i = CommandLine.arguments.firstIndex(of: "--fotos"), i + 1 < CommandLine.arguments.count { check(await home(model, window, host, URL(fileURLWithPath: CommandLine.arguments[i + 1])), "usar y descartar propuestas") }
        // Al encoger la ventana nada puede empujar hacia fuera: si algo no cabe, la barra de la izquierda se corta.
        var left: CGFloat?
        for screen in [AppModel.Screen.music, .home, .videos, .download, .options] {
            model.screen = screen
            for width in [1120.0, 860, 1000] {
                window.setContentSize(NSSize(width: width, height: 740)); await pause(0.6)
                let x = all(host).compactMap { $0 as? NSTextField }.map { $0.convert($0.bounds, to: nil).minX }.min() ?? -1
                if left == nil { left = x }
                check(abs(x - left!) < 1 && abs(host.frame.width - width) < 1, "\(screen) cabe en \(Int(width)): ocupa \(Int(host.frame.width))")
            }
        }
        window.setContentSize(NSSize(width: 1120, height: 740))
        // El ecualizador, abierto desde su botón como lo hace el usuario: la app arranca sin nada puesto y luego suena una canción.
        func equalizer(_ when: String) async {
            let at = NSPoint(x: 1017, y: 46), old = Set(NSApp.windows.map(\.windowNumber))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                if type == .leftMouseUp { NSApp.postEvent(e, atStart: false) } else { NSApp.sendEvent(e) }
            }
            await pause(1)
            let popover = NSApp.windows.first { !old.contains($0.windowNumber) && $0.isVisible }
            let toggle = popover?.contentView.map(all)?.compactMap { $0 as? NSSwitch }.first
            check(toggle != nil, "\(when): el botón abre el ecualizador")
            check(toggle?.isEnabled == true, "\(when): el interruptor se puede pulsar")
            toggle?.performClick(nil); await pause(0.5)
            check(model.equalizer.on, "\(when): y lo enciende")
            let choice = popover?.contentView.map(all)?.compactMap { $0 as? NSPopUpButton }.first
            check(choice?.isEnabled == true, "\(when): y deja elegir el sonido")
            toggle?.performClick(nil); await pause(0.3); check(!model.equalizer.on, "\(when): y lo apaga")
            popover?.close(); await pause(0.7)
        }
        if let song = model.library.music.first(where: { $0.duration > 5 }) {
            model.player.volume = 0; model.play(song, in: model.library.music); await pause(0.5); model.player.pause()
            await equalizer("con una canción")
            model.player.stop()
        }
        model.screen = .music
        await pause(2)
        for p in model.library.playlists { model.library.removePlaylist(p.id) }
        let list = model.library.addPlaylist("Prueba")
        await pause(1)
        // Con la lista ya puesta se mide dónde cae (una biblioteca nueva empieza sin listas).
        let lists = all(host).filter { !$0.registeredDraggedTypes.isEmpty }.map { $0.convert($0.bounds, to: nil) }.filter { $0.minX < 260 && $0.height < 60 }
        if let top = lists.map(\.midY).max() { firstList = 740 - top }
        print("primera lista a", Int(firstList))

        /// Pulsa en una fila, mueve el ratón y devuelve lo que se habría arrastrado. `x` es el sitio por el que se coge.
        func items(_ rows: [Int], x: CGFloat = 600, move: CGFloat = 8) async -> NSPasteboard? {
            guard let table = all(host).compactMap({ $0 as? NSTableView }).first else { print("no hay tabla"); return nil }
            table.selectRowIndexes(rows.count > 1 ? IndexSet(rows) : [], byExtendingSelection: false)
            await pause(0.3)
            let middle = table.convert(NSPoint(x: 0, y: table.rect(ofRow: rows[0]).midY), to: nil).y
            func mouse(_ type: NSEvent.EventType, _ dx: CGFloat) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: x + dx, y: middle), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            var caught: [NSPasteboardItem] = []
            DragController.shared.rehearsal = { caught = $0 }
            if move > 0 { NSApp.postEvent(mouse(.leftMouseDragged, move), atStart: false) }
            NSApp.postEvent(mouse(.leftMouseUp, move), atStart: false)
            NSApp.sendEvent(mouse(.leftMouseDown, 0))
            await pause(0.3)
            guard !caught.isEmpty else { return nil }
            let board = NSPasteboard(name: .drag)
            board.clearContents()
            board.writeObjects(caught)
            return board
        }
        func drop(_ board: NSPasteboard, fromTop y: CGFloat, x: CGFloat = 100) async {
            let drag = Drag(board, window, NSPoint(x: x, y: 740 - y))
            let targets = all(host).filter { !$0.registeredDraggedTypes.isEmpty && $0.bounds.contains($0.convert(drag.point, from: nil)) }
            for view in targets.reversed() {
                let op = view.draggingEntered(drag)
                _ = view.draggingUpdated(drag)
                await pause(0.1)
                let ready = view.prepareForDragOperation(drag), done = ready && view.performDragOperation(drag)
                if done { view.concludeDragOperation(drag); break }
                view.draggingExited(drag)
            }
            await pause(1)
        }
        func inList() -> [String] { model.library.playlists.first { $0.id == list }.map { model.library.tracks(in: $0).map(\.title) } ?? [] }

        let titles = model.library.music.map(\.title)
        guard titles.count > 4 else { print("hacen falta canciones"); return false }
        if let b = await items([2]) { await drop(b, fromTop: firstList) }
        check(inList() == [titles[2]], "una canción arrastrada entra en la lista: \(inList())")
        for x in [235.0, 262, 420, 700, 1010, 1085] { // altavoz, carátula, texto, vacío, fecha y duración
            check(await items([1], x: x) != nil, "se coge la fila por x = \(Int(x))")
        }
        check(await items([1], move: 0) == nil && model.player.current == nil, "un clic sin mover no arrastra ni reproduce")
        check(await items([1], move: 4) == nil, "un clic que tiembla 4 puntos tampoco arrastra")
        if let b = await items([0, 3]) { await drop(b, fromTop: firstList) }
        check(inList() == [titles[2], titles[0], titles[3]], "varias a la vez, en orden: \(inList())")
        if let b = await items([0]) { await drop(b, fromTop: firstList) }
        check(inList().count == 3 && model.alert?.contains("ya está en la lista") == true, "soltar una repetida no la duplica y avisa: \(model.alert ?? "")")
        if CommandLine.arguments.contains("--fotos") { await pause(1) }
        model.alert = nil
        await pause(0.5)
        // Doble clic en el nombre de la lista, en la barra lateral.
        func twice() async {
            for n in 1...2 {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 90, y: 740 - firstList), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)!)
                }
            }
            await pause(0.6)
        }
        func listName() -> String { model.library.playlists.first { $0.id == list }?.name ?? "" }
        let oldName = listName()
        await twice()
        if let editor = window.firstResponder as? NSTextView, editor.string == oldName {
            editor.selectAll(nil)
            editor.insertText("Mis juegos", replacementRange: NSRange(location: NSNotFound, length: 0))
            await pause(0.3)
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            await pause(0.5)
            check(listName() == "Mis juegos", "doble clic en la lista e Intro cambia el nombre: \(listName())")
        } else { check(false, "doble clic en la lista no deja escribir: \(String(describing: window.firstResponder))") }
        await twice()
        if let editor = window.firstResponder as? NSTextView {
            editor.insertText("otra cosa", replacementRange: NSRange(location: NSNotFound, length: 0))
            await pause(0.3)
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            await pause(0.5)
        }
        check(listName() == "Mis juegos" && !(window.firstResponder is NSTextView), "Esc lo deja como estaba")
        // Dentro de la lista: la última pasa a ser la primera.
        model.screen = .playlist(list)
        await pause(1)
        if let table = all(host).compactMap({ $0 as? NSTableView }).first, let b = await items([2]) {
            let top = table.convert(NSPoint(x: 300, y: table.rect(ofRow: 0).minY + 1), to: nil)
            await drop(b, fromTop: 740 - top.y, x: top.x)
        }
        check(inList() == [titles[3], titles[2], titles[0]], "dentro de la lista, arrastrar cambia el orden: \(inList())")
        model.screen = .music
        // Los clics de siempre: uno selecciona y dos reproducen.
        await pause(1)
        model.player.volume = 0
        if let table = all(host).compactMap({ $0 as? NSTableView }).first {
            table.selectRowIndexes([], byExtendingSelection: false)
            let spot = table.convert(NSPoint(x: 400, y: table.rect(ofRow: 2).midY), to: nil)
            func click(_ n: Int) {
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)!
                }
                NSApp.postEvent(mouse(.leftMouseUp), atStart: false)
                NSApp.sendEvent(mouse(.leftMouseDown))
            }
            click(1); await pause(0.5)
            check(table.selectedRowIndexes == [2] && model.player.current == nil, "un clic selecciona: \(Array(table.selectedRowIndexes))")
            click(1); click(2); await pause(0.5)
            check(model.player.current?.id == model.library.music.sorted { $0.added > $1.added }[2].id, "doble clic reproduce: \(model.player.current?.title ?? "nada")")
            // Con algo sonando, que es como se usa: la barra de abajo se redibuja todo el rato.
            if let long = model.library.music.max(by: { $0.duration < $1.duration }) { model.play(long, in: model.library.music) }
            // Varias a la vez: ⇧ coge desde la marcada hasta esa, ⌘ añade o quita una suelta.
            func press(_ row: Int, _ flags: NSEvent.ModifierFlags) {
                let at = table.convert(NSPoint(x: 400, y: table.rect(ofRow: row).midY), to: nil)
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                // Como una persona: suelta el botón un poco después de pulsarlo.
                let up = mouse(.leftMouseUp)
                RunLoop.main.add(Timer(timeInterval: 0.12, repeats: false) { _ in NSApp.postEvent(up, atStart: false) }, forMode: .common)
                NSApp.sendEvent(mouse(.leftMouseDown))
            }
            press(1, []); await pause(0.4)
            press(3, .shift); await pause(0.4)
            check(table.selectedRowIndexes == IndexSet(1...3), "⇧ + clic coge seguidas: \(Array(table.selectedRowIndexes))")
            if let i = CommandLine.arguments.firstIndex(of: "--fotos"), i + 1 < CommandLine.arguments.count {
                await pause(0.8); host.layoutSubtreeIfNeeded()
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]).appendingPathComponent("24-seleccion.png"))
                }
            }
            press(5, .command); await pause(0.4)
            check(table.selectedRowIndexes == IndexSet([1, 2, 3, 5]), "⌘ + clic añade una suelta: \(Array(table.selectedRowIndexes))")
            press(2, .command); await pause(0.4)
            check(table.selectedRowIndexes == IndexSet([1, 3, 5]), "⌘ + clic quita una: \(Array(table.selectedRowIndexes))")
            press(4, .control); await pause(0.4)
            check(table.selectedRowIndexes == IndexSet([1, 3, 4, 5]), "control + clic también añade una suelta: \(Array(table.selectedRowIndexes))")
            press(6, []); await pause(0.4)
            check(table.selectedRowIndexes == [6], "un clic normal deja solo esa: \(Array(table.selectedRowIndexes))")
            press(1, []); await pause(0.4)
            press(4, .shift); await pause(0.4)
            press(2, .shift); await pause(0.4)
            check(table.selectedRowIndexes == IndexSet(1...2), "⇧ + clic otra vez rehace el tramo desde la primera: \(Array(table.selectedRowIndexes))")
            press(4, .shift); await pause(0.4)
            press(3, []); await pause(0.6)
            check(table.selectedRowIndexes == [3], "un clic normal en una de las marcadas deja solo esa: \(Array(table.selectedRowIndexes))")
            // Como Alberto: marca tres con ⇧, pulsa en otro sitio y sigue eligiendo.
            func pressAt(_ at: NSPoint, _ flags: NSEvent.ModifierFlags) {
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                let up = mouse(.leftMouseUp)
                RunLoop.main.add(Timer(timeInterval: 0.12, repeats: false) { _ in NSApp.postEvent(up, atStart: false) }, forMode: .common)
                NSApp.sendEvent(mouse(.leftMouseDown))
            }
            press(1, []); await pause(0.4)
            press(3, .shift); await pause(0.4)
            let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
            NSApp.sendEvent(esc); await pause(0.5)
            check(table.selectedRowIndexes.isEmpty, "Esc quita la selección: \(Array(table.selectedRowIndexes))")
            // Clics simples seguidos, como con un ratón de verdad: el botón tarda en soltarse, la mano tiembla un poco
            // y se pincha también en los bordes de la fila. Cada uno tiene que dejar marcada solo esa.
            func human(_ row: Int, dy: CGFloat, jitter: Bool, hold: Double) {
                let r = table.rect(ofRow: row)
                let at = table.convert(NSPoint(x: 400, y: r.midY + dy * r.height / 2), to: nil)
                func mouse(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                var later = [NSEvent]()
                // Un clic firme en el trackpad se mueve hasta 4 o 5 puntos sin querer.
                if jitter { later += [mouse(.leftMouseDragged, NSPoint(x: at.x + 2, y: at.y)), mouse(.leftMouseDragged, NSPoint(x: at.x + 3.5, y: at.y + 2))] }
                later.append(mouse(.leftMouseUp, NSPoint(x: at.x + (jitter ? 3.5 : 0), y: at.y + (jitter ? 2 : 0))))
                RunLoop.main.add(Timer(timeInterval: hold, repeats: false) { _ in for e in later { NSApp.postEvent(e, atStart: false) } }, forMode: .common)
                NSApp.sendEvent(mouse(.leftMouseDown, at))
            }
            var lost: [String] = []
            let plan: [(Int, CGFloat, Bool, Double)] = [(0, 0, false, 0.08), (4, 0, true, 0.15), (2, -0.9, false, 0.05), (6, 0.9, true, 0.2), (1, 0, true, 0.02),
                                                        (5, -0.95, false, 0.3), (3, 0.95, true, 0.1), (7, 0, false, 0.06), (0, 0.5, true, 0.12), (6, 0, false, 0.04)]
            for (n, step) in plan.enumerated() {
                human(step.0, dy: step.1, jitter: step.2, hold: step.3)
                // Unos rápidos, otros con calma.
                await pause(n.isMultiple(of: 2) ? 0.35 : 0.7)
                if table.selectedRowIndexes != [step.0] { lost.append("fila \(step.0) → \(Array(table.selectedRowIndexes))") }
            }
            check(lost.isEmpty, "diez clics simples seguidos marcan cada vez la suya: \(lost)")
            table.selectRowIndexes([], byExtendingSelection: false)
            table.selectRowIndexes([], byExtendingSelection: false)
            // Y dentro de una lista, donde además se pueden mover a mano.
            model.screen = .playlist(list)
            await pause(1)
            if let inside = all(host).compactMap({ $0 as? NSTableView }).first {
                func tap(_ row: Int, _ flags: NSEvent.ModifierFlags) {
                    let at = inside.convert(NSPoint(x: 400, y: inside.rect(ofRow: row).midY), to: nil)
                    func mouse(_ type: NSEvent.EventType) -> NSEvent {
                        NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    }
                    NSApp.postEvent(mouse(.leftMouseUp), atStart: false)
                    NSApp.sendEvent(mouse(.leftMouseDown))
                }
                tap(0, []); await pause(0.4)
                tap(2, .shift); await pause(0.4)
                check(inside.selectedRowIndexes == IndexSet(0...2), "en una lista, ⇧ + clic coge seguidas: \(Array(inside.selectedRowIndexes))")
                tap(1, .command); await pause(0.4)
                check(inside.selectedRowIndexes == IndexSet([0, 2]), "en una lista, ⌘ + clic quita una: \(Array(inside.selectedRowIndexes))")
                // Como en el Finder: un clic en el hueco que queda bajo la última quita la selección, y se sigue eligiendo.
                let empty = inside.convert(NSPoint(x: 400, y: inside.rect(ofRow: inside.numberOfRows - 1).maxY + 60), to: nil)
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: empty, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                NSApp.postEvent(mouse(.leftMouseUp), atStart: false)
                NSApp.sendEvent(mouse(.leftMouseDown))
                await pause(0.5)
                let after = Array(inside.selectedRowIndexes)
                tap(0, []); await pause(0.4)
                tap(1, .shift); await pause(0.4)
                check(after.isEmpty && inside.selectedRowIndexes == IndexSet(0...1), "un clic en el hueco quita la selección (\(after)) y se sigue eligiendo: \(Array(inside.selectedRowIndexes))")
                inside.selectRowIndexes([], byExtendingSelection: false)
            } else { check(false, "no hay tabla en la lista") }
            model.screen = .music
            model.player.stop()
            await pause(1)
        }
        // Editar canción: se pulsa en el campo y se escribe, como una persona.
        for open in [false, true] { if let song = model.library.music.first {
            model.player.volume = 0
            if open { model.play(song, in: model.library.music); model.nowPlayingOpen = true; await pause(1) }
            model.sheet = .edit(song)
            await pause(1.5)
            if let sheet = window.attachedSheet, let field = all(sheet.contentView!).compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }) {
                let spot = field.convert(NSPoint(x: field.bounds.maxX - 6, y: field.bounds.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                    let e = NSEvent.mouseEvent(with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: sheet.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    if type == .leftMouseUp { NSApp.postEvent(e, atStart: false) } else { NSApp.sendEvent(e) }
                }
                await pause(0.5)
                let before = field.stringValue
                for letter in "xyz" {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                                                    context: nil, characters: String(letter), charactersIgnoringModifiers: String(letter), isARepeat: false, keyCode: 7) { NSApp.sendEvent(e) }
                    }
                }
                await pause(0.5)
                let now = (sheet.firstResponder as? NSTextView)?.string ?? field.stringValue
                print("editar: responder", String(describing: sheet.firstResponder), "key", sheet.isKeyWindow, "antes", before, "ahora", now)
                check(now.contains("xyz"), "en Editar canción se puede escribir\(open ? " (desde lo que suena)" : ""): «\(now)»")
            } else { check(false, "no se abre Editar canción con campos") }
            model.sheet = nil
            await pause(1)
            model.nowPlayingOpen = false; model.player.stop()
        } }
        // Escribe un nombre tecla a tecla y pulsa Intro, como una persona.
        model.sheet = .newPlaylist([])
        await pause(1.5)
        if let sheet = window.attachedSheet {
            for letter in "videogames" + "\r" {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    let code: UInt16 = letter == "\r" ? 36 : 0
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                                                context: nil, characters: String(letter), charactersIgnoringModifiers: String(letter), isARepeat: false, keyCode: code) {
                        if letter != "\r" || type == .keyUp || !sheet.performKeyEquivalent(with: e) { sheet.sendEvent(e) }
                    }
                }
                await pause(0.08)
            }
            await pause(1)
            check(model.library.playlists.last?.name == "videogames", "el nombre escrito se guarda entero: \(model.library.playlists.last?.name ?? "")")
        } else { check(false, "no se abre la hoja del nombre") }
        model.sheet = nil
        // Borrar pregunta antes y no toca nada hasta que se dice que sí.
        model.screen = .music
        await pause(0.8)
        if let table = all(host).compactMap({ $0 as? NSTableView }).first {
            let count = model.library.tracks.count
            window.makeFirstResponder(table)
            let r = table.rect(ofRow: 1), spot = table.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                let e = NSEvent.mouseEvent(with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                if type == .leftMouseUp { NSApp.postEvent(e, atStart: false) } else { NSApp.sendEvent(e) }
            }
            await pause(0.5)
            let back = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
            window.sendEvent(back)
            await pause(0.6)
            check(model.trashing.count == 1 && model.library.tracks.count == count && window.attachedSheet != nil, "la tecla de borrar pregunta antes: fila \(Array(table.selectedRowIndexes)), \(model.trashing.count) por borrar, aviso \(window.attachedSheet != nil)")
            model.trashing = []
            await pause(0.6)
        } else { check(false, "no hay tabla para probar el borrado") }
        // Flechas y espacio.
        if let song = model.library.music.first(where: { $0.duration > 60 }) {
            model.play(song, in: model.library.music)
            model.player.seek(to: 30); await pause(0.5)
            func key(_ code: UInt16) {
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                         context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: code)!
                NSApp.sendEvent(e)
            }
            window.makeFirstResponder(nil)
            key(124); await pause(0.3); let ahead = model.player.clock.time
            key(123); key(123); await pause(0.3); let back = model.player.clock.time
            key(49); await pause(0.2)
            check(abs(ahead - 40.8) < 1.5 && abs(back - 21.1) < 1.5 && !model.player.playing, "flechas y espacio: \(Int(ahead)) s, \(Int(back)) s")
            model.player.stop()
        }
        // Atrás y adelante.
        model.nowPlayingOpen = false; model.screen = .music; model.search = ""
        model.screen = .videos; model.screen = .playlist(list)
        model.back(); let one = model.screen; model.back(); let two = model.screen
        model.forward(); let three = model.screen
        model.search = "x"; model.back()
        check(one == .videos && two == .music && three == .videos && model.search == "" && model.screen == .videos && model.canGoForward, "atrás y adelante \(one) \(two) \(three) \(model.screen)")
        // Subir y bajar listas: de la primera a la última y vuelta, moviendo el ratón poco a poco.
        func names() -> [String] { model.library.playlists.map(\.name) }
        model.library.addPlaylist("Tercera")
        await pause(0.6)
        let before = names()
        func carry(_ y: CGFloat, by total: CGFloat) async {
            func mouse(_ type: NSEvent.EventType, _ y: CGFloat) {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 90, y: 740 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            mouse(.leftMouseDown, y)
            for i in 1...12 { mouse(.leftMouseDragged, y + total * CGFloat(i) / 12); await pause(0.02) }
            mouse(.leftMouseUp, y + total)
            await pause(0.6)
        }
        let here = model.screen
        await carry(firstList, by: 76)
        check(names() == [before[1], before[2], before[0]], "bajar una lista dos puestos: \(names())")
        await carry(firstList + 72, by: -300)
        check(names() == before, "subirla hasta arriba: \(names())")
        check(model.screen == here, "arrastrar una lista no la abre")
        check(Library(fixedRoot: model.library.root!).playlists.map(\.name) == before, "el orden de las listas se guarda")
        if let extra = model.library.playlists.last { model.library.removePlaylist(extra.id) }
        await pause(0.4)
        // ⌘F: el cursor tiene que quedar en el buscador de la lista.
        model.screen = .playlist(list)
        await pause(1)
        window.makeFirstResponder(nil)
        model.findPressed += 1
        await pause(0.5)
        if let editor = window.firstResponder as? NSTextView {
            editor.insertText("zzooo", replacementRange: NSRange(location: NSNotFound, length: 0))
            await pause(0.5)
            check(model.search.isEmpty && editor.string == "zzooo", "⌘F escribe en el buscador de la lista, no en el general")
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            await pause(0.5)
            check((window.firstResponder as? NSTextView)?.string ?? "" == "", "Esc lo limpia")
            (window.firstResponder as? NSTextView)?.insertText("zoo", replacementRange: NSRange(location: NSNotFound, length: 0))
            await pause(0.3)
        } else { check(false, "⌘F no lleva al buscador") }
        // Archivos del Finder, soltados en medio de la biblioteca y de una lista.
        if let source = model.library.music.first?.url {
            let outside = FileManager.default.temporaryDirectory.appendingPathComponent("alvidiplay-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            for (n, place) in [AppModel.Screen.music, .playlist(list)].enumerated() {
                let file = outside.appendingPathComponent("Del Finder \(n)." + source.pathExtension)
                try? FileManager.default.copyItem(at: source, to: file)
                // Distinto por dentro, para que no cuente como repetido.
                if let h = try? FileHandle(forWritingTo: file) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data([0, 0, 0, 9, 102, 114, 101, 101, UInt8(n)])); try? h.close() }
                model.search = ""; model.screen = place
                await pause(1)
                let board = NSPasteboard(name: .drag)
                board.clearContents(); board.writeObjects([file as NSURL])
                await drop(board, fromTop: 420, x: 600)
                await pause(2)
                let id = "Música/" + file.lastPathComponent
                check(model.library.tracks.contains { $0.id == id } && (model.library.playlists.first { $0.id == list }?.items.contains(id) ?? false) == (n == 1) && model.alert == nil,
                      n == 0 ? "un archivo del Finder entra en la biblioteca" : "y en una lista abierta, también en ella")
                check(FileManager.default.fileExists(atPath: file.path), "el original se queda en su sitio")
            }
            try? FileManager.default.removeItem(at: outside)
        }
        check(!NSApp.isActive, "la prueba no se queda en primer plano" + (stole ? " (lo ha devuelto)" : ""))
        if let i = CommandLine.arguments.firstIndex(of: "--fotos"), i + 1 < CommandLine.arguments.count {
            await photos(model, window, host, list, URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
        window.close()
        return ok
    }

    private static func home(_ model: AppModel, _ window: NSWindow, _ host: NSView, _ folder: URL) async -> Bool {
        func shoot(_ name: String) async {
            await pause(2)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        await shoot("20-inicio")
        window.setContentSize(NSSize(width: 1120, height: 1300)); await shoot("21-inicio-entero")
        window.setContentSize(NSSize(width: 860, height: 560)); await shoot("22-inicio-pequeno")
        window.setContentSize(NSSize(width: 1120, height: 740))
        model.screen = .download; await shoot("23-por-ordenar")
        let all = model.downloader.proposals
        if all.count > 1 {
            await model.tidy([all[0]]); model.downloader.settle(all[1].job); await pause(1)
            return model.downloader.proposals.count == all.count - 2 && model.library.tracks.contains { $0.tags == all[0].tags }
        }
        return true
    }

    /// Retrata las pantallas principales para poder revisarlas sin mirar el monitor.
    private static func photos(_ model: AppModel, _ window: NSWindow, _ host: NSView, _ list: UUID, _ folder: URL) async {
        func shoot(_ name: String, _ view: NSView? = nil) async {
            await pause(1.2)
            let view = view ?? host
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        if CommandLine.arguments.contains("--youtube") {
            func page(_ name: String) async {
                await shoot(name)
                if let image = try? await model.browser.web.takeSnapshot(configuration: nil), let tiff = image.tiffRepresentation {
                    try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + "-web.png"))
                }
                print("youtube:", name, model.browser.web.url?.absoluteString ?? "-", model.browser.video ?? "sin vídeo", model.browser.problem ?? "", (try? await model.browser.web.evaluateJavaScript("document.visibilityState")) as? String ?? "?")
            }
            model.screen = .browse; await pause(8)
            _ = try? await model.browser.web.evaluateJavaScript("[...document.querySelectorAll('button')].find(b => /Rechazar todo|Reject all/.test(b.textContent + b.ariaLabel))?.click(); 0")
            await pause(8); await page("16-youtube-music")
            if let url = URL(string: YouTubeLink.song("GBpj1tweiEM") + "&list=RDAMVMGBpj1tweiEM") { model.openYouTube(url) }
            await pause(10); print("suena:", model.browser.song ?? "nada"); await page("17-cancion")
            // Otra página mientras suena: el botón sigue siendo el de la canción.
            _ = try? await model.browser.web.evaluateJavaScript("document.querySelector('ytmusic-player-bar .next-button, ytmusic-player-bar .next-button button')?.click(); 0")
            await pause(6); print("siguiente:", model.browser.song ?? "nada", model.browser.video ?? "-")
            if let idea = Taste.ideas(model.library.tracks, model.listening.plays, turn: 0).first(where: { $0.url.path == "/search" }) { model.openYouTube(idea.url); await pause(9); await page("24-busqueda") }
            model.browser.go(.videos); await pause(8); await page("25-youtube")
            let menu = NSHostingView(rootView: GrabMenu(quality: .constant(2160), before: nil) { _ in }.environmentObject(model.tool))
            menu.appearance = NSAppearance(named: .darkAqua); menu.wantsLayer = true; menu.layer?.backgroundColor = NSColor.darkGray.cgColor
            menu.frame.size = menu.fittingSize
            window.contentView?.addSubview(menu); await shoot("18-opciones-de-bajar", menu); menu.removeFromSuperview()
            return
        }
        let keep = UserDefaults.standard.string(forKey: "ordenBiblioteca")
        model.player.volume = 0
        if let song = model.library.music.first(where: { $0.duration > 20 }) { model.play(song, in: model.library.music) }
        model.player.seek(to: 100)
        model.screen = .music; await shoot("1-musica")
        for n in 1...3 { await pause(0.4); await shoot("1-onda-\(n)") }
        do {
            func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
            let a = cpu(); await pause(5); let b = cpu()
            model.player.pause(); await pause(1)
            let c = cpu(); await pause(5); let d = cpu()
            model.player.resume()
            print(String(format: "procesador: %.1f %% sonando, %.1f %% en pausa", (b - a) * 20, (d - c) * 20))
        }
        model.equalizer.on = true
        for (n, mode) in [EqualizerStore.Mode.auto, .electronic].enumerated() {
            model.equalizer.mode = mode
            let panel = NSHostingView(rootView: EqualizerPanel().environmentObject(model.equalizer).environmentObject(model.player).environmentObject(model.loudness))
            panel.appearance = NSAppearance(named: .darkAqua); panel.wantsLayer = true; panel.layer?.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
            panel.frame.size = panel.fittingSize
            window.contentView?.addSubview(panel); await shoot("19-ecualizador-\(n)", panel); panel.removeFromSuperview()
        }
        await shoot("19-barra"); model.equalizer.on = false
        model.nowPlayingOpen = true; await shoot("12-lo-que-suena"); model.nowPlayingOpen = false
        UserDefaults.standard.set(SortOrder(column: .title, up: true).rawValue, forKey: "ordenBiblioteca"); await shoot("2-por-nombre")
        UserDefaults.standard.set(keep, forKey: "ordenBiblioteca")
        model.screen = .playlist(list); await pause(0.5)
        model.findPressed += 1; await pause(0.4)
        (window.firstResponder as? NSTextView)?.insertText("zoo", replacementRange: NSRange(location: NSNotFound, length: 0))
        await shoot("3b-no-esta-en-la-lista")
        model.search = "zoo"; await shoot("3-buscar"); model.search = ""
        model.screen = .playlist(list); await shoot("4-lista")
        if let song = model.library.music.first {
            let sheet = NSHostingView(rootView: EditSheet(track: song).environmentObject(model).environmentObject(model.library).environmentObject(model.player))
            sheet.appearance = NSAppearance(named: .darkAqua); sheet.wantsLayer = true; sheet.layer?.backgroundColor = NSColor.darkGray.cgColor
            sheet.frame.size = sheet.fittingSize
            window.contentView?.addSubview(sheet); await shoot("14-editar", sheet); sheet.removeFromSuperview()
            // Traer de Apple Music, con una ya mandada a descargas, otra dudosa y otra que ya tienes.
            let work = AppleMusicImport.shared
            let songs = [AppleMusic.Song(name: "Cha-La Head-Cha-La", artist: "Hironobu Kageyama", seconds: 214), AppleMusic.Song(name: "Enemy", artist: "Imagine Dragons", seconds: 214),
                         AppleMusic.Song(name: "Butter-Fly", artist: "Kōji Wada", seconds: 214), AppleMusic.Song(name: song.title, artist: song.artist, seconds: nil)]
            let c = { (id: String, s: AppleMusic.Song) in AppleMusic.Candidate(id: id, title: s.name, artist: s.artist, album: "Single", seconds: 214) }
            work.export = AppleMusic.Export(songs: songs)
            work.rows = [.init(song: songs[0], verdict: .sure(c("aaaaaaaaaaa", songs[0])), pick: "aaaaaaaaaaa"),
                         .init(song: songs[1], verdict: .sure(c("bbbbbbbbbbb", songs[1])), sent: true),
                         .init(song: songs[2], verdict: .doubtful([c("ccccccccccc", songs[2]), c("ddddddddddd", songs[2])])),
                         .init(song: songs[3], have: true)]
            work.fileName = "Biblioteca.xml"
            model.screen = .appleMusic; await shoot("22-apple-music")
            window.setContentSize(NSSize(width: 2300, height: 960)); await pause(0.8); await shoot("22b-apple-music-panoramica")
            model.screen = .home; await pause(0.5); await shoot("22c-inicio-panoramico")
            work.searching = true; work.rows[0].verdict = nil
            model.screen = .music; await shoot("22d-apple-music-buscando")
            model.screen = .download; await shoot("22e-descargar-en-proceso")
            work.searching = false
            window.setContentSize(NSSize(width: 1120, height: 740)); await pause(0.5)
            work.checking = .init(row: work.rows[0].id, video: "aaaaaaaaaaa", name: "Cha-La Head-Cha-La — Hironobu Kageyama")
            let bar = NSHostingView(rootView: AppleMusicCheckBar().environmentObject(model).environmentObject(model.downloader).frame(width: 800))
            bar.appearance = NSAppearance(named: .darkAqua); bar.wantsLayer = true; bar.layer?.backgroundColor = NSColor.darkGray.cgColor
            bar.frame.size = bar.fittingSize
            window.contentView?.addSubview(bar); await shoot("23-apple-music-youtube", bar); bar.removeFromSuperview()
            work.checking = nil; work.fileName = ""
            work.export = nil; work.rows = []
            for n in ["OTS Covers", "Gimnasio por la mañana"] { model.library.addPlaylist(n, items: [song.id] + model.library.music.prefix(4).map(\.id)) }
            model.screen = .music; await shoot("15-listas")
        }
        model.screen = .options; await shoot("4c-opciones")
        model.screen = .music; await pause(0.5)
        window.setContentSize(NSSize(width: 860, height: 560)); await pause(0.8); await shoot("4d-ventana-pequena")
        window.setContentSize(NSSize(width: 1120, height: 740))
        model.screen = .videos; await shoot("5-videos")
        model.screen = .download
        model.downloader.add("https://youtu.be/cancion0001", mode: .audio)
        for i in 1...5 { await pause(1.8); await shoot("6-descarga-\(i)") }
        await pause(8)
        model.downloader.add("https://youtu.be/freno000000", mode: .videoAudio)
        await pause(8); await shoot("7-freno")
        if let video = model.library.videos.first {
            model.player.volume = 0
            model.play(video, in: model.library.videos)
            await shoot("8-video")
            model.fullScreen = true; await shoot("9-cine")
            await pause(3); await shoot("10-cine-sin-controles")
            model.fullScreen = false; model.nowPlayingOpen = false
            let sheet = NSHostingView(rootView: EditSheet(track: video).environmentObject(model).environmentObject(model.library).environmentObject(model.player))
            sheet.frame.size = sheet.fittingSize
            window.contentView?.addSubview(sheet)
            await shoot("11-editar", sheet)
        }
        model.player.stop()
    }
}

/// Está fuera de la pantalla, pero dice que se ve: si no, las páginas web dejan de dibujarse.
private final class SeenWindow: NSWindow {
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override var screen: NSScreen? { .main }
}
