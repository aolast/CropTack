import Foundation

// Capture once when the overlay opens. G only changes the session's enabled flag.
struct CapturePreferences: Codable, Equatable {
    private static let key = "captureAids"
    private typealias Guide = DesignTokens.CaptureGuide
    static let widths: [CGFloat] = [1, Guide.width, 2, 2.5]
    static let opacities: [CGFloat] = [0.5, 0.7, Guide.opacity, 1]
    static let shades: [CGFloat] = [0.2, Guide.shade, 0.5, 0.65]
    static let borders: [CGFloat] = [1, Guide.border, 3]
    static let cells: [CGFloat] = [6, Guide.cell, 10]

    var crosshair = true
    var thirds = true
    var magnifier = true
    var width = Guide.width
    var opacity = Guide.opacity
    var shade = Guide.shade
    var border = Guide.border
    var cell = Guide.cell

    static func load(_ defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
              let value = try? PropertyListDecoder().decode(Self.self, from: data),
              value.crosshair || value.thirds || value.magnifier,
              widths.contains(value.width), opacities.contains(value.opacity),
              shades.contains(value.shade), borders.contains(value.border), cells.contains(value.cell)
        else { return Self() }
        return value
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? PropertyListEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

struct AlignmentPreferences {
    static let distances: [CGFloat] = [0, 2, 3, 5]
    static let widths: [CGFloat] = [1, 1.5]
    let distance: CGFloat
    let width: CGFloat

    init(_ defaults: UserDefaults = .standard) {
        let distance = defaults.object(forKey: "alignmentDistance") as? Double ?? 3
        self.distance = Self.distances.contains(distance) ? distance : 3
        let width = defaults.double(forKey: "alignmentWidth")
        self.width = Self.widths.contains(width) ? width : 1
    }
}
