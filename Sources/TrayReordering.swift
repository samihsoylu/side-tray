import AppKit

/// Local tracking preserves normal keyboard actions and never exports a drag.
final class ReorderableButton: TrayButton {
    private var start: NSPoint?
    private var dragging = false

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        start = event.locationInWindow
        dragging = false
        highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let row = superview as? TrayRow else { return }
        let point = event.locationInWindow
        guard dragging || hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        dragging = true
        highlight(false)
        alphaValue = 0.45
        row.track(event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        highlight(false)
        alphaValue = 1
        guard let row = superview as? TrayRow else { return }
        defer { row.insertion = nil; dragging = false }
        guard isEnabled, window?.isVisible == true else { return }
        if dragging {
            guard let index = row.dropIndex(event, source: self) else { return }
            row.move?(tag, index > tag ? index - 1 : index)
        } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
            sendAction(action, to: target)
        }
    }
}

final class TrayRow: NSView {
    var move: ((Int, Int) -> Void)?
    var insertion: Int? { didSet { needsDisplay = true } }

    func dropIndex(_ event: NSEvent, source: NSView) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point) else { return nil }
        return min(subviews.count, max(0, Int((point.x / source.frame.width).rounded())))
    }

    func track(_ event: NSEvent, source: NSView) {
        _ = autoscroll(with: event)
        insertion = dropIndex(event, source: source)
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
