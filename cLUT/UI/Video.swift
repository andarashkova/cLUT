import SwiftUI
import AVFoundation
import CoreImage
import Photos

nonisolated final class EditBox: @unchecked Sendable {
    private let lock = NSLock()
    private var edit = EditSettings()
    private var showsOriginal = false

    func set(_ edit: EditSettings, original: Bool) {
        lock.withLock {
            self.edit = edit
            showsOriginal = original
        }
    }

    func read() -> (edit: EditSettings, showsOriginal: Bool) {
        lock.withLock { (edit, showsOriginal) }
    }
}

nonisolated extension CMTime {
    init(seconds: Double) {
        self.init(seconds: seconds, preferredTimescale: 600)
    }
}

@Observable
final class VideoController {
    let player = AVPlayer()
    private(set) var duration: Double = 0
    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false
    private(set) var isReady = false
    var errorText: String?

    private let engine: PresetEngine
    private let box = EditBox()
    private var asset: AVAsset?
    private var orientedSize = CGSize(width: 1920, height: 1080)
    private var trackTransform = CGAffineTransform.identity
    private var framing = EditSettings()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    private let previewSide: CGFloat = 1280
    private let stripFrameCount = 10
    private let maxIdleRefreshRate = 30.0

    init(engine: PresetEngine) {
        self.engine = engine
    }

    // MARK: - Loading

    func load(assetID: String, edit: EditSettings) async {
        do {
            let av = try await Library.avAsset(localIdentifier: assetID)
            asset = av
            guard let track = try await av.loadTracks(withMediaType: .video).first else {
                errorText = "This video has no picture track."
                return
            }
            let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
            orientedSize = natural.applyingTrackTransform(transform)
            trackTransform = transform
            duration = try await av.load(.duration).seconds

            box.set(edit, original: false)
            framing = edit.pictureFraming
            let item = AVPlayerItem(asset: av)
            item.videoComposition = try await makeComposition(for: edit)
            player.replaceCurrentItem(with: item)
            player.actionAtItemEnd = .none
            observe(item)
            isReady = true
            applyTrimAndSound(edit)
            Task { await makeStrip(av) }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func observe(_ item: AVPlayerItem) {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20),
                                                      queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.currentTime = t.seconds }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                             object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.player.seek(to: CMTime(seconds: self.trimStart), toleranceBefore: .zero, toleranceAfter: .zero)
                if self.isPlaying { self.player.play() }
            }
        }
    }

    func stop() {
        player.pause()
        isPlaying = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
    }

    // MARK: - Playback

    func togglePlay() {
        if isPlaying {
            player.pause()
        } else {
            activatePlaybackAudio()
            player.play()
        }
        isPlaying.toggle()
    }

    func pause() {
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
    }

    func seek(to seconds: Double) {
        currentTime = seconds
        player.seek(to: CMTime(seconds: seconds), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func activatePlaybackAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    // MARK: - Edits

    private var lastRefresh = Date.distantPast
    private var refreshPending = false

    func update(edit: EditSettings, showOriginal: Bool) {
        box.set(edit, original: showOriginal)
        guard isReady, let item = player.currentItem else { return }
        applyTrimAndSound(edit)
        if edit.pictureFraming != framing {
            framing = edit.pictureFraming
            Task {
                if let composition = try? await makeComposition(for: edit) { item.videoComposition = composition }
            }
            return
        }
        refreshFrame()
    }

    // MARK: - Trim and sound

    private(set) var trimStart: Double = 0
    private(set) var trimEnd: Double = 0

    private func applyTrimAndSound(_ edit: EditSettings) {
        player.isMuted = edit.muted
        let start = min(max(edit.trimStart, 0), duration)
        let end = min(edit.trimEnd ?? duration, duration)
        guard start != trimStart || end != trimEnd else { return }
        trimStart = start
        trimEnd = end
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: end)
        if currentTime < start || currentTime > end { seek(to: start) }
    }

    private(set) var strip: [UIImage] = []

    private func makeStrip(_ av: AVAsset) async {
        let generator = AVAssetImageGenerator(asset: av)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        var images: [UIImage] = []
        for i in 0..<stripFrameCount {
            let time = CMTime(seconds: duration * (Double(i) + 0.5) / Double(stripFrameCount))
            if let result = try? await generator.image(at: time) { images.append(UIImage(cgImage: result.image)) }
        }
        strip = images
    }

    private func refreshFrame() {
        guard !isPlaying, let item = player.currentItem else { return }
        let now = Date()
        guard now.timeIntervalSince(lastRefresh) > 1 / maxIdleRefreshRate else {
            if !refreshPending {
                refreshPending = true
                Task {
                    try? await Task.sleep(for: .milliseconds(40))
                    refreshPending = false
                    refreshFrame()
                }
            }
            return
        }
        lastRefresh = now
        item.videoComposition = item.videoComposition?.mutableCopy() as? AVVideoComposition
    }

    private func makeComposition(for edit: EditSettings) async throws -> AVVideoComposition {
        guard let asset else { throw Library.VideoImportError.unreadable }
        let scale = min(1, previewSide / max(orientedSize.width, orientedSize.height))
        let frameSize = CGSize(width: (orientedSize.width * scale).rounded(),
                               height: (orientedSize.height * scale).rounded())
        let output = engine.outputSize(of: .blank(frameSize), edit: edit)

        let composition = try await AVMutableVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: VideoController.handler(box: box, engine: engine,
                                                                 oriented: orientedSize,
                                                                 transform: trackTransform, scale: scale))
        composition.renderSize = CGSize(width: max(2, output.width.rounded()), height: max(2, output.height.rounded()))
        composition.useStandardDynamicRange()
        return composition
    }

    nonisolated static func handler(box: EditBox, engine: PresetEngine, oriented: CGSize,
                                    transform: CGAffineTransform,
                                    scale: CGFloat,
                                    fill: CGSize? = nil) -> @Sendable (AVAsynchronousCIImageFilteringRequest) -> Void {
        { request in
            let (edit, showsOriginal) = box.read()
            var image = upright(request.sourceImage, oriented: oriented, transform: transform).movedToOrigin()
            if abs(scale - 1) > 0.0001 {
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    .cropped(to: CGRect(x: 0, y: 0, width: (oriented.width * scale).rounded(),
                                        height: (oriented.height * scale).rounded()))
            }
            let grainFrame = Int((request.compositionTime.seconds * 30).rounded())
            var output = engine.apply(image, edit: showsOriginal ? edit.framingOnly : edit, frame: grainFrame)
            if let fill {
                output = output.centerCropped(to: fill)
            }
            request.finish(with: output, context: engine.context)
        }
    }

    nonisolated private static func upright(_ frame: CIImage, oriented: CGSize,
                                            transform: CGAffineTransform) -> CIImage {
        let isSideways = abs(frame.extent.width - oriented.height) < 1
            && abs(frame.extent.height - oriented.width) < 1
            && abs(oriented.width - oriented.height) > 1
        guard isSideways else { return frame }
        let flipY = CGAffineTransform(scaleX: 1, y: -1)
        return frame.transformed(by: flipY.concatenating(transform).concatenating(flipY))
    }
}

// MARK: - Views

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ view: LayerView, context: Context) {}
}

struct VideoArea: View {
    @Bindable var model: EditorModel
    let video: VideoController
    @GestureState private var holding = false

    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var isPinching = false
    @State private var panOrigin: CGSize?

    private let maxZoom: CGFloat = 6
    private let doubleTapZoom: CGFloat = 2.5

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geo in
                let container = geo.size
                let fitted = fittedSize(in: container)
                ZStack {
                    if let preview = model.preview, !video.isReady {
                        Image(uiImage: preview).resizable().scaledToFit()
                    }
                    PlayerLayerView(player: video.player)
                        .opacity(video.isReady ? 1 : 0)
                }
                .frame(width: container.width, height: container.height)
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: container.width, height: container.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(holdGesture)
                .simultaneousGesture(magnify(container, fitted))
                .simultaneousGesture(pan(container, fitted))
                .simultaneousGesture(doubleTap(container, fitted))
                .onChange(of: holding) { _, isHolding in model.showingOriginal = isHolding }
                .onChange(of: model.edit.pictureFraming) { _, _ in resetZoom() }
            }
            .overlay {
                if let error = video.errorText {
                    Text(error)
                        .font(Theme.font(14))
                        .multilineTextAlignment(.center)
                        .padding(16)
                        .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
                        .padding(24)
                }
            }

            HStack(spacing: 10) {
                Button { video.togglePlay() } label: {
                    Image(systemName: video.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18))
                        .frame(width: 40, height: 40)
                        .background(Theme.control, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(video.isPlaying ? "Pause" : "Play")
                .disabled(!video.isReady)

                Slider(value: Binding(get: { min(max(video.currentTime, video.trimStart), video.trimEnd) },
                                      set: { video.seek(to: $0) }),
                       in: video.trimStart...max(video.trimEnd, video.trimStart + 0.1))
                    .tint(Theme.accent)
                    .disabled(!video.isReady)

                Text("\(clock(video.currentTime - video.trimStart)) / \(clock(video.trimEnd - video.trimStart))")
                    .font(Theme.font(12))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)

                Button { model.toggleMute() } label: {
                    Image(systemName: model.edit.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 15))
                        .frame(width: 36, height: 40)
                        .foregroundStyle(model.edit.muted ? Theme.secondary : Theme.text)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.edit.muted ? "Sound off. Turn on" : "Sound on. Turn off")
            }
        }
    }

    // MARK: - Zoom

    private func fittedSize(in container: CGSize) -> CGSize {
        guard let size = model.preview?.size, size.width > 0, size.height > 0,
              container.width > 0, container.height > 0 else { return container }
        let fit = min(container.width / size.width, container.height / size.height)
        return CGSize(width: size.width * fit, height: size.height * fit)
    }

    private var holdGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.3, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($holding) { value, state, _ in
                if case .second(true, _) = value { state = true }
            }
    }

    private func clamped(_ proposed: CGSize, _ container: CGSize, _ fitted: CGSize) -> CGSize {
        let maxX = max(0, (fitted.width * scale - container.width) / 2)
        let maxY = max(0, (fitted.height * scale - container.height) / 2)
        return CGSize(width: min(max(proposed.width, -maxX), maxX), height: min(max(proposed.height, -maxY), maxY))
    }

    private func magnify(_ container: CGSize, _ fitted: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                isPinching = true
                let newScale = min(max(baseScale * value.magnification, 1), maxZoom)
                let anchor = CGSize(width: value.startLocation.x - container.width / 2,
                                    height: value.startLocation.y - container.height / 2)
                let ratio = newScale / baseScale
                scale = newScale
                offset = clamped(CGSize(width: anchor.width - (anchor.width - baseOffset.width) * ratio,
                                        height: anchor.height - (anchor.height - baseOffset.height) * ratio),
                                 container, fitted)
            }
            .onEnded { _ in
                isPinching = false
                if scale < 1.02 { resetZoom() }
                baseScale = scale
                baseOffset = offset
            }
    }

    private func pan(_ container: CGSize, _ fitted: CGSize) -> some Gesture {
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
                offset = clamped(CGSize(width: baseOffset.width + value.translation.width - start.width,
                                        height: baseOffset.height + value.translation.height - start.height),
                                 container, fitted)
            }
            .onEnded { _ in
                panOrigin = nil
                if !isPinching { baseOffset = offset }
            }
    }

    private func doubleTap(_ container: CGSize, _ fitted: CGSize) -> some Gesture {
        SpatialTapGesture(count: 2).onEnded { value in
            withAnimation(.spring(duration: 0.3)) {
                if scale > 1.02 {
                    scale = 1
                    offset = .zero
                } else {
                    let anchor = CGSize(width: value.location.x - container.width / 2,
                                        height: value.location.y - container.height / 2)
                    scale = doubleTapZoom
                    offset = clamped(CGSize(width: -anchor.width * (doubleTapZoom - 1),
                                            height: -anchor.height * (doubleTapZoom - 1)),
                                     container, fitted)
                }
            }
            baseScale = scale
            baseOffset = offset
        }
    }

    private func resetZoom() {
        scale = 1
        baseScale = 1
        offset = .zero
        baseOffset = .zero
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let whole = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

struct TrimPanel: View {
    @Bindable var model: EditorModel
    let video: VideoController
    private let minLength = 1.0
    private let stripHeight: CGFloat = 56
    private let handleWidth: CGFloat = 22

    var body: some View {
        let duration = max(video.duration, 0.1)
        let start = model.edit.trimStart
        let end = model.edit.trimEnd ?? duration

        VStack(spacing: 12) {
            HStack {
                label("Start", start)
                Spacer()
                label("Length", end - start, strong: true)
                Spacer()
                label("End", end)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)

            GeometryReader { geo in
                let w = geo.size.width
                let startX = CGFloat(start / duration) * w
                let endX = CGFloat(end / duration) * w
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        ForEach(video.strip.indices, id: \.self) { i in
                            Image(uiImage: video.strip[i])
                                .resizable()
                                .scaledToFill()
                                .frame(width: w / CGFloat(max(video.strip.count, 1)), height: stripHeight)
                                .clipped()
                        }
                    }
                    .frame(width: w, height: stripHeight, alignment: .leading)
                    .background(Theme.control)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    Rectangle().fill(Color.black.opacity(0.6)).frame(width: max(0, startX), height: stripHeight)
                    Rectangle().fill(Color.black.opacity(0.6)).frame(width: max(0, w - endX), height: stripHeight)
                        .offset(x: endX)

                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.white, lineWidth: 3)
                        .frame(width: max(endX - startX, 2), height: stripHeight)
                        .offset(x: startX)
                        .allowsHitTesting(false)

                    handle.offset(x: startX - handleWidth / 2)
                        .gesture(drag(isStart: true, width: w, duration: duration))
                    handle.offset(x: endX - handleWidth / 2)
                        .gesture(drag(isStart: false, width: w, duration: duration))
                }
                .coordinateSpace(.named("trim"))
            }
            .frame(height: stripHeight)
            .padding(.horizontal, 24)

            HStack {
                Spacer()
                Button("Reset") { model.resetTrim() }
                    .font(Theme.font(14, .medium))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
    }

    private var handle: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.white)
            .frame(width: 10, height: stripHeight + 12)
            .overlay(Capsule().fill(Theme.onAccent.opacity(0.5)).frame(width: 2, height: 18))
            .frame(width: handleWidth, height: stripHeight + 20)
            .contentShape(Rectangle())
    }

    private func drag(isStart: Bool, width: CGFloat, duration: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("trim"))
            .onChanged { value in
                video.pause()
                let time = min(max(Double(value.location.x / width) * duration, 0), duration)
                var edit = model.edit
                let end = edit.trimEnd ?? duration
                if isStart {
                    edit.trimStart = min(time, end - minLength)
                    video.seek(to: edit.trimStart)
                } else {
                    let newEnd = max(time, edit.trimStart + minLength)
                    edit.trimEnd = newEnd >= duration - 0.05 ? nil : newEnd
                    video.seek(to: newEnd)
                }
                model.edit = edit
            }
            .onEnded { _ in model.commit() }
    }

    private func label(_ title: String, _ seconds: Double, strong: Bool = false) -> some View {
        VStack(spacing: 2) {
            Text(title).font(Theme.font(11)).foregroundStyle(Theme.muted)
            Text(String(format: "%d:%04.1f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60)))
                .font(Theme.font(14, strong ? .semibold : .regular))
                .monospacedDigit()
        }
    }
}

// MARK: - Export

nonisolated enum VideoExporter {
    static let maxSide = PresetEngine.maxRenderSide
    private static let fillOverscan: CGFloat = 1.002

    enum ExportError: LocalizedError {
        case noVideoTrack, cannotExport, failed(String)
        var errorDescription: String? {
            switch self {
            case .noVideoTrack: "This video has no picture track."
            case .cannotExport: "This video can't be exported."
            case .failed(let reason): "Export failed: \(reason)"
            }
        }
    }

    static func render(assetID: String, edit: EditSettings, engine: PresetEngine,
                       options: ExportOptions = ExportOptions(),
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = try await Library.avAsset(localIdentifier: assetID)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.noVideoTrack
        }
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let oriented = natural.applyingTrackTransform(transform)

        func editedSize(atScale scale: CGFloat) -> CGSize {
            let frame = CGSize(width: (oriented.width * scale).rounded(), height: (oriented.height * scale).rounded())
            return engine.outputSize(of: .blank(frame), edit: edit)
        }
        let fullScale = min(1, maxSide / max(oriented.width, oriented.height))
        let full = editedSize(atScale: fullScale)
        let target = options.size.pixels(for: full)
        let fitRatio = min(target.width / full.width, target.height / full.height)
        let coverRatio = max(target.width / full.width, target.height / full.height) * fillOverscan
        let scale = fullScale * (options.size.fill == nil ? min(fitRatio, 1) : coverRatio)

        let box = EditBox()
        box.set(edit, original: false)
        let composition = try await AVMutableVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: VideoController.handler(box: box, engine: engine, oriented: oriented,
                                                                 transform: transform, scale: scale,
                                                                 fill: options.size.fill))
        let output = options.size.fill ?? editedSize(atScale: scale)
        composition.renderSize = CGSize(width: output.width.evenFloor, height: output.height.evenFloor)
        composition.useStandardDynamicRange()

        guard let session = AVAssetExportSession(asset: asset, presetName: options.codec.preset)
                ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw ExportError.cannotExport
        }
        let fileType: AVFileType = session.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(Exporter.fileName(for: edit) + (fileType == .mp4 ? ".mp4" : ".mov"))
        session.videoComposition = composition
        if !options.keepMetadata {
            session.metadata = []
            session.metadataItemFilter = .forSharing()
        } else if options.removeLocation {
            session.metadataItemFilter = .forSharing()
        }
        let total = try await asset.load(.duration).seconds
        let start = min(max(edit.trimStart, 0), total)
        let end = min(edit.trimEnd ?? total, total)
        if start > 0 || end < total {
            session.timeRange = CMTimeRange(start: CMTime(seconds: start), end: CMTime(seconds: end))
        }
        if edit.muted {
            session.audioMix = try await silentMix(for: asset)
        }
        session.outputURL = url
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true

        let poll = Task {
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        await withTaskCancellationHandler {
            await session.export()
        } onCancel: {
            session.cancelExport()
        }
        poll.cancel()

        if session.status == .cancelled || Task.isCancelled {
            try? FileManager.default.removeItem(at: folder)
            throw CancellationError()
        }
        progress(1)
        guard session.status == .completed else {
            throw ExportError.failed(session.error?.localizedDescription ?? "unknown error")
        }
        return url
    }

    private static func silentMix(for asset: AVAsset) async throws -> AVAudioMix {
        let mix = AVMutableAudioMix()
        mix.inputParameters = try await asset.loadTracks(withMediaType: .audio).map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(0, at: .zero)
            return parameters
        }
        return mix
    }

    static func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw ExportError.failed("no access to Photos") }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: url, options: nil)
            request.creationDate = Date()
        }
    }
}

// MARK: - Helpers

nonisolated extension CGSize {
    func applyingTrackTransform(_ transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: self).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }
}

nonisolated extension CGFloat {
    var evenFloor: CGFloat { Swift.max(2, (self / 2).rounded(.down) * 2) }
}

nonisolated extension CIImage {
    static func blank(_ size: CGSize) -> CIImage {
        CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
    }

    func centerCropped(to size: CGSize) -> CIImage {
        let rect = CGRect(x: (extent.minX + (extent.width - size.width) / 2).rounded(),
                          y: (extent.minY + (extent.height - size.height) / 2).rounded(),
                          width: size.width, height: size.height)
        return cropped(to: rect).movedToOrigin()
    }
}

nonisolated extension AVMutableVideoComposition {
    func useStandardDynamicRange() {
        colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    }
}
