import SwiftUI

// MARK: - Color

struct ColorPanel: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CapsuleSegments(items: EditorModel.ColorMode.allCases.map { ($0, $0.rawValue) },
                                selection: $model.colorMode)
                    .frame(maxWidth: 260)
                Spacer()
                Button("Reset") { model.resetColor() }
                    .font(Theme.font(14, .medium))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)

            switch model.colorMode {
            case .hsl: hsl
            case .split: split
            }
        }
    }

    private var hsl: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(ColorBand.allCases) { band in
                    let isSelected = band == model.band
                    let isChanged = !model.edit.hsl[band.rawValue].isZero
                    Button { model.band = band } label: {
                        Circle()
                            .fill(Color(red: band.swatch.0, green: band.swatch.1, blue: band.swatch.2))
                            .frame(width: 26, height: 26)
                            .padding(3)
                            .overlay {
                                Circle().stroke(isSelected ? Theme.text : (isChanged ? Theme.muted : .clear),
                                                lineWidth: isSelected ? 2 : 1)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(band.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            row(model.band.title + " hue", \.hue)
            row("Saturation", \.saturation)
            row("Luminance", \.luminance)
        }
        .padding(.bottom, 10)
    }

    private func row(_ title: String, _ key: WritableKeyPath<HSLAdjust, Double>) -> some View {
        SliderRow(title: title, value: Binding(get: { model.hslValue(key) },
                                               set: { model.setHSL(key, $0) }),
                  range: -100...100, onCommit: { model.commit() })
    }

    private var split: some View {
        VStack(spacing: 4) {
            HueRow(title: "Shadows", hue: Binding(get: { model.edit.split.shadowHue },
                                                  set: { model.setSplit(\.shadowHue, $0) }),
                   onCommit: { model.commit() })
            SliderRow(title: "Amount", value: Binding(get: { model.edit.split.shadowAmount },
                                                      set: { model.setSplit(\.shadowAmount, $0) }),
                      range: 0...100, onCommit: { model.commit() })
            HueRow(title: "Highlights", hue: Binding(get: { model.edit.split.highlightHue },
                                                     set: { model.setSplit(\.highlightHue, $0) }),
                   onCommit: { model.commit() })
            SliderRow(title: "Amount", value: Binding(get: { model.edit.split.highlightAmount },
                                                      set: { model.setSplit(\.highlightAmount, $0) }),
                      range: 0...100, onCommit: { model.commit() })
            SliderRow(title: "Balance", value: Binding(get: { model.edit.split.balance },
                                                       set: { model.setSplit(\.balance, $0) }),
                      range: -100...100, onCommit: { model.commit() })
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var onCommit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(Theme.font(14))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .frame(width: 96, alignment: .leading)
            Slider(value: $value, in: range, step: 1, onEditingChanged: { if !$0 { onCommit() } })
                .tint(Theme.accent)
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    value = 0
                    onCommit()
                })
            Text(range.lowerBound < 0 && value > 0 ? "+\(Int(value))" : "\(Int(value))")
                .font(Theme.font(14, .semibold))
                .monospacedDigit()
                .frame(width: 40, alignment: .trailing)
        }
        .padding(.horizontal, 20)
    }
}

struct HueRow: View {
    let title: String
    @Binding var hue: Double
    var onCommit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(Theme.font(14))
                .foregroundStyle(Theme.secondary)
                .frame(width: 96, alignment: .leading)
            Slider(value: $hue, in: 0...360, step: 1, onEditingChanged: { if !$0 { onCommit() } })
                .tint(.clear)
                .background {
                    Capsule()
                        .fill(LinearGradient(colors: stride(from: 0.0, through: 360, by: 60).map {
                            Color(hue: $0 / 360, saturation: 0.75, brightness: 1)
                        }, startPoint: .leading, endPoint: .trailing))
                        .frame(height: 6)
                }
            Circle()
                .fill(Color(hue: hue / 360, saturation: 0.75, brightness: 1))
                .frame(width: 18, height: 18)
                .frame(width: 40, alignment: .trailing)
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Curves

struct CurvesPanel: View {
    @Bindable var model: EditorModel

    private func color(_ channel: CurveChannel) -> Color {
        switch channel {
        case .rgb: Theme.text
        case .red: Color(hex: 0xFF6B6B)
        case .green: Color(hex: 0x5BD46B)
        case .blue: Color(hex: 0x5B9BFF)
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(CurveChannel.allCases) { channel in
                    let isSelected = channel == model.channel
                    Button { model.channel = channel } label: {
                        Text(channel.rawValue)
                            .font(Theme.font(13, .medium))
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(isSelected ? color(channel) : .clear, in: Capsule())
                            .overlay { if !isSelected { Capsule().stroke(Theme.outline, lineWidth: 1) } }
                            .foregroundStyle(isSelected ? Theme.onAccent : color(channel))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button("Reset") { model.resetCurve() }
                    .font(Theme.font(14, .medium))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)

            CurveEditor(points: model.edit.curves[model.channel],
                        others: CurveChannel.allCases.filter { $0 != model.channel }
                            .map { (model.edit.curves[$0], color($0).opacity(0.35)) },
                        tint: color(model.channel),
                        onChange: { model.setCurve($0) },
                        onCommit: { model.commit() })
                .frame(height: 170)
                .padding(.horizontal, 20)

            Text("Tap to add a point · drag to move · double-tap a point to remove it")
                .font(Theme.font(11))
                .foregroundStyle(Theme.muted)
                .padding(.bottom, 8)
        }
    }
}

struct CurveEditor: View {
    let points: [CGPoint]
    let others: [([CGPoint], Color)]
    let tint: Color
    var onChange: ([CGPoint]) -> Void
    var onCommit: () -> Void

    @State private var dragIndex: Int?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Path { path in
                    for i in 1..<4 {
                        let x = size.width * CGFloat(i) / 4
                        let y = size.height * CGFloat(i) / 4
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                }
                .stroke(Theme.border, lineWidth: 1)
                Rectangle().stroke(Theme.outline, lineWidth: 1)
                Path { path in
                    path.move(to: CGPoint(x: 0, y: size.height))
                    path.addLine(to: CGPoint(x: size.width, y: 0))
                }
                .stroke(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                ForEach(others.indices, id: \.self) { i in
                    curvePath(others[i].0, size).stroke(others[i].1, lineWidth: 1)
                }
                curvePath(points, size).stroke(tint, lineWidth: 2)

                ForEach(points.indices, id: \.self) { i in
                    Circle()
                        .fill(Theme.bg)
                        .overlay(Circle().stroke(tint, lineWidth: 2))
                        .frame(width: 14, height: 14)
                        .position(screen(points[i], size))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(size))
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { removePoint(near: $0.location, size) })
            .simultaneousGesture(SpatialTapGesture(count: 1).onEnded { addPoint(at: $0.location, size) })
        }
        .accessibilityElement()
        .accessibilityLabel("Tone curve")
    }

    private let hitRadius: CGFloat = 28
    private let minPointSpacing: CGFloat = 0.02
    private let maxPoints = 10

    private func screen(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: (1 - point.y) * size.height)
    }

    private func unit(_ location: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: min(max(location.x / size.width, 0), 1), y: min(max(1 - location.y / size.height, 0), 1))
    }

    private func curvePath(_ curve: [CGPoint], _ size: CGSize) -> Path {
        let samples = Curves.sample(curve, count: 96)
        return Path { path in
            for (i, y) in samples.enumerated() {
                let point = CGPoint(x: CGFloat(i) / CGFloat(samples.count - 1) * size.width,
                                    y: (1 - CGFloat(y)) * size.height)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }

    private func nearest(_ location: CGPoint, _ size: CGSize) -> Int? {
        let distances = points.indices.map { index in
            let point = screen(points[index], size)
            return (index, hypot(point.x - location.x, point.y - location.y))
        }
        guard let closest = distances.min(by: { $0.1 < $1.1 }), closest.1 < hitRadius else { return nil }
        return closest.0
    }

    private func dragGesture(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if dragIndex == nil {
                    if let index = nearest(value.startLocation, size) {
                        dragIndex = index
                    } else {
                        startDraggingNewPoint(at: value.startLocation, size)
                        return
                    }
                }
                guard let index = dragIndex, points.indices.contains(index) else { return }
                var updated = points
                var point = unit(value.location, size)
                if index == 0 {
                    point.x = 0
                } else if index == updated.count - 1 {
                    point.x = 1
                } else {
                    point.x = min(max(point.x, updated[index - 1].x + minPointSpacing),
                                  updated[index + 1].x - minPointSpacing)
                }
                updated[index] = point
                onChange(updated)
            }
            .onEnded { _ in
                dragIndex = nil
                onCommit()
            }
    }

    private func startDraggingNewPoint(at location: CGPoint, _ size: CGSize) {
        let point = unit(location, size)
        let updated = (points + [point]).sorted { $0.x < $1.x }
        dragIndex = updated.firstIndex(of: point)
        onChange(updated)
    }

    private func addPoint(at location: CGPoint, _ size: CGSize) {
        guard nearest(location, size) == nil, points.count < maxPoints else { return }
        let x = unit(location, size).x
        guard x > minPointSpacing, x < 1 - minPointSpacing,
              !points.contains(where: { abs($0.x - x) < 2 * minPointSpacing }) else { return }
        let y = Curves.sample(points, count: 256)[Int((x * 255).rounded())]
        onChange((points + [CGPoint(x: x, y: y)]).sorted { $0.x < $1.x })
        onCommit()
    }

    private func removePoint(near location: CGPoint, _ size: CGSize) {
        guard let index = nearest(location, size), index > 0, index < points.count - 1 else { return }
        var updated = points
        updated.remove(at: index)
        onChange(updated)
        onCommit()
    }
}
