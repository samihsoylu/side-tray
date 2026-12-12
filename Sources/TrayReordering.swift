import AppKit

/// The drag only carries a marker. Its source must belong to this exact row.
final class ReorderableButton: TrayButton, NSDraggingSource {
    static let marker = NSPasteboard.PasteboardType("io.sidetray.local-order")
    private var start: NSPoint?

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        start = event.locationInWindow
        highlight(true)
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        highlight(false)
        if isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
            sendAction(action, to: target)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let image else { return }
        let point = event.locationInWindow
        guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        self.start = nil
        highlight(false)
        let marker = NSPasteboardItem()
        marker.setString("move", forType: Self.marker)
        let item = NSDraggingItem(pasteboardWriter: marker)
        item.setDraggingFrame(cell?.imageRect(forBounds: bounds) ?? bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}

final class TrayRow: NSView {
    var move: ((Int, Int) -> Void)?
    private var insertion: Int? { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([ReorderableButton.marker])
    }

    required init?(coder: NSCoder) { nil }

    private func source(_ drag: NSDraggingInfo) -> ReorderableButton? {
        guard let button = drag.draggingSource as? ReorderableButton, button.superview === self,
              window?.isVisible == true, move != nil else { return nil }
        return button
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let button = source(sender) else { return [] }
        if let event = NSApp.currentEvent { autoscroll(with: event) }
        let x = convert(sender.draggingLocation, from: nil).x
        insertion = min(subviews.count, max(0, Int((x / button.frame.width).rounded())))
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { insertion = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { insertion = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { insertion = nil }
        guard let button = source(sender), let insertion else { return false }
        let destination = insertion > button.tag ? insertion - 1 : insertion
        move?(button.tag, destination)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let insertion, let button = subviews.first else { return }
        NSColor.controlAccentColor.setFill()
        let x = min(bounds.width - 2, max(0, CGFloat(insertion) * button.frame.width - 1))
        NSRect(x: x, y: 3, width: 2, height: bounds.height - 6).fill()
    }
}

extension Controller {
    func moveTrayItem(from: Int, to: Int) {
        guard from != to, current.indices.contains(from), current.indices.contains(to),
              panel.keyboardItems.count == current.count, panel.isVisible else { return }
        let entry = current.remove(at: from)
        current.insert(entry, at: to)
        let button = panel.keyboardItems.remove(at: from)
        panel.keyboardItems.insert(button, at: to)
        for (index, item) in panel.keyboardItems.enumerated() {
            item.tag = index
            item.setFrameOrigin(NSPoint(x: CGFloat(index) * item.frame.width, y: 0))
        }
        button.scrollToVisible(button.bounds)
        placement.saveOrder(current.compactMap { $0.app.bundleIdentifier })
    }
}
