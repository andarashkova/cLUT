import SwiftUI

struct ZoomablePhoto: View {
    @Bindable var model: EditorModel

    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @GestureState private var holding = false
    @State private var isPinching = false
    @State private var panOrigin: CGSize?

    private let maxScale: CGFloat = 8
    private let doubleTapScale: CGFloat = 2.5

    var body: some View {
        GeometryReader { geo in
            let container = geo.size
            let fitted = fittedSize(in: container)

            photo(fitted: fitted)
                .frame(width: fitted.width, height: fitted.height)
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: container.width, height: container.height)
                .contentShape(Rectangle())
                .gesture(holdGesture)
                .simultaneousGesture(magnifyGesture(container: container, fitted: fitted))
                .simultaneousGesture(panGesture(container: container, fitted: fitted))
                .simultaneousGesture(doubleTapGesture(container: container, fitted: fitted))
                .onChange(of: holding) { _, isHolding in
                    model.showingOriginal = isHolding
                    refreshDetail(container: container, fitted: fitted)
                }
                .onChange(of: model.edit) { _, _ in
                    refreshDetail(container: container, fitted: fitted)
                }
                .onChange(of: model.edit.rotation) { _, _ in resetZoom() }
                .onChange(of: model.edit.crop) { _, _ in resetZoom() }
        }
        .clipped()
    }

    // MARK: - Content

    @ViewBuilder
    private func photo(fitted: CGSize) -> some View {
        let showOriginal = model.showingOriginal
        ZStack(alignment: .topLeading) {
            if let image = showOriginal ? (model.originalPreview ?? model.preview) : model.preview {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)
            }
            if scale > 1.05, let tile = model.detail,
               tile.original == showOriginal, tile.edit == model.edit {
                Image(uiImage: tile.image)
                    .resizable()
                    .frame(width: tile.region.width * fitted.width,
                           height: tile.region.height * fitted.height)
                    .offset(x: tile.region.minX * fitted.width,
                            y: tile.region.minY * fitted.height)
            }
        }
    }

    private func fittedSize(in container: CGSize) -> CGSize {
        guard let size = model.preview?.size, size.width > 0, size.height > 0,
              container.width > 0, container.height > 0 else { return container }
        let fit = min(container.width / size.width, container.height / size.height)
        return CGSize(width: size.width * fit, height: size.height * fit)
    }

    // MARK: - Gestures

    private var holdGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.3, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($holding) { value, state, _ in
                if case .second(true, _) = value { state = true }
            }
    }

    private func magnifyGesture(container: CGSize, fitted: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                isPinching = true
                let newScale = min(max(baseScale * value.magnification, 1), maxScale)
                let anchor = CGSize(width: value.startLocation.x - container.width / 2,
                                    height: value.startLocation.y - container.height / 2)
                let ratio = newScale / baseScale
                scale = newScale
                offset = clamped(CGSize(width: anchor.width - (anchor.width - baseOffset.width) * ratio,
                                        height: anchor.height - (anchor.height - baseOffset.height) * ratio),
                                 container: container, fitted: fitted)
            }
            .onEnded { _ in
                isPinching = false
                if scale < 1.02 { resetZoom() }
                baseScale = scale
                baseOffset = offset
                refreshDetail(container: container, fitted: fitted)
            }
    }

    private func panGesture(container: CGSize, fitted: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard scale > 1, !isPinching else {
                    panOrigin = nil
                    return
                }
                if panOrigin == nil {
                    panOrigin = value.translation
                    baseOffset = offset
                }
                let start = panOrigin ?? .zero
                let moved = CGSize(width: baseOffset.width + value.translation.width - start.width,
                                   height: baseOffset.height + value.translation.height - start.height)
                offset = clamped(moved, container: container, fitted: fitted)
            }
            .onEnded { _ in
                panOrigin = nil
                guard !isPinching else { return }
                baseOffset = offset
                refreshDetail(container: container, fitted: fitted)
            }
    }

    private func doubleTapGesture(container: CGSize, fitted: CGSize) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                withAnimation(.spring(duration: 0.3)) {
                    if scale > 1.02 {
                        scale = 1
                        offset = .zero
                    } else {
                        let anchor = CGSize(width: value.location.x - container.width / 2,
                                            height: value.location.y - container.height / 2)
                        scale = doubleTapScale
                        offset = clamped(CGSize(width: -anchor.width * (doubleTapScale - 1),
                                                height: -anchor.height * (doubleTapScale - 1)),
                                         container: container, fitted: fitted)
                    }
                }
                baseScale = scale
                baseOffset = offset
                refreshDetail(container: container, fitted: fitted)
            }
    }

    // MARK: - Helpers

    private func clamped(_ proposed: CGSize, container: CGSize, fitted: CGSize) -> CGSize {
        let maxX = max(0, (fitted.width * scale - container.width) / 2)
        let maxY = max(0, (fitted.height * scale - container.height) / 2)
        return CGSize(width: min(max(proposed.width, -maxX), maxX),
                      height: min(max(proposed.height, -maxY), maxY))
    }

    private func resetZoom() {
        scale = 1
        baseScale = 1
        offset = .zero
        baseOffset = .zero
        model.clearDetail()
    }

    private func visibleRegion(container: CGSize, fitted: CGSize) -> CGRect {
        let width = min(1, container.width / (fitted.width * scale))
        let height = min(1, container.height / (fitted.height * scale))
        let centerX = 0.5 - offset.width / (fitted.width * scale)
        let centerY = 0.5 - offset.height / (fitted.height * scale)
        let x = min(max(centerX - width / 2, 0), 1 - width)
        let y = min(max(centerY - height / 2, 0), 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func refreshDetail(container: CGSize, fitted: CGSize) {
        guard scale > 1.05 else {
            model.clearDetail()
            return
        }
        model.requestDetail(region: visibleRegion(container: container, fitted: fitted),
                            original: model.showingOriginal)
    }
}
