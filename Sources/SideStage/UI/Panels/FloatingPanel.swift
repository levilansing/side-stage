import AppKit
import SwiftUI

public final class FloatingGlassPanel: NSPanel {
    public var allowKeyForPopovers: Bool = false

    public init(
        frame: NSRect,
        level: NSWindow.Level,
        ignoresMouseEvents: Bool,
        allowKey: Bool = false
    ) {
        self.allowKeyForPopovers = allowKey
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isFloatingPanel = level.rawValue >= NSWindow.Level.floating.rawValue
        self.becomesKeyOnlyIfNeeded = true
        self.level = level
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = ignoresMouseEvents
        self.hidesOnDeactivate = false
        self.isMovable = false
        self.isReleasedWhenClosed = false
        self.animationBehavior = .none
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }

    override public var canBecomeKey: Bool {
        allowKeyForPopovers
    }

    override public var canBecomeMain: Bool {
        false
    }
}
