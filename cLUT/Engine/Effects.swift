import CoreImage
import Foundation

nonisolated enum Kernels {
    private static let library: Data? = Bundle.main
        .url(forResource: "default", withExtension: "metallib")
        .flatMap { try? Data(contentsOf: $0) }

    static let blur: CIKernel? = general("blur19")
    static let curves: CIKernel? = general("curves")
    static let grain: CIColorKernel? = color("grain")
    static let toneHB: CIColorKernel? = color("toneHB")
    static let hsl: CIColorKernel? = color("hslAdjust")
    static let splitTone: CIColorKernel? = color("splitTone")
    static let fadeDehaze: CIColorKernel? = color("fadeDehaze")
    static let brightPass: CIColorKernel? = color("brightPass")
    static let glowMix: CIColorKernel? = color("glowMix")
    static let unsharp: CIColorKernel? = color("unsharp")
    static let vignette: CIColorKernel? = color("vignette")

    private static func general(_ name: String) -> CIKernel? {
        library.flatMap { try? CIKernel(functionName: name, fromMetalLibraryData: $0) }
    }

    private static func color(_ name: String) -> CIColorKernel? {
        library.flatMap { try? CIColorKernel(functionName: name, fromMetalLibraryData: $0) }
    }

    static var loadError: String? {
        if library == nil { return "default.metallib is missing from the bundle." }
        let all: [Any?] = [blur, curves, grain, toneHB, hsl, splitTone, fadeDehaze,
                           brightPass, glowMix, unsharp, vignette]
        return all.contains { $0 == nil } ? "Could not load some image kernels." : nil
    }

    static func padding(_ pad: CGFloat) -> CIKernelROICallback {
        { _, rect in rect.insetBy(dx: -pad, dy: -pad) }
    }

    static func curvesROI(_ table: CGRect) -> CIKernelROICallback {
        { index, rect in index == 1 ? table : rect }
    }
}

nonisolated enum Effects {
    static func orientation(_ quarterTurns: Int) -> CGImagePropertyOrientation {
        [.up, .right, .down, .left][((quarterTurns % 4) + 4) % 4]
    }

    static func geometry(_ image: CIImage, edit: EditSettings, applyCrop: Bool) -> CIImage {
        var img = image.oriented(orientation(edit.rotation)).movedToOrigin()
        let width = img.extent.width, height = img.extent.height

        if edit.flipH || edit.flipV {
            let flip = CGAffineTransform(translationX: edit.flipH ? width : 0, y: edit.flipV ? height : 0)
                .scaledBy(x: edit.flipH ? -1 : 1, y: edit.flipV ? -1 : 1)
            img = img.transformed(by: flip)
        }

        if edit.straighten != 0 {
            img = straightened(img, degreesClockwise: edit.straighten)
        }

        guard applyCrop, edit.crop != EditSettings.fullFrame else { return img }
        return cropped(img, to: edit.crop)
    }

    private static func straightened(_ image: CIImage, degreesClockwise: Double) -> CIImage {
        let width = image.extent.width, height = image.extent.height
        let angle = -degreesClockwise * .pi / 180
        let cosA = abs(cos(angle)), sinA = abs(sin(angle))
        let coverScale = max((width * cosA + height * sinA) / width, (width * sinA + height * cosA) / height)
        let transform = CGAffineTransform(translationX: width / 2, y: height / 2)
            .rotated(by: angle)
            .scaledBy(x: coverScale, y: coverScale)
            .translatedBy(x: -width / 2, y: -height / 2)
        return image.clampedToExtent()
            .transformed(by: transform)
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private static func cropped(_ image: CIImage, to normalizedTopLeftRect: CGRect) -> CIImage {
        let width = image.extent.width, height = image.extent.height
        let crop = normalizedTopLeftRect
        let w = min(width, max(1, (width * crop.width).rounded()))
        let h = min(height, max(1, (height * crop.height).rounded()))
        let x = min(max(0, (width * crop.minX).rounded()), width - w)
        let top = (height * crop.minY).rounded()
        let y = min(max(0, height - top - h), height - h)
        return image.cropped(to: CGRect(x: x, y: y, width: w, height: h)).movedToOrigin()
    }

    // MARK: - Color tools

    static func tone(_ image: CIImage, edit e: EditSettings) -> CIImage {
        var img = image
        let extent = image.extent

        if e.highlights != 0 || e.blacks != 0, let kernel = Kernels.toneHB {
            img = kernel.apply(extent: extent, arguments: [img, Float(e.highlights / 100), Float(e.blacks / 100)]) ?? img
        }

        if e.hsl.contains(where: { !$0.isZero }), let kernel = Kernels.hsl {
            func bands(_ value: (HSLAdjust) -> Double, from first: Int) -> CIVector {
                CIVector(x: value(e.hsl[first]) / 100, y: value(e.hsl[first + 1]) / 100,
                         z: value(e.hsl[first + 2]) / 100, w: value(e.hsl[first + 3]) / 100)
            }
            img = kernel.apply(extent: extent, arguments: [
                img,
                bands(\.hue, from: 0), bands(\.hue, from: 4),
                bands(\.saturation, from: 0), bands(\.saturation, from: 4),
                bands(\.luminance, from: 0), bands(\.luminance, from: 4),
            ]) ?? img
        }

        if !e.curves.isIdentity, let kernel = Kernels.curves, let table = curveTable(e.curves) {
            img = kernel.apply(extent: extent, roiCallback: Kernels.curvesROI(table.extent),
                               arguments: [img, table]) ?? img
        }

        if !e.split.isZero, let kernel = Kernels.splitTone {
            img = kernel.apply(extent: extent, arguments: [
                img,
                hueColor(e.split.shadowHue), hueColor(e.split.highlightHue),
                Float(e.split.shadowAmount / 100), Float(e.split.highlightAmount / 100),
                Float(e.split.balance / 100),
            ]) ?? img
        }

        if e.fade != 0 || e.dehaze != 0, let kernel = Kernels.fadeDehaze {
            img = kernel.apply(extent: extent, arguments: [img, Float(e.fade / 100), Float(e.dehaze / 100)]) ?? img
        }
        return img
    }

    /// 256×1 lookup table: for each input level, R, G and B after the RGB curve and then the channel curve.
    static func curveTable(_ curves: Curves) -> CIImage? {
        let master = Curves.sample(curves.rgb)
        let red = Curves.sample(curves.red), green = Curves.sample(curves.green), blue = Curves.sample(curves.blue)

        func lookup(_ table: [Double], _ value: Double) -> Double {
            let x = min(max(value, 0), 1) * 255
            let i = Int(x), fraction = x - Double(i)
            return i >= 255 ? table[255] : table[i] * (1 - fraction) + table[i + 1] * fraction
        }

        var pixels = [Float](repeating: 1, count: 256 * 4)
        for i in 0..<256 {
            let level = master[i]
            pixels[i * 4] = Float(lookup(red, level))
            pixels[i * 4 + 1] = Float(lookup(green, level))
            pixels[i * 4 + 2] = Float(lookup(blue, level))
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(bitmapData: data, bytesPerRow: 256 * 4 * MemoryLayout<Float>.size,
                       size: CGSize(width: 256, height: 1), format: .RGBAf, colorSpace: nil)
    }

    static func hueColor(_ degrees: Double) -> CIVector {
        let sector = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let x = 1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1)
        let rgb: (Double, Double, Double)
        switch Int(sector) {
        case 0: rgb = (1, x, 0)
        case 1: rgb = (x, 1, 0)
        case 2: rgb = (0, 1, x)
        case 3: rgb = (0, x, 1)
        case 4: rgb = (x, 0, 1)
        default: rgb = (1, 0, x)
        }
        return CIVector(x: rgb.0, y: rgb.1, z: rgb.2)
    }

    // MARK: - Effects

    /// Glow: bright areas blurred by 3% of the short side and screened over the image.
    static func glow(_ image: CIImage, amount: Double) -> CIImage {
        guard amount > 0, let bright = Kernels.brightPass, let mix = Kernels.glowMix else { return image }
        let extent = image.extent
        guard let highlights = bright.apply(extent: extent, arguments: [image]) else { return image }
        let soft = gaussian(highlights, sigma: 0.03 * Double(extent.shortSide))
        return mix.apply(extent: extent, arguments: [image, soft, Float(amount)]) ?? image
    }

    static func vignette(_ image: CIImage, amount: Double) -> CIImage {
        guard amount != 0, let kernel = Kernels.vignette else { return image }
        let e = image.extent
        return kernel.apply(extent: e, arguments: [
            image, Float(amount),
            CIVector(x: e.midX, y: e.midY), CIVector(x: e.width / 2, y: e.height / 2),
        ]) ?? image
    }

    /// Sharpness: unsharp mask with a radius of 0.08% of the short side.
    static func sharpen(_ image: CIImage, amount: Double) -> CIImage {
        guard amount > 0, let kernel = Kernels.unsharp else { return image }
        let extent = image.extent
        let soft = gaussian(image, sigma: max(0.8, 0.0008 * Double(extent.shortSide)))
        return kernel.apply(extent: extent, arguments: [image, soft, Float(amount * 1.5)]) ?? image
    }

    /// Blur: Gaussian with sigma = amount × 2% of the short side.
    static func blur(_ image: CIImage, amount: Double) -> CIImage {
        guard amount > 0 else { return image }
        return gaussian(image, sigma: amount * 0.02 * Double(image.extent.shortSide))
    }

    static func gaussian(_ image: CIImage, sigma: Double) -> CIImage {
        guard sigma > 0, let kernel = Kernels.blur else { return image }
        let extent = image.extent
        let step = CGFloat(sigma / 3)
        let padding = 9 * step + 2

        func pass(_ input: CIImage, direction: CIVector) -> CIImage {
            kernel.apply(extent: extent, roiCallback: Kernels.padding(padding),
                         arguments: [input.clampedToExtent(), direction]) ?? input
        }
        let horizontal = pass(image, direction: CIVector(x: step, y: 0))
        return pass(horizontal, direction: CIVector(x: 0, y: step))
    }

    /// Grain: about 900 cells across the short side. Each video frame gets its own offset, so the grain moves like film.
    static func grain(_ image: CIImage, amount: Double, frame: Int? = nil) -> CIImage {
        guard amount > 0, let kernel = Kernels.grain else { return image }
        let extent = image.extent
        let cellsPerPixel = 900 / extent.shortSide
        var offset = CIVector(x: 0, y: 0)
        if let frame {
            offset = CIVector(x: (Double(frame) * 137.13).truncatingRemainder(dividingBy: 997),
                              y: (Double(frame) * 311.71).truncatingRemainder(dividingBy: 991))
        }
        return kernel.apply(extent: extent,
                            arguments: [image, Float(amount), Float(cellsPerPixel), offset]) ?? image
    }
}

extension CIImage {
    nonisolated func movedToOrigin() -> CIImage {
        transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
    }
}

extension CGRect {
    nonisolated var shortSide: CGFloat { min(width, height) }
}
