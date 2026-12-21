import SwiftUI
import UniformTypeIdentifiers

/// Arrastrar canciones y vídeos a las listas.
///
/// No se usa el arrastre de `List` porque, si se coge la fila por una zona vacía, macOS cree que se quieren
/// seleccionar varias y cuesta que arranque. Aquí empieza al mover el ratón 6 puntos, se coja por donde se coja.
extension UTType { static let alvidiTrack = UTType(exportedAs: "com.alvidiplay.cancion") }

private let boardType = NSPasteboard.PasteboardType(UTType.alvidiTrack.identifier)

/// Lo que se está arrastrando ahora, en orden.
func draggedTracks() -> [String] {
    (NSPasteboard(name: .drag).pasteboardItems ?? []).compactMap { $0.data(forType: boardType) }.map { String(decoding: $0, as: UTF8.self) }
}

@MainActor
final class DragController: NSObject, NSDraggingSource {
    static let shared = DragController()
    private let areas = NSHashTable<DragArea.Area>.weakObjects()
    private var monitor: Any?
    private var escape: Any?
    /// Para las pruebas: recibe lo que se iba a arrastrar en vez de empezar un arrastre de verdad.
    var rehearsal: (([NSPasteboardItem]) -> Void)?

    func add(_ area: DragArea.Area) {
        areas.add(area)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { DragController.shared.pressed(event) }
        }
        // Esc quita la selección de la lista en la que se está, como en el Finder.
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
                  let window = event.window, window.attachedSheet == nil, !(window.firstResponder is NSText) else { return event }
            return MainActor.assumeIsolated { DragController.shared.clearAll(in: window) } ? nil : event
        }
    }

    /// Quita la selección de las listas que se ven en esa ventana.
    private func clearAll(in window: NSWindow) -> Bool {
        var done = false
        for area in areas.allObjects where area.window === window { if let t = area.table, clear(t) { done = true } }
        return done
    }

    /// Quita la selección de esa lista. Devuelve si había algo que quitar.
    @discardableResult
    private func clear(_ table: NSTableView) -> Bool {
        guard !table.selectedRowIndexes.isEmpty, let area = areas.allObjects.first(where: { $0.table === table }) else { return false }
        area.clear()
        return true
    }

    /// Espera a ver qué hace el ratón: si se mueve, arrastra; si se suelta, era un clic y sigue su camino normal.
    private func pressed(_ down: NSEvent) -> NSEvent? {
        if let window = down.window, down.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty { clearIfEmpty(window, down) }
        guard let window = down.window,
              let area = areas.allObjects.first(where: { $0.window === window && $0.visibleRect.contains($0.convert(down.locationInWindow, from: nil)) }),
              area.enabled() else { return down }
        let keys = down.modifierFlags.intersection([.command, .shift, .control, .option])
        // Control + clic marca o desmarca una suelta, como ⌘ (y como en Windows). El menú sigue con el botón derecho.
        if keys == .control, area.inList {
            return NSEvent.mouseEvent(with: .leftMouseDown, location: down.locationInWindow, modifierFlags: down.modifierFlags.subtracting(.control).union(.command),
                                      timestamp: down.timestamp, windowNumber: down.windowNumber, context: nil, eventNumber: down.eventNumber,
                                      clickCount: down.clickCount, pressure: down.pressure) ?? down
        }
        guard keys.isEmpty else { return down }
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if event.type == .leftMouseUp { NSApp.postEvent(event, atStart: true); return down }
            // 6 puntos: un clic firme en el trackpad tiembla 3 o 4 sin querer, y eso es un clic, no un arrastre.
            if hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) >= 6 {
                // Como en el Finder: lo que se coge queda marcado.
                area.select()
                begin(area, down)
                return nil
            }
        }
        return down
    }

    /// Como en el Finder: pulsar en un hueco de la lista, sin canción debajo, quita la selección.
    private func clearIfEmpty(_ window: NSWindow, _ down: NSEvent) {
        var tables: [NSTableView] = []
        for area in areas.allObjects where area.window === window {
            if let t = area.table, !tables.contains(where: { $0 === t }) { tables.append(t) }
        }
        for table in tables where !table.selectedRowIndexes.isEmpty {
            guard let scroll = table.enclosingScrollView, scroll.bounds.contains(scroll.convert(down.locationInWindow, from: nil)) else { continue }
            if table.row(at: table.convert(down.locationInWindow, from: nil)) == -1 { clear(table) }
        }
    }

    private func begin(_ area: DragArea.Area, _ event: NSEvent) {
        let tracks = area.tracks()
        guard let first = tracks.first else { return }
        let items = tracks.map { track in
            let item = NSPasteboardItem()
            item.setData(Data(track.id.utf8), forType: boardType)
            return item
        }
        if let rehearsal { rehearsal(items); return }
        let renderer = ImageRenderer(content: DragChip(track: first, cover: ArtworkStore.shared.cached(first, pixels: 120), count: tracks.count))
        renderer.scale = area.window?.backingScaleFactor ?? 2
        let picture = renderer.nsImage ?? NSImage()
        let mouse = area.convert(event.locationInWindow, from: nil)
        let dragging = items.enumerated().map { n, item in
            let d = NSDraggingItem(pasteboardWriter: item)
            // Una sola etiqueta junto al ratón, lleve una o veinte.
            d.setDraggingFrame(NSRect(origin: NSPoint(x: mouse.x - 18, y: mouse.y - picture.size.height / 2), size: n == 0 ? picture.size : NSSize(width: 1, height: 1)),
                               contents: n == 0 ? picture : nil)
            return d
        }
        let session = area.beginDraggingSession(with: dragging, event: event, source: self)
        session.draggingFormation = .none
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move, .generic] : []
    }
    nonisolated func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}

/// Va detrás de una fila o de un vídeo y marca la zona por la que se puede coger.
struct DragArea: NSViewRepresentable {
    let tracks: () -> [Track]
    let enabled: () -> Bool
    /// Quita la selección de la lista en la que está.
    var clear: () -> Void = {}
    /// Marca esta, si no lo estaba, al empezar a arrastrarla.
    var select: () -> Void = {}

    final class Area: NSView {
        var tracks: () -> [Track] = { [] }
        var enabled: () -> Bool = { true }
        var clear: () -> Void = {}
        var select: () -> Void = {}
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        /// Está en una fila de una lista (no en una tarjeta de vídeo).
        var inList: Bool { table != nil }
        var table: NSTableView? { var v = superview; while let s = v { if let t = s as? NSTableView { return t }; v = s.superview }; return nil }
        override func viewDidMoveToWindow() {
            guard window != nil else { return }
            DragController.shared.add(self)
            // El marcado lo pinta la propia fila, en azul y redondeado: fuera la franja gris de macOS por detrás.
            DispatchQueue.main.async { [weak self] in
                if let table = self?.table, table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
            }
        }
    }
    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) { view.tracks = tracks; view.enabled = enabled; view.clear = clear; view.select = select }
}

/// Lo que acompaña al ratón.
private struct DragChip: View {
    let track: Track
    let cover: CGImage?
    let count: Int
    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let cover { Image(decorative: cover, scale: 1).resizable().scaledToFill() }
                else { Theme.gradient.overlay { Image(systemName: track.kind == .video ? "film" : "music.note").foregroundStyle(.white) } }
            }
            .frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(count == 1 ? track.title : "\(count) elementos").fontWeight(.semibold).lineLimit(1).foregroundStyle(.white).frame(maxWidth: 220, alignment: .leading).fixedSize()
        }
        .padding(6).padding(.trailing, 8)
        .background(Theme.blue, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

extension View {
    /// Acepta archivos y carpetas arrastrados desde el Finder.
    func acceptsFiles(_ over: Binding<Bool>, _ done: @escaping @MainActor ([URL]) -> Void) -> some View {
        onDrop(of: [.fileURL], isTargeted: over) { _ in
            let urls = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard !urls.isEmpty else { return false }
            Task { @MainActor in done(urls) }
            return true
        }
    }

    /// Acepta canciones y vídeos arrastrados, en el orden en que venían.
    func acceptsTracks(_ over: Binding<Bool>, _ done: @escaping @MainActor ([String]) -> Void) -> some View {
        onDrop(of: [.alvidiTrack], isTargeted: over) { _ in
            // Se lee del portapapeles de arrastre, que ya lo tiene todo; pedírselo a los `NSItemProvider` se queda esperando.
            let ids = draggedTracks()
            guard !ids.isEmpty else { return false }
            // Fuera del arrastre, para que lo que se abra no lo deje a medias.
            Task { @MainActor in done(ids) }
            return true
        }
    }
}
