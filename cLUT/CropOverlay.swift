import SwiftUI

struct CropOverlay: View {
    @Binding var crop: CGRect
    let ratio: CGFloat?
    let frameAspect: CGFloat
    var onEnd: () -> Void = {}

    @State private var dragStart: CGRect?
    private let minSize: CGFloat = 0.05

    nonisolated enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let rect = CGRect(x: crop.minX * size.width,
                              y: crop.minY * size.height,
                              width: crop.width * size.width,
                              height: crop.height * size.height)

            ZStack(alignment: .topLeading) {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: size))
                    p.addRect(rect)
                }
                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                Path { p in
                    for i in 1...2 {
                        let x = rect.minX + rect.width * CGFloat(i) / 3
                        p.move(to: CGPoint(x: x, y: rect.minY))
                        p.addLine(to: CGPoint(x: x, y: rect.maxY))
                        let y = rect.minY + rect.height * CGFloat(i) / 3
                        p.move(to: CGPoint(x: rect.minX, y: y))
                        p.addLine(to: CGPoint(x: rect.maxX, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.35), lineWidth: 1)
                .allowsHitTesting(false)

                Rectangle()
                    .stroke(Color.white, lineWidth: 1.5)
                    .contentShape(Rectangle())
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .gesture(moveGesture(size: size))

                ForEach(Corner.allCases, id: \.self) { corner in
                    CornerBracket(corner: corner)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .square))
                        .frame(width: 20, height: 20)
                        .offset(x: corner.isLeft ? 8 : -8, y: corner.isTop ? 8 : -8)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .position(x: corner.isLeft ? rect.minX : rect.maxX,
                                  y: corner.isTop ? rect.minY : rect.maxY)
                        .gesture(resizeGesture(corner, size: size))
                }
            }
        }
    }

    private func moveGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragStart == nil { dragStart = crop }
                guard let start = dragStart else { return }
                var next = start
                next.origin.x = min(max(0, start.minX + value.translation.width / size.width), 1 - start.width)
                next.origin.y = min(max(0, start.minY + value.translation.height / size.height), 1 - start.height)
                crop = next
            }
            .onEnded { _ in
                dragStart = nil
                onEnd()
            }
    }

    private func resizeGesture(_ corner: Corner, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragStart == nil { dragStart = crop }
                guard let start = dragStart else { return }

                let anchor = CGPoint(x: corner.isLeft ? start.maxX : start.minX,
                                     y: corner.isTop ? start.maxY : start.minY)
                let dragged = CGPoint(x: (corner.isLeft ? start.minX : start.maxX) + value.translation.width / size.width,
                                      y: (corner.isTop ? start.minY : start.maxY) + value.translation.height / size.height)
                let maxWidth = corner.isLeft ? anchor.x : 1 - anchor.x
                let maxHeight = corner.isTop ? anchor.y : 1 - anchor.y

                var width = min(max(corner.isLeft ? anchor.x - dragged.x : dragged.x - anchor.x, minSize), maxWidth)
                var height = min(max(corner.isTop ? anchor.y - dragged.y : dragged.y - anchor.y, minSize), maxHeight)
                if let ratio {
                    height = width * frameAspect / ratio
                    if height > maxHeight {
                        height = maxHeight
                        width = height * ratio / frameAspect
                    }
                }
                crop = CGRect(x: corner.isLeft ? anchor.x - width : anchor.x,
                              y: corner.isTop ? anchor.y - height : anchor.y,
                              width: width, height: height)
            }
            .onEnded { _ in
                dragStart = nil
                onEnd()
            }
    }
}

nonisolated private struct CornerBracket: Shape {
    let corner: CropOverlay.Corner

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let x = corner.isLeft ? rect.minX : rect.maxX
        let y = corner.isTop ? rect.minY : rect.maxY
        path.move(to: CGPoint(x: x, y: corner.isTop ? rect.maxY : rect.minY))
        path.addLine(to: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: corner.isLeft ? rect.maxX : rect.minX, y: y))
        return path
    }
}
