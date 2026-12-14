import AppKit

/// The toolbar owns this state. A trackpad gesture stays on its initial axis;
/// its momentum can browse tools but never advances an annotation setting.
struct ParameterWheel {
    enum Target { case stroke, font, opacity, diameter, number, blur, mosaic }
    enum Action {
        case browse, ignore
        case adjust(Target, Int, UUID)
    }

    private enum Route: Equatable { case browse, edit(Target) }
    private var route: Route?
    private var lastTime = -Double.infinity
    private var remainder: CGFloat = 0
    private var group: UUID?
    private var lastPrecise = false

    mutating func consume(_ event: NSEvent, over target: Target?) -> Action {
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let precise = event.hasPreciseScrollingDeltas
        // AppKit maps a shifted mouse detent onto X, unlike a trackpad.
        if target != nil, !precise, event.modifierFlags.contains(.shift), dy == 0 { swap(&dx, &dy) }
        if !event.momentumPhase.isEmpty {
            return route == .browse ? .browse : .ignore
        }
        let gap = event.timestamp - lastTime
        let fresh = event.phase == .began || gap > 0.4 || gap < 0 || precise != lastPrecise
        lastTime = event.timestamp
        lastPrecise = precise
        if fresh { route = nil }
        guard dx != 0 || dy != 0 else { return route == .browse ? .browse : .ignore }
        let horizontal = abs(dx) > abs(dy)
        let proposed: Route = !horizontal ? target.map(Route.edit) ?? .browse : .browse
        if route == nil || event.phase.isEmpty {
            if route != proposed {
                remainder = 0
                group = nil
                route = proposed
            }
        }
        guard case .edit(let parameter) = route else { return .browse }
        guard target == parameter, !horizontal, dy != 0, event.phase != .cancelled else { return .ignore }

        let delta = event.isDirectionInvertedFromDevice ? -dy : dy
        let ticks: Int
        if precise {
            if remainder * delta < 0 { remainder = 0 }
            remainder += delta
            ticks = Int(max(-4, min(4, remainder / 18)))
            remainder = remainder.truncatingRemainder(dividingBy: 18)
        } else {
            ticks = delta > 0 ? 1 : -1
        }
        guard ticks != 0 else { return .ignore }
        let id = group ?? UUID()
        group = id
        return .adjust(parameter, ticks, id)
    }
}
