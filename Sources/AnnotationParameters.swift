import Foundation

/// Limits are in source pixels or percentage points, independent of canvas zoom.
struct ParameterSteps {
    let range: ClosedRange<Int>
    let step: Int

    init(_ range: ClosedRange<Int>, step: Int = 1) {
        self.range = range
        self.step = step
    }

    func adjusted(_ current: Int, ticks: Int, fast: Bool) -> Int {
        let proposed = current + ticks * step * (fast ? 5 : 1)
        // A dragged badge can exceed the preset range. Allow gradual steps back.
        let lower = min(current, range.lowerBound)
        let upper = max(current, range.upperBound)
        return min(upper, max(lower, proposed))
    }
}

enum PixelField: Equatable {
    case stroke, brush, font, opacity, mark(MarkSize), number

    var steps: ParameterSteps {
        switch self {
        case .stroke: ParameterSteps(1...32)
        case .brush: ParameterSteps(1...256)
        case .font: ParameterSteps(AnnotationFont.sizes)
        case .opacity: ParameterSteps(1...100)
        case .mark(let size): size.steps
        case .number: ParameterSteps(1...Int(Int32.max))
        }
    }
}

/// These parameters share Mark.width storage. Keep the conversion identical
/// for the menu, scroll wheel, resize handles and the rendered image.
enum MarkSize {
    case diameter, mosaic, blur

    var steps: ParameterSteps {
        ParameterSteps(self == .diameter ? 10...256 : 2...80, step: 2)
    }

    private var pixelsPerWidth: CGFloat { self == .diameter ? 10 : 4 }

    func pixels(for width: CGFloat) -> CGFloat { width * pixelsPerWidth }
    func width(for pixels: CGFloat) -> CGFloat { pixels / pixelsPerWidth }

    func displayValue(for width: CGFloat) -> Int { Int(pixels(for: width).rounded()) }

    var presets: [Int] { [2, 3, 5, 8, 12].map(displayValue(for:)) }

    func title(_ value: Int) -> String {
        switch self {
        case .diameter: L10n.badgeSize(String(value))
        case .blur: L10n.blurRadius(String(value))
        case .mosaic: L10n.blockSize(String(value))
        }
    }
}

extension Tool {
    var markSize: MarkSize? {
        switch self {
        case .number: .diameter
        case .mosaic: .mosaic
        case .blur: .blur
        default: nil
        }
    }
}
