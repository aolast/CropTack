import AppKit

/// Keep the device's scroll direction for browsing. Only value changes undo
/// natural scrolling so that a physical upward detent always increases a value.
struct WheelMotion {
    let horizontal: Bool
    let delta: CGFloat
    let precise: Bool
    let valueDelta: CGFloat

    init(_ event: NSEvent, shiftAccelerates: Bool = false) {
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        precise = event.hasPreciseScrollingDeltas
        // AppKit maps a shifted mouse detent onto X, unlike a trackpad.
        if shiftAccelerates, !precise, event.modifierFlags.contains(.shift), dy == 0 { swap(&dx, &dy) }
        horizontal = abs(dx) > abs(dy)
        delta = event.phase == .cancelled ? 0 : (horizontal ? dx : dy)
        if horizontal || !event.momentumPhase.isEmpty || event.phase == .cancelled {
            valueDelta = 0
        } else {
            valueDelta = event.isDirectionInvertedFromDevice ? -dy : dy
        }
    }
}

/// Discrete selection levels and numeric parameters use the same trackpad threshold.
struct WheelTicks {
    private static let threshold: CGFloat = 18
    private var remainder: CGFloat = 0

    mutating func take(_ delta: CGFloat, precise: Bool, limit: Int) -> Int {
        guard delta != 0 else { return 0 }
        guard precise else {
            remainder = 0
            return delta > 0 ? 1 : -1
        }
        if remainder * delta < 0 { remainder = 0 }
        remainder += delta
        let ticks = Int(max(-CGFloat(limit), min(CGFloat(limit), remainder / Self.threshold)))
        if ticks != 0 {
            remainder = remainder.truncatingRemainder(dividingBy: Self.threshold)
        }
        return ticks
    }
}

/// A trackpad gesture stays on its initial axis and editing surface. Momentum
/// can browse tools but never advances an annotation setting.
struct ParameterWheel {
    enum Surface { case toolbar, canvas }
    enum Action {
        case browse(WheelMotion), ignore
        case adjust(PixelField, Int, UUID)
    }

    private enum Route: Equatable { case browse(Surface), edit(PixelField, Surface) }
    private var route: Route?
    private var lastTime = -Double.infinity
    private var steps = WheelTicks()
    private var group: UUID?
    private var lastPrecise = false

    mutating func consume(_ event: NSEvent, over target: PixelField?, on surface: Surface) -> Action {
        let motion = WheelMotion(event, shiftAccelerates: target != nil)
        if !event.momentumPhase.isEmpty {
            return route == .browse(surface) ? .browse(motion) : .ignore
        }
        if event.phase == .cancelled {
            let browse = route == .browse(surface)
            self = ParameterWheel()
            return browse ? .browse(motion) : .ignore
        }
        let gap = event.timestamp - lastTime
        let fresh = event.phase == .began || gap > 0.4 || gap < 0 || motion.precise != lastPrecise
        lastTime = event.timestamp
        lastPrecise = motion.precise
        if fresh { route = nil }
        guard motion.delta != 0 else { return route == .browse(surface) ? .browse(motion) : .ignore }
        let proposed: Route = motion.horizontal ? .browse(surface) : target.map { .edit($0, surface) } ?? .browse(surface)
        if (route == nil || event.phase.isEmpty) && route != proposed {
            steps = WheelTicks()
            group = nil
            route = proposed
        }
        if route == .browse(surface) { return .browse(motion) }
        guard let target, route == .edit(target, surface) else { return .ignore }
        let ticks = steps.take(motion.valueDelta, precise: motion.precise, limit: 4)
        guard ticks != 0 else { return .ignore }
        let id = group ?? UUID()
        group = id
        return .adjust(target, ticks, id)
    }
}
