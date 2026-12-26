#if os(iOS)
import Sentry
import SwiftUI
import UIKit

extension View {
    /// Hides the view in recordings: a box of its colour covers it, on the
    /// phone, so what it shows never leaves it. For emails, names, addresses,
    /// messages and card fields.
    ///
    /// With `touches: true`, touches aren't recorded either while the view
    /// is on the screen: for a PIN pad, whose touches give the PIN away.
    public func origelloHide(touches: Bool = false) -> some View {
        modifier(HideModifier(touches: touches))
    }
}

struct HideModifier: ViewModifier {
    let touches: Bool

    func body(content: Content) -> some View {
        content
            .sentryReplayMask()
            .background(TouchHold(active: touches))
    }
}

/// Holds touches while it is in a window.
private struct TouchHold: UIViewRepresentable {
    let active: Bool

    func makeUIView(context: Context) -> TouchGuard {
        TouchGuard()
    }

    func updateUIView(_ view: TouchGuard, context: Context) {
        view.active = active
    }
}

extension UIView {
    /// Hides the view in recordings: a box of its colour covers it, on the
    /// phone, so what it shows never leaves it. For emails, names, addresses,
    /// messages and card fields.
    ///
    /// With `touches: true`, touches aren't recorded either while the view
    /// is in a window: for a PIN pad, whose touches give the PIN away.
    public func origelloHide(touches: Bool = false) {
        sentryReplayMask()
        let guardView = subviews.compactMap { $0 as? TouchGuard }.first
        if touches && guardView == nil {
            let added = TouchGuard()
            added.active = true
            addSubview(added)
        } else {
            guardView?.active = touches
        }
    }
}

/// An empty view that holds touches while it is in a window and active.
final class TouchGuard: UIView {
    private var holding = false

    var active = false {
        didSet { update() }
    }

    init() {
        super.init(frame: .zero)
        isHidden = true
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) isn't used")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        update()
    }

    private func update() {
        let hold = active && window != nil
        guard hold != holding else { return }
        holding = hold
        OrigelloReplay.holdTouches(hold)
    }
}
#endif
