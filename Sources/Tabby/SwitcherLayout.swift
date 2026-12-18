import Foundation

/// Frames in the flipped (top-left origin) document view of the switcher.
struct SwitcherLayout {
    static let padding: CGFloat = 14
    private static let spacing: CGFloat = 8

    let columns: Int
    let tile: CGSize
    let content: CGSize
    let viewport: CGSize

    init(count: Int, screen: CGSize) {
        precondition(count > 0)
        let availableWidth = floor(screen.width * 0.9) - Self.padding * 2
        let availableHeight = floor(screen.height * 0.85) - Self.padding * 2
        let gap = Self.spacing

        // Keep names and controls usable. Scroll exceptionally long lists instead
        // of shrinking tiles indefinitely or placing some outside the screen.
        var width = min(240, availableWidth)
        while true {
            let cols = max(1, min(count, Int((availableWidth + gap) / (width + gap))))
            let rows = (count + cols - 1) / cols
            let height = floor(width * 0.625) + 34
            let total = CGFloat(rows) * (height + gap) - gap
            if total <= availableHeight || width <= 140 {
                columns = cols
                tile = CGSize(width: width, height: height)
                content = CGSize(width: CGFloat(cols) * (width + gap) - gap, height: total)
                viewport = CGSize(width: content.width, height: min(total, availableHeight))
                return
            }
            width -= 10
        }
    }

    func frame(at index: Int) -> CGRect {
        CGRect(x: CGFloat(index % columns) * (tile.width + Self.spacing),
               y: CGFloat(index / columns) * (tile.height + Self.spacing),
               width: tile.width, height: tile.height)
    }
}

/// Keep keyboard and pointer selection in sync, including while the panel is delayed.
struct SwitcherSelection {
    private(set) var index: Int
    private(set) var usingMouse = false

    init(index: Int) { self.index = index }

    init(count: Int, frontIsListed: Bool, reverse: Bool) {
        index = reverse ? count - 1 : (frontIsListed ? 1 : 0) % count
    }

    mutating func hover(_ index: Int) {
        self.index = index
        usingMouse = true
    }

    mutating func move(by step: Int, count: Int) {
        usingMouse = false
        index = (index + step + count) % count
    }

    mutating func moveRow(by step: Int, columns: Int, count: Int) {
        usingMouse = false
        let rows = (count + columns - 1) / columns
        let row = (index / columns + step + rows) % rows
        index = min(row * columns + index % columns, count - 1)
    }

    mutating func removed(at position: Int, remaining: Int) {
        if position < index || index == remaining { index -= 1 }
    }
}
