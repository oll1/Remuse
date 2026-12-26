import AppKit
import Observation

/// Progress of ripping and converting on the icon in the Dock
@MainActor
final class DockIcon {
    private let model: QueueModel
    private let view = DockIconView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))

    init(model: QueueModel) {
        self.model = model
        update()
    }

    /// Called again whenever something it reads from the model changes
    private func update() {
        let bars = withObservationTracking {
            var bars: [DockIconView.Bar] = []
            if model.disc.isRipping, let progress = model.disc.progress { bars.append(.init(kind: .rip, percent: Int(progress.fraction * 100))) }
            if let item = model.items.first(where: \.isWorking) { bars.append(.init(kind: .convert, percent: Int(item.progress.fraction * 100))) }
            return bars
        } onChange: { [weak self] in
            Task { @MainActor in self?.update() }
        }
        // The progress changes several times a second, but only whole percents are visible
        guard bars != view.bars else { return }
        view.bars = bars
        NSApp.dockTile.contentView = bars.isEmpty ? nil : view
        NSApp.dockTile.display()
    }
}

final class DockIconView: NSView {
    struct Bar: Equatable {
        enum Kind { case rip, convert }
        let kind: Kind, percent: Int
    }
    var bars: [Bar] = []

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        // Ripping above converting
        for (n, bar) in bars.reversed().enumerated() {
            let height = bounds.height * 0.1, frame = NSRect(x: bounds.width * 0.17, y: bounds.height * 0.17 + CGFloat(n) * height * 1.25, width: bounds.width * 0.66, height: height)
            // The light edge keeps it visible on the dark icon
            NSColor.white.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: frame, xRadius: height / 2, yRadius: height / 2).fill()
            let track = frame.insetBy(dx: height * 0.1, dy: height * 0.1)
            NSColor(white: 0.15, alpha: 1).setFill()
            NSBezierPath(roundedRect: track, xRadius: track.height / 2, yRadius: track.height / 2).fill()
            let inner = frame.insetBy(dx: height * 0.18, dy: height * 0.18), full = inner.width - inner.height
            (bar.kind == .rip ? NSColor.systemOrange : .systemBlue).setFill()
            let done = NSRect(x: inner.minX, y: inner.minY, width: inner.height + full * CGFloat(min(100, max(0, bar.percent))) / 100, height: inner.height)
            NSBezierPath(roundedRect: done, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
        }
    }
}
