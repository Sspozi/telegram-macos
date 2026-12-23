import CLoomHost
import Foundation
import LoomCore

final class ClientGrid {
    private struct Motion {
        let header: String
        let from: CGFloat
        let start: Date
    }

    var scrolled: (() -> Void)?
    var ended: (() -> Void)?
    private(set) var position: (key: Value, offset: Double)?
    private weak var screen: Screen?
    private var motion: Motion?
    private var offset: CGFloat = 0
    private var reached = CGSize.zero

    func attach(_ screen: Screen) {
        self.screen = screen
        screen.settled = { [weak self] in self?.settle() ?? false }
        Self.watch(screen, field: "search")
    }

    static func watch(_ screen: Screen, field id: String) {
        var isFocused = false
        screen.onFieldSync = { [weak screen] field, moved in
            let focused = field?.element?.style.id == id
            guard moved, focused != isFocused else { return }
            isFocused = focused
            _ = screen?.send("searchFocus", [.bool(focused), .bool(focused)])
        }
    }

    private var scroller: Element? {
        guard let root = screen?.root else { return nil }
        var found: Element?
        root.forEachDescendant { if found == nil, $0.kind == .scroll, $0.style.id == "grid" { found = $0 } }
        return found
    }

    private func rows(_ scroller: Element) -> (top: CGFloat, offsets: [CGFloat], keys: [Value])? {
        var list: Element?
        scroller.forEachDescendant { if list == nil, $0.isLazy { list = $0 } }
        guard let list, let screen else { return nil }
        let keys = screen.runtime.rowKeys(list), offsets = list.rowOffsets
        guard !keys.isEmpty, keys.count == offsets.count else { return nil }
        let top = LoomFocusTraversal.absoluteFrame(list).minY - LoomFocusTraversal.absoluteFrame(scroller).minY + scroller.scrollOffset.y
        return (top, offsets, keys)
    }

    private func place(_ header: String) -> CGFloat? {
        guard let scroller, let rows = rows(scroller), let index = rows.keys.firstIndex(where: { $0.text == header }) else { return nil }
        return min(max(0, rows.top + rows.offsets[index]), scroller.maxScrollOffset)
    }

    private func locate(_ scroller: Element) -> (key: Value, offset: Double) {
        let y = scroller.scrollOffset.y
        guard let rows = rows(scroller), let index = rows.offsets.lastIndex(where: { rows.top + $0 <= y + 0.5 }) ?? rows.offsets.indices.first else { return (.null, Double(y)) }
        return (rows.keys[index], Double(y))
    }

    func scroll(to header: String) -> Double? {
        guard let scroller, let target = place(header) else { return nil }
        motion = Motion(header: header, from: scroller.scrollOffset.y, start: Date())
        loom_host_redraw()
        return Double(target)
    }

    func scrollToTop() {
        guard let scroller, scroller.scrollOffset.y > 0 else { return }
        motion = Motion(header: "", from: scroller.scrollOffset.y, start: Date())
        loom_host_redraw()
    }

    private func settle() -> Bool {
        guard let screen, let scroller else { return false }
        if position == nil { position = locate(scroller) }
        var moved = false
        if let motion {
            if abs(scroller.scrollOffset.y - offset) > 0.5 {
                self.motion = nil
            } else if let target = motion.header.isEmpty ? 0 : place(motion.header) {
                let progress = LoomScrollNavigationPlan.spring(duration: LoomRevealMotion.duration).progress(at: Date().timeIntervalSince(motion.start))
                scroller.scrollOffset.y = progress == 1 ? target : target + (motion.from - target) * CGFloat(1 - progress)
                if progress == 1 { self.motion = nil }
                moved = true
                loom_host_redraw()
            } else {
                self.motion = nil
            }
        }
        if scroller.contentSize != reached, scroller.scrollOffset.y > 0, scroller.scrollOffset.y >= scroller.maxScrollOffset - scroller.frame.height {
            reached = scroller.contentSize
            ended?()
        }
        guard scroller.scrollOffset.y != offset else { return moved }
        offset = scroller.scrollOffset.y
        position = locate(scroller)
        screen.show(["offset": .double(Double(offset))])
        scrolled?()
        return true
    }
}
