import CoreImage
import ImageIO
import Foundation

nonisolated struct Preset: Identifiable, Hashable {
    let id: String
    let name: String
    /// Family letter + number: S light, W warm, P pink, C cool, N neutral, M monochrome.
    let code: String

    static let all: [Preset] = [
        Preset(id: "salted_caramel",   name: "Linen",    code: "S1"),
        Preset(id: "lemon_pie",        name: "Sand",     code: "S2"),
        Preset(id: "vanilla_scoop",    name: "Oat",      code: "S3"),
        Preset(id: "chocolate",        name: "Walnut",   code: "W1"),
        Preset(id: "breakfast_time",   name: "Smoke",    code: "W2"),
        Preset(id: "hazelnut",         name: "Clay",     code: "W3"),
        Preset(id: "sorbet",           name: "Peach",    code: "W4"),
        Preset(id: "kombucha",         name: "Mauve",    code: "P1"),
        Preset(id: "pahlava",          name: "Blush",    code: "P2"),
        Preset(id: "blueberry_nights", name: "Slate",    code: "C1"),
        Preset(id: "ramen",            name: "Sage",     code: "C2"),
        Preset(id: "barcelona",        name: "Stone",    code: "N1"),
        Preset(id: "black_sezame",     name: "Graphite", code: "M1"),
        Preset(id: "oreo_cookie",      name: "Chalk",    code: "M2"),
    ]
}

/// Measured color slider, −100…100. Each has a LUT for +100 and for −100;
/// a value v applies the matching LUT with strength |v| / 100.
/// Cases are listed in pipeline order.
nonisolated enum Adjustment: String, CaseIterable, Identifiable {
    case brightness = "bri"
    case contrast = "con"
    case saturation = "sat"
    case shadows = "shd"
    case temperature = "tmp"
    case tint = "tnt"
    case whites = "wht"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .brightness: "Brightness"
        case .contrast: "Contrast"
        case .saturation: "Saturation"
        case .shadows: "Shadows"
        case .temperature: "Temperature"
        case .tint: "Tint"
        case .whites: "Whites"
        }
    }

    func lutSlug(for value: Double) -> String {
        rawValue + (value > 0 ? "_plus" : "_minus")
    }
}

nonisolated final class PresetEngine: @unchecked Sendable {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    static let maxRenderSide: CGFloat = 4096

    let context = CIContext(options: [
        .workingColorSpace: PresetEngine.sRGB,
        .workingFormat: CIFormat.RGBAh,
        .cacheIntermediates: false,
    ])

    private var lutCache: [String: CubeLUT] = [:]
    private let lock = NSLock()

    func lut(slug: String) throws -> CubeLUT {
        lock.lock()
        defer { lock.unlock() }
        if let cached = lutCache[slug] { return cached }
        let lut = try CubeLUT.load(slug: slug)
        lutCache[slug] = lut
        return lut
    }

    func apply(_ image: CIImage, edit: EditSettings, applyCrop: Bool = true, frame: Int? = nil) -> CIImage {
        var result = Effects.geometry(image, edit: edit, applyCrop: applyCrop)
        result = color(result, edit: edit)
        result = Effects.tone(result, edit: edit)
        result = Effects.glow(result, amount: edit.glow / 100)
        result = Effects.vignette(result, amount: edit.vignette / 100)
        result = Effects.blur(result, amount: edit.blur / 100)
        result = Effects.sharpen(result, amount: edit.sharpness / 100)
        result = Effects.grain(result, amount: edit.grain / 100, frame: frame)
        return result
    }

    func color(_ image: CIImage, edit: EditSettings) -> CIImage {
        var result = image.applyingFilter("CIColorClamp")
        if let preset = edit.preset {
            result = applyLUT(slug: preset.id, to: result, strength: edit.intensity / 100)
        }
        for adjustment in Adjustment.allCases {
            let value = edit.adjustment(adjustment)
            guard value != 0 else { continue }
            result = applyLUT(slug: adjustment.lutSlug(for: value), to: result, strength: abs(value) / 100)
        }
        return result
    }

    /// Intensity: out = in + (LUT(in) − in) · strength, in sRGB-encoded values.
    private func applyLUT(slug: String, to input: CIImage, strength: Double) -> CIImage {
        guard strength > 0, let lut = try? lut(slug: slug) else { return input }

        let graded = input.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": lut.size,
            "inputCubeData": lut.data,
            "inputColorSpace": PresetEngine.sRGB,
        ])

        if strength >= 1 { return graded }
        return input.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: graded,
            kCIInputTimeKey: strength,
        ])
    }

    func downscaled(_ image: CIImage, maxSide: CGFloat) -> CIImage {
        let longest = max(image.extent.width, image.extent.height)
        guard longest > maxSide else { return image }
        return scaled(image, by: maxSide / longest)
    }

    func scaled(_ image: CIImage, by scale: CGFloat) -> CIImage {
        let e = image.extent
        let scaled = image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: scale,
            kCIInputAspectRatioKey: 1.0,
        ])
        let rect = CGRect(x: e.minX * scale, y: e.minY * scale,
                          width: max(1, (e.width * scale).rounded(.down)),
                          height: max(1, (e.height * scale).rounded(.down)))
        return scaled
            .cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    func cgImage(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: PresetEngine.sRGB)
    }

    func pngData(_ image: CIImage) -> Data? {
        context.pngRepresentation(of: image, format: .RGBA8, colorSpace: PresetEngine.sRGB)
    }

    func jpegData(_ image: CIImage, quality: Double = 0.95) -> Data? {
        let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: image, colorSpace: PresetEngine.sRGB, options: [key: quality])
    }

    func renderRegion(of source: CIImage, edit: EditSettings, normalizedTopLeftRegion region: CGRect,
                      maxSide: CGFloat) -> (image: CGImage, region: CGRect)? {
        let output = apply(downscaled(source, maxSide: Self.maxRenderSide), edit: edit)
        let e = output.extent
        var rect = CGRect(x: e.minX + region.minX * e.width,
                          y: e.minY + (1 - region.maxY) * e.height,
                          width: region.width * e.width,
                          height: region.height * e.height).integral.intersection(e)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let exact = CGRect(x: (rect.minX - e.minX) / e.width,
                           y: 1 - (rect.maxY - e.minY) / e.height,
                           width: rect.width / e.width,
                           height: rect.height / e.height)
        var image = output
        let k = min(1, maxSide / max(rect.width, rect.height))
        if k < 1 {
            image = output.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: k, kCIInputAspectRatioKey: 1.0,
            ])
            rect = CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k)
                .integral.intersection(image.extent)
        }
        guard let cg = context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: PresetEngine.sRGB)
        else { return nil }
        return (cg, exact)
    }

    func outputSize(of image: CIImage, edit: EditSettings) -> CGSize {
        Effects.geometry(image, edit: edit, applyCrop: true).extent.size
    }
}
