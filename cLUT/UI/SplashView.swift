import SwiftUI
import UIKit

struct SplashView: View {
    var onFinished: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    private static let fontName = "Unbounded-Light"
    private static let size: CGFloat = 36
    private static let tracking: CGFloat = 0.02 * size
    private static let typed = Array("olor of ")
    private static let pauseAfterIndex = 3
    private static let opticalLift: CGFloat = 0.045
    private static let particleCanvas = CGSize(width: 900, height: 700)
    private static let wordOffsetInCanvas = CGPoint(x: 350, y: 330)

    private static let cColor = Color(hex: 0xF4C7A1)
    private static let typedColors: [Color] = [
        Color(hex: 0xF2B58C), Color(hex: 0xEB9E86), Color(hex: 0xE79BA8), Color(hex: 0xD7A0CF),
        .clear,
        Color(hex: 0xB4A6E6), Color(hex: 0x93B6EC),
        .clear,
    ]
    private static let lutColors: [Color] = [Color(hex: 0x8CC6E0), Color(hex: 0x93D3C3), Color(hex: 0xA8DDAA)]

    private static let grainPalette: [(Double, Double, Double)] = [
        0xF4C7A1, 0xF2B58C, 0xEB9E86, 0xE79BA8, 0xD7A0CF, 0xB4A6E6, 0x93B6EC, 0x8CC6E0, 0x93D3C3, 0xA8DDAA,
    ].map { (Double(($0 >> 16) & 0xFF) / 255, Double(($0 >> 8) & 0xFF) / 255, Double($0 & 0xFF) / 255) }

    private let widths: [CGFloat] = SplashView.typed.map { character in
        let font = UIFont(name: SplashView.fontName, size: SplashView.size)
            ?? .systemFont(ofSize: SplashView.size, weight: .light)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .kern: SplashView.tracking]
        return ceil((String(character) as NSString).size(withAttributes: attributes).width)
    }

    @State private var introDone = false
    @State private var widthOn = Array(repeating: false, count: SplashView.typed.count)
    @State private var inkOn = Array(repeating: false, count: SplashView.typed.count)
    @State private var cursorShown = false
    @State private var cursorOn = true
    @State private var finished = false
    @State private var tinted = false

    @State private var particles: [Particle] = []
    @State private var evaporationStart: Date?
    @State private var textHidden = false

    private var font: Font { .custom(SplashView.fontName, size: SplashView.size) }
    private let easeWidth = Animation.timingCurve(0.25, 0.8, 0.25, 1, duration: 0.112)

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                HStack(spacing: 0) {
                    word("c", color: tinted ? SplashView.cColor : .white)
                    ForEach(SplashView.typed.indices, id: \.self) { i in
                        letter(i)
                    }
                    cursor
                    ForEach(Array("LUT").indices, id: \.self) { i in
                        word(String(Array("LUT")[i]), color: tinted ? SplashView.lutColors[i] : .white)
                    }
                }
                .opacity(textHidden ? 0 : (introDone ? 1 : 0))
                .scaleEffect(introDone ? 1 : 0.96)
                .blur(radius: introDone ? 0 : 6)
                .overlay(alignment: .topLeading) { particleLayer }
                .offset(y: -geo.size.height * SplashView.opticalLift)
                .accessibilityElement()
                .accessibilityLabel("cLUT")
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .task { await play() }
    }

    // MARK: - Pieces

    private func word(_ text: String, color: Color = .white) -> some View {
        Text(text)
            .font(font)
            .tracking(SplashView.tracking)
            .foregroundStyle(color)
            .fixedSize()
    }

    private func letter(_ i: Int) -> some View {
        Text(String(SplashView.typed[i]))
            .font(font)
            .tracking(SplashView.tracking)
            .foregroundStyle(SplashView.typedColors[i])
            .fixedSize()
            .opacity(inkOn[i] ? 1 : 0)
            .offset(y: inkOn[i] ? 0 : 0.12 * SplashView.size)
            .blur(radius: inkOn[i] ? 0 : 3)
            .frame(width: widthOn[i] ? widths[i] : 0, alignment: .leading)
    }

    private var cursor: some View {
        Color.clear
            .frame(width: 0, height: SplashView.size)
            .overlay {
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: SplashView.size * 0.95)
                    .opacity(cursorShown && cursorOn ? 1 : 0)
            }
    }

    // MARK: - Evaporation

    struct Particle {
        let origin: CGPoint
        let velocity: CGVector
        let delay: Double
        let life: Double
        let size: CGFloat
        let wobble: Double
        let tint: (r: Double, g: Double, b: Double)
    }

    @ViewBuilder
    private var particleLayer: some View {
        if let start = evaporationStart {
            TimelineView(.animation) { timeline in
                Canvas { context, _ in
                    let elapsed = timeline.date.timeIntervalSince(start)
                    for particle in particles {
                        let age = elapsed - particle.delay
                        var x = particle.origin.x, y = particle.origin.y
                        var alpha = 1.0
                        var size = particle.size
                        var colorAmount = 0.0
                        if age > 0 {
                            let progress = age / particle.life
                            guard progress < 1 else { continue }
                            let acceleration = 1 + 1.6 * age
                            x += particle.velocity.dx * age * acceleration + sin(age * 7 + particle.wobble) * 3 * progress
                            y += particle.velocity.dy * age * acceleration + cos(age * 6 + particle.wobble) * 3 * progress
                            alpha = (1 - progress) * (1 - progress)
                            size *= 1 - 0.5 * progress
                            colorAmount = min(1, progress * 3)
                        }
                        context.opacity = alpha
                        let tint = particle.tint
                        let color = Color(red: 1 + (tint.r - 1) * colorAmount,
                                          green: 1 + (tint.g - 1) * colorAmount,
                                          blue: 1 + (tint.b - 1) * colorAmount)
                        context.fill(Path(CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)),
                                     with: .color(color))
                    }
                }
                .frame(width: SplashView.particleCanvas.width, height: SplashView.particleCanvas.height)
                .offset(x: -SplashView.wordOffsetInCanvas.x, y: -SplashView.wordOffsetInCanvas.y)
            }
            .allowsHitTesting(false)
        }
    }

    private func makeParticles() -> [Particle] {
        let renderer = ImageRenderer(content: HStack(spacing: 0) {
            ForEach(Array("cLUT").map(String.init), id: \.self) { word($0) }
        })
        renderer.scale = displayScale
        guard let image = renderer.cgImage, let alphas = alphaChannel(of: image) else { return [] }

        let pixelWidth = image.width, pixelHeight = image.height
        let step = max(1, Int(displayScale * 1.2))
        let wordSize = CGSize(width: CGFloat(pixelWidth) / displayScale, height: CGFloat(pixelHeight) / displayScale)
        let center = CGPoint(x: wordSize.width / 2, y: wordSize.height / 2)
        var result: [Particle] = []
        for row in stride(from: 0, to: pixelHeight, by: step) {
            for column in stride(from: 0, to: pixelWidth, by: step) {
                guard alphas[row * pixelWidth + column] > 110 else { continue }
                let x = CGFloat(column) / displayScale, y = CGFloat(row) / displayScale
                let outward = CGVector(dx: (x - center.x) / wordSize.width, dy: (y - center.y) / wordSize.height).normalized
                let randomAngle = Double.random(in: 0...(2 * .pi))
                let direction = CGVector(dx: 0.55 * outward.dx + 0.45 * cos(randomAngle),
                                         dy: 0.55 * outward.dy + 0.45 * sin(randomAngle)).normalized
                let speed = CGFloat.random(in: 22...95)
                result.append(Particle(
                    origin: CGPoint(x: x + SplashView.wordOffsetInCanvas.x, y: y + SplashView.wordOffsetInCanvas.y),
                    velocity: CGVector(dx: direction.dx * speed, dy: direction.dy * speed),
                    delay: .random(in: 0...0.35),
                    life: .random(in: 0.7...1.25),
                    size: .random(in: 1.1...2.2),
                    wobble: .random(in: 0...(2 * .pi)),
                    tint: grainColor(at: Double(x / wordSize.width))))
            }
        }
        return result
    }

    private func alphaChannel(of image: CGImage) -> [UInt8]? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    private func grainColor(at fraction: Double) -> (r: Double, g: Double, b: Double) {
        let palette = SplashView.grainPalette
        let position = min(max(fraction + .random(in: -0.22...0.22), 0), 0.999)
        let color = palette[Int(position * Double(palette.count))]
        return (color.0, color.1, color.2)
    }

    private func evaporate() async {
        particles = makeParticles()
        guard !particles.isEmpty else { return }
        evaporationStart = .now
        textHidden = true
        let longestLife = particles.map { $0.delay + $0.life }.max() ?? 1
        await sleep(longestLife * 1000 + 100)
    }

    // MARK: - Timeline

    private func play() async {
        withAnimation(.easeOut(duration: reduceMotion ? 0.3 : 0.8)) { introDone = true }
        if reduceMotion {
            await sleep(900)
            finish()
            return
        }
        await sleep(800 + 700)

        cursorShown = true
        await blink(ms: 800)
        cursorOn = true

        withAnimation(.easeInOut(duration: 0.9)) { tinted = true }
        for i in SplashView.typed.indices {
            if finished { return }
            withAnimation(easeWidth) { widthOn[i] = true }
            withAnimation(.easeOut(duration: 0.16)) { inkOn[i] = true }
            var delay = 80 * Double.random(in: 0.65...1.35)
            if i == SplashView.pauseAfterIndex { delay += 220 }
            await sleep(delay)
        }

        await blink(ms: 1400)
        cursorOn = true

        withAnimation(.easeInOut(duration: 0.5)) { tinted = false }
        for i in SplashView.typed.indices.reversed() {
            if finished { return }
            withAnimation(easeWidth) { widthOn[i] = false }
            withAnimation(.easeOut(duration: 0.08)) { inkOn[i] = false }
            await sleep(48)
        }
        await sleep(120)

        await blink(ms: 600)
        withAnimation(.easeOut(duration: 0.25)) { cursorShown = false }
        await sleep(450)

        if finished { return }
        await evaporate()
        finish()
    }

    private func blink(ms: Double) async {
        let interval = 400.0
        var elapsed = 0.0
        while elapsed < ms, !finished {
            await sleep(min(interval, ms - elapsed))
            cursorOn.toggle()
            elapsed += interval
        }
    }

    private func sleep(_ ms: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(ms)))
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        onFinished()
    }
}

#Preview {
    SplashView(onFinished: {})
}

private extension CGVector {
    var normalized: CGVector {
        let length = max(0.001, (dx * dx + dy * dy).squareRoot())
        return CGVector(dx: dx / length, dy: dy / length)
    }
}
