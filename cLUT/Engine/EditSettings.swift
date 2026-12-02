import CoreGraphics

/// Hue, saturation and luminance shift for one color band, each −100…100.
nonisolated struct HSLAdjust: Codable, Equatable {
    var hue: Double = 0
    var saturation: Double = 0
    var luminance: Double = 0
    var isZero: Bool { hue == 0 && saturation == 0 && luminance == 0 }
}

nonisolated enum ColorBand: Int, CaseIterable, Identifiable {
    case red, orange, yellow, green, aqua, blue, purple, magenta
    var id: Int { rawValue }
    var title: String {
        ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"][rawValue]
    }
    var swatch: (Double, Double, Double) {
        [(1, 0.30, 0.30), (1, 0.60, 0.24), (1, 0.85, 0.30), (0.36, 0.83, 0.42),
         (0.24, 0.84, 0.82), (0.30, 0.55, 1), (0.60, 0.42, 1), (1, 0.37, 0.82)][rawValue]
    }
}

nonisolated enum CurveChannel: String, CaseIterable, Identifiable {
    case rgb = "RGB", red = "Red", green = "Green", blue = "Blue"
    var id: String { rawValue }
}

/// Tone curves. Points are 0…1, sorted by x, first at x = 0 and last at x = 1.
nonisolated struct Curves: Codable, Equatable {
    static let identity = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)]

    var rgb = Curves.identity
    var red = Curves.identity
    var green = Curves.identity
    var blue = Curves.identity

    subscript(_ channel: CurveChannel) -> [CGPoint] {
        get {
            switch channel {
            case .rgb: rgb
            case .red: red
            case .green: green
            case .blue: blue
            }
        }
        set {
            switch channel {
            case .rgb: rgb = newValue
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }

    func isIdentity(_ channel: CurveChannel) -> Bool { self[channel] == Curves.identity }
    var isIdentity: Bool { CurveChannel.allCases.allSatisfy { isIdentity($0) } }

    /// Monotone cubic interpolation (Fritsch–Carlson): a smooth curve through the points that never overshoots.
    static func sample(_ points: [CGPoint], count: Int = 256) -> [Double] {
        let p = points.sorted { $0.x < $1.x }
        let n = p.count
        guard n >= 2 else { return (0..<count).map { Double($0) / Double(count - 1) } }
        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = Double(p[i + 1].x - p[i].x)
            d[i] = dx > 0 ? Double(p[i + 1].y - p[i].y) / dx : 0
        }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]
        m[n - 1] = d[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2
            }
        }
        for i in 0..<(n - 1) where d[i] == 0 {
            m[i] = 0
            m[i + 1] = 0
        }
        for i in 0..<(n - 1) where d[i] != 0 {
            let a = m[i] / d[i], b = m[i + 1] / d[i]
            let s = a * a + b * b
            if s > 9 {
                let t = 3 / s.squareRoot()
                m[i] = t * a * d[i]
                m[i + 1] = t * b * d[i]
            }
        }
        var out = [Double](repeating: 0, count: count)
        var seg = 0
        for k in 0..<count {
            let x = Double(k) / Double(count - 1)
            while seg < n - 2 && x > Double(p[seg + 1].x) { seg += 1 }
            let x0 = Double(p[seg].x), x1 = Double(p[seg + 1].x)
            let h = max(x1 - x0, 1e-9)
            let t = min(max((x - x0) / h, 0), 1)
            let y0 = Double(p[seg].y), y1 = Double(p[seg + 1].y)
            let t2 = t * t, t3 = t2 * t
            let y = (2 * t3 - 3 * t2 + 1) * y0 + (t3 - 2 * t2 + t) * h * m[seg]
                + (-2 * t3 + 3 * t2) * y1 + (t3 - t2) * h * m[seg + 1]
            out[k] = min(max(y, 0), 1)
        }
        return out
    }
}

/// Split toning: one tint for the shadows and one for the highlights.
/// Hues are in degrees, amounts 0…100, balance −100…100.
nonisolated struct SplitToning: Codable, Equatable {
    var shadowHue: Double = 215
    var shadowAmount: Double = 0
    var highlightHue: Double = 35
    var highlightAmount: Double = 0
    var balance: Double = 0
    var isZero: Bool { shadowAmount == 0 && highlightAmount == 0 }
}

/// Everything changed on one photo or video.
///
/// The look (preset, sliders, color tools, effects) can be copied, pasted and saved as a preset.
/// Intensity, fade, glow, grain, blur and sharpness are 0…100; the other sliders are −100…100.
///
/// Framing and video settings belong to one item only: `rotation` is in quarter turns clockwise,
/// `straighten` in degrees (−45…45), `crop` is normalized with a top-left origin,
/// and trim times are in seconds (`trimEnd == nil` means the end of the clip).
nonisolated struct EditSettings: Equatable, Codable {
    static let fullFrame = CGRect(x: 0, y: 0, width: 1, height: 1)

    var preset: Preset?
    var intensity: Double = 100
    var adjustments: [Adjustment: Double] = [:]
    var highlights: Double = 0
    var blacks: Double = 0
    var hsl = [HSLAdjust](repeating: HSLAdjust(), count: ColorBand.allCases.count)
    var curves = Curves()
    var split = SplitToning()
    var fade: Double = 0
    var dehaze: Double = 0
    var glow: Double = 0
    var vignette: Double = 0
    var grain: Double = 0
    var blur: Double = 0
    var sharpness: Double = 0

    var rotation = 0
    var flipH = false
    var flipV = false
    var straighten: Double = 0
    var crop = EditSettings.fullFrame

    var trimStart: Double = 0
    var trimEnd: Double?
    var muted = false

    func adjustment(_ a: Adjustment) -> Double { adjustments[a] ?? 0 }

    var ignoringCrop: EditSettings {
        var copy = self
        copy.crop = EditSettings.fullFrame
        return copy
    }

    init() {}

    var framingOnly: EditSettings {
        var framing = pictureFraming
        framing.trimStart = trimStart
        framing.trimEnd = trimEnd
        framing.muted = muted
        return framing
    }

    var pictureFraming: EditSettings {
        var framing = EditSettings()
        framing.rotation = rotation
        framing.flipH = flipH
        framing.flipV = flipV
        framing.straighten = straighten
        framing.crop = crop
        return framing
    }

    // MARK: - Look

    var look: EditSettings {
        var look = self
        look.rotation = 0
        look.flipH = false
        look.flipV = false
        look.straighten = 0
        look.crop = EditSettings.fullFrame
        look.trimStart = 0
        look.trimEnd = nil
        look.muted = false
        return look
    }

    func pasting(_ groups: Set<EditGroup>, from source: EditSettings) -> EditSettings {
        var result = self
        if groups.contains(.preset) {
            result.preset = source.preset
            result.intensity = source.intensity
        }
        for group in [EditGroup.light, .color] where groups.contains(group) {
            for adjustment in group.adjustments { result.adjustments[adjustment] = source.adjustments[adjustment] }
        }
        if groups.contains(.light) {
            result.highlights = source.highlights
            result.blacks = source.blacks
        }
        if groups.contains(.hsl) { result.hsl = source.hsl }
        if groups.contains(.curves) { result.curves = source.curves }
        if groups.contains(.split) { result.split = source.split }
        if groups.contains(.effects) {
            result.fade = source.fade
            result.dehaze = source.dehaze
            result.glow = source.glow
            result.vignette = source.vignette
            result.grain = source.grain
            result.blur = source.blur
            result.sharpness = source.sharpness
        }
        return result
    }

    func summary(of group: EditGroup) -> String? {
        let parts = items(in: group)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    var changeList: [String] { EditGroup.allCases.flatMap { items(in: $0) } }

    private func items(in group: EditGroup) -> [String] {
        func plain(_ name: String, _ value: Double) -> String? {
            value == 0 ? nil : "\(name) \(Int(value))"
        }
        func sign(_ name: String, _ value: Double) -> String? {
            value == 0 ? nil : "\(name) \(value > 0 ? "+" : "")\(Int(value))"
        }
        switch group {
        case .preset:
            guard let preset else { return [] }
            return ["\(preset.name) · \(Int(intensity))%"]
        case .light:
            let measured = group.adjustments.compactMap { sign($0.title, adjustment($0)) }
            return measured + [sign("Highlights", highlights), sign("Blacks", blacks)].compactMap { $0 }
        case .color:
            return group.adjustments.compactMap { sign($0.title, adjustment($0)) }
        case .hsl:
            let bands = ColorBand.allCases.filter { !hsl[$0.rawValue].isZero }.map(\.title)
            return bands.isEmpty ? [] : ["HSL: " + bands.joined(separator: ", ")]
        case .curves:
            let channels = CurveChannel.allCases.filter { !curves.isIdentity($0) }.map(\.rawValue)
            return channels.isEmpty ? [] : ["Curves: " + channels.joined(separator: ", ")]
        case .split:
            return split.isZero ? [] : ["Split toning"]
        case .effects:
            return [plain("Fade", fade), sign("Dehaze", dehaze), plain("Glow", glow),
                    sign("Vignette", vignette), plain("Grain", grain), plain("Blur", blur),
                    plain("Sharpness", sharpness)].compactMap { $0 }
        }
    }

    static func == (lhs: EditSettings, rhs: EditSettings) -> Bool {
        lhs.preset == rhs.preset && lhs.intensity == rhs.intensity
            && lhs.adjustments.filter { $0.value != 0 } == rhs.adjustments.filter { $0.value != 0 }
            && lhs.highlights == rhs.highlights && lhs.blacks == rhs.blacks
            && lhs.hsl == rhs.hsl && lhs.curves == rhs.curves && lhs.split == rhs.split
            && lhs.fade == rhs.fade && lhs.dehaze == rhs.dehaze && lhs.glow == rhs.glow
            && lhs.vignette == rhs.vignette && lhs.grain == rhs.grain && lhs.blur == rhs.blur
            && lhs.sharpness == rhs.sharpness
            && lhs.rotation == rhs.rotation && lhs.flipH == rhs.flipH && lhs.flipV == rhs.flipV
            && lhs.straighten == rhs.straighten && lhs.crop == rhs.crop
            && lhs.trimStart == rhs.trimStart && lhs.trimEnd == rhs.trimEnd && lhs.muted == rhs.muted
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case preset, intensity, adjustments, highlights, blacks, hsl, curves, split
        case fade, dehaze, glow, vignette, grain, blur, sharpness
        case rotation, flipH, flipV, straighten, crop
        case trimStart, trimEnd, muted
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys, default value: Double = 0) throws -> Double {
            try c.decodeIfPresent(Double.self, forKey: key) ?? value
        }
        if let id = try c.decodeIfPresent(String.self, forKey: .preset) {
            preset = Preset.all.first { $0.id == id }
        }
        intensity = try number(.intensity, default: 100)
        let stored = try c.decodeIfPresent([String: Double].self, forKey: .adjustments) ?? [:]
        for (key, value) in stored {
            if let adjustment = Adjustment(rawValue: key) { adjustments[adjustment] = value }
        }
        highlights = try number(.highlights)
        blacks = try number(.blacks)
        if let bands = try c.decodeIfPresent([HSLAdjust].self, forKey: .hsl), bands.count == hsl.count {
            hsl = bands
        }
        curves = try c.decodeIfPresent(Curves.self, forKey: .curves) ?? Curves()
        split = try c.decodeIfPresent(SplitToning.self, forKey: .split) ?? SplitToning()
        fade = try number(.fade)
        dehaze = try number(.dehaze)
        glow = try number(.glow)
        vignette = try number(.vignette)
        grain = try number(.grain)
        blur = try number(.blur)
        sharpness = try number(.sharpness)
        rotation = try c.decodeIfPresent(Int.self, forKey: .rotation) ?? 0
        flipH = try c.decodeIfPresent(Bool.self, forKey: .flipH) ?? false
        flipV = try c.decodeIfPresent(Bool.self, forKey: .flipV) ?? false
        straighten = try number(.straighten)
        crop = try c.decodeIfPresent(CGRect.self, forKey: .crop) ?? EditSettings.fullFrame
        trimStart = try number(.trimStart)
        trimEnd = try c.decodeIfPresent(Double.self, forKey: .trimEnd)
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(preset?.id, forKey: .preset)
        try c.encode(intensity, forKey: .intensity)
        try c.encode(Dictionary(uniqueKeysWithValues: adjustments.filter { $0.value != 0 }
            .map { ($0.key.rawValue, $0.value) }), forKey: .adjustments)
        try c.encode(highlights, forKey: .highlights)
        try c.encode(blacks, forKey: .blacks)
        try c.encode(hsl, forKey: .hsl)
        try c.encode(curves, forKey: .curves)
        try c.encode(split, forKey: .split)
        try c.encode(fade, forKey: .fade)
        try c.encode(dehaze, forKey: .dehaze)
        try c.encode(glow, forKey: .glow)
        try c.encode(vignette, forKey: .vignette)
        try c.encode(grain, forKey: .grain)
        try c.encode(blur, forKey: .blur)
        try c.encode(sharpness, forKey: .sharpness)
        try c.encode(rotation, forKey: .rotation)
        try c.encode(flipH, forKey: .flipH)
        try c.encode(flipV, forKey: .flipV)
        try c.encode(straighten, forKey: .straighten)
        try c.encode(crop, forKey: .crop)
        if trimStart != 0 { try c.encode(trimStart, forKey: .trimStart) }
        try c.encodeIfPresent(trimEnd, forKey: .trimEnd)
        if muted { try c.encode(muted, forKey: .muted) }
    }
}

nonisolated enum CropAspect: String, CaseIterable, Identifiable {
    case free = "Free"
    case original = "Original"
    case square = "1:1"
    case portrait45 = "4:5"
    case portrait34 = "3:4"
    case story = "9:16"
    case wide = "16:9"

    var id: String { rawValue }

    func ratio(frameAspect: CGFloat) -> CGFloat? {
        switch self {
        case .free: nil
        case .original: frameAspect
        case .square: 1
        case .portrait45: 4.0 / 5.0
        case .portrait34: 3.0 / 4.0
        case .story: 9.0 / 16.0
        case .wide: 16.0 / 9.0
        }
    }
}

nonisolated enum EditGroup: String, CaseIterable, Identifiable {
    case preset = "Preset", light = "Light", color = "Color", hsl = "HSL"
    case curves = "Curves", split = "Split toning", effects = "Effects"

    var id: String { rawValue }

    var adjustments: [Adjustment] {
        switch self {
        case .light: [.brightness, .contrast, .shadows, .whites]
        case .color: [.saturation, .temperature, .tint]
        default: []
        }
    }
}
