import SwiftUI

// SwiftUI styles the header text, but AppKit keeps the original header height.
struct TableHeaderHeight: NSViewRepresentable {
    let font: NSFont

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.minimumHeight = ceil(font.ascender - font.descender + font.leading) + 8
        view.scheduleUpdate()
    }

    final class Marker: NSView {
        var minimumHeight: CGFloat = 0
        private weak var header: NSTableHeaderView?
        private var systemHeight: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleUpdate()
        }

        func scheduleUpdate() {
            DispatchQueue.main.async { [weak self] in self?.applyHeight() }
        }

        private func applyHeight() {
            guard window != nil else { return }
            var ancestor = superview
            while let container = ancestor {
                if let table = tableWithHeader(in: container), let current = table.headerView {
                    if header !== current {
                        header = current
                        systemHeight = current.frame.height
                    }
                    let height = max(systemHeight, minimumHeight)
                    if current.frame.height != height {
                        current.frame.size.height = height
                        table.enclosingScrollView?.tile()
                    }
                    return
                }
                ancestor = container.superview
            }
        }

        private func tableWithHeader(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.headerView != nil { return table }
            for child in view.subviews {
                if let table = tableWithHeader(in: child) { return table }
            }
            return nil
        }
    }
}
