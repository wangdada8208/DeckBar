import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Where a mouse-down landed relative to the open popover.
public enum PopoverClickTarget: Equatable, Sendable {
    /// Inside the popover itself or one of its menus/submenus/auxiliary windows.
    case insidePopover
    /// On the menu bar status item that owns the popover.
    case statusItem
    /// Anywhere else: desktop, another app, another window of this app, another screen.
    case outside

    public var dismissesPopover: Bool {
        self == .outside
    }
}

/// What the window-number lookup says about an event before geometry is used.
public enum PopoverEventWindowKind: Equatable, Sendable {
    case insidePopover
    case statusItem
    case other
    /// A global monitor event has no window of ours; classify it by geometry.
    case none
}

public struct PopoverClickGeometry: Equatable, Sendable {
    public var popoverFrame: CGRect
    public var statusItemFrame: CGRect?
    /// Visible menu/submenu and auxiliary popover windows that belong to this popover.
    public var interactiveFrames: [CGRect]

    public init(
        popoverFrame: CGRect,
        statusItemFrame: CGRect?,
        interactiveFrames: [CGRect] = []
    ) {
        self.popoverFrame = popoverFrame
        self.statusItemFrame = statusItemFrame
        self.interactiveFrames = interactiveFrames
    }
}

public enum PopoverStatusItemHitTest {
    /// The status item owns the menu bar's top row and its left column, not the
    /// row below it or the neighbour's first column. `CGRect.contains` disagrees
    /// on both vertical edges because its origin is bottom-left.
    public static func contains(_ point: CGPoint, in frame: CGRect) -> Bool {
        point.x >= frame.minX && point.x < frame.maxX
            && point.y > frame.minY && point.y <= frame.maxY
    }
}

public enum PopoverClickTargetResolver {
    public static func target(
        window: PopoverEventWindowKind,
        location: CGPoint,
        geometry: PopoverClickGeometry
    ) -> PopoverClickTarget {
        switch window {
        case .insidePopover:
            return .insidePopover
        case .statusItem:
            return .statusItem
        case .other:
            return .outside
        case .none:
            if let statusItemFrame = geometry.statusItemFrame,
               PopoverStatusItemHitTest.contains(location, in: statusItemFrame) {
                return .statusItem
            }
            if geometry.popoverFrame.contains(location)
                || geometry.interactiveFrames.contains(where: { $0.contains(location) }) {
                return .insidePopover
            }
            return .outside
        }
    }
}
