import AppKit
import SwiftUI

extension View {
    /// The hand cursor while the pointer is over this view, to show it can be clicked. Put it
    /// before any `.disabled(…)`, so a disabled control keeps the arrow.
    func pointingHandCursor() -> some View {
        modifier(PointingHandCursor())
    }
}

private struct PointingHandCursor: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(isEnabled ? .link : nil)
        } else {
            // Set on every move rather than pushed and popped: a view that goes away under the
            // pointer would never pop, and leave the hand everywhere.
            content.onContinuousHover { phase in
                switch phase {
                case .active: (isEnabled ? NSCursor.pointingHand : NSCursor.arrow).set()
                case .ended: NSCursor.arrow.set()
                }
            }
        }
    }
}
