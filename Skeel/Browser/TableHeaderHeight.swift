import SwiftUI

// AppKit normally substitutes a semibold font for the primary sort column.
// Store the chosen face on the cell so AppKit's drawing copies use it too.
private final class ColumnHeaderCell: NSTableHeaderCell {
    override var font: NSFont? {
        get { representedObject as? NSFont ?? super.font }
        set { super.font = newValue }
    }
}

struct TableHeaderHeight: NSViewRepresentable {
    let font: NSFont

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.font = font
        view.scheduleUpdate()
    }

    final class Marker: NSView {
        var font: NSFont = .systemFont(ofSize: NSFont.smallSystemFontSize)
        private weak var header: NSTableHeaderView?
        private var systemHeight: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleUpdate()
        }

        func scheduleUpdate() {
            DispatchQueue.main.async { [weak self] in self?.applyHeaderStyle() }
        }

        private func applyHeaderStyle() {
            guard window != nil else { return }
            var ancestor = superview
            while let container = ancestor {
                if let table = tableWithHeader(in: container), let current = table.headerView {
                    if header !== current {
                        header = current
                        systemHeight = current.frame.height
                    }
                    for column in table.tableColumns {
                        let cell = column.headerCell
                        if cell is ColumnHeaderCell, cell.font == font { continue }
                        let replacement = ColumnHeaderCell(textCell: column.title)
                        replacement.representedObject = font
                        replacement.alignment = cell.alignment
                        replacement.lineBreakMode = cell.lineBreakMode
                        column.headerCell = replacement
                        current.needsDisplay = true
                    }
                    let height = max(systemHeight, ceil(font.ascender - font.descender + font.leading) + 8)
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
