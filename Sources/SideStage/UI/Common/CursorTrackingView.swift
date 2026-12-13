import AppKit
import SwiftUI

public enum ResizeCursorKind: Sendable {
    case horizontalSplit // ←|→
    case verticalSplit   // ↑—↓
    case pointingHand

    @MainActor
    public var nsCursor: NSCursor {
        switch self {
        case .horizontalSplit:
            return .columnResize
        case .verticalSplit:
            return .rowResize
        case .pointingHand:
            return .pointingHand
        }
    }
}

/// AppKit-backed tracking area view that reliably updates macOS's hardware cursor (`columnResize` / `rowResize`)
/// over non-activating floating panels even when another application currently owns keyboard focus.
public struct InteractiveCursorArea: NSViewRepresentable {
    public let cursorKind: ResizeCursorKind
    public var onHoverChanged: ((Bool) -> Void)?

    public init(cursorKind: ResizeCursorKind, onHoverChanged: ((Bool) -> Void)? = nil) {
        self.cursorKind = cursorKind
        self.onHoverChanged = onHoverChanged
    }

    public func makeNSView(context: Context) -> CursorTrackingNSView {
        let view = CursorTrackingNSView()
        view.cursorKind = cursorKind
        view.onHoverChanged = onHoverChanged
        return view
    }

    public func updateNSView(_ nsView: CursorTrackingNSView, context: Context) {
        nsView.cursorKind = cursorKind
        nsView.onHoverChanged = onHoverChanged
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

@MainActor
public final class CursorTrackingNSView: NSView {
    public var cursorKind: ResizeCursorKind = .horizontalSplit
    public var onHoverChanged: ((Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override public func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: cursorKind.nsCursor)
    }

    override public func cursorUpdate(with event: NSEvent) {
        cursorKind.nsCursor.set()
    }

    override public func mouseEntered(with event: NSEvent) {
        cursorKind.nsCursor.set()
        onHoverChanged?(true)
    }

    override public func mouseMoved(with event: NSEvent) {
        cursorKind.nsCursor.set()
    }

    override public func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        onHoverChanged?(false)
    }

    // Pass mouse clicks/drags seamlessly through to SwiftUI gestures underneath/above
    override public func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
