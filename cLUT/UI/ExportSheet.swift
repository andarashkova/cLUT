import SwiftUI
import Photos
import CoreImage
import ImageIO
import AVFoundation

nonisolated enum ExportFormat: String, CaseIterable {
    case jpeg = "JPEG", png = "PNG"
    var fileExtension: String { self == .jpeg ? "jpg" : "png" }
}

nonisolated enum ExportSize: String, CaseIterable, Identifiable {
    case original = "Original"
    case large = "Large"
    case medium = "Medium"
    case p1080 = "1080p"
    case p720 = "720p"
    case post = "Instagram post 4:5"
    case story = "Instagram story 9:16"

    var id: String { rawValue }

    static func choices(photos: Bool, videos: Bool) -> [ExportSize] {
        switch (photos, videos) {
        case (true, false): [.original, .large, .medium, .post, .story]
        case (false, true): [.original, .p1080, .p720, .post, .story]
        default: [.original, .post, .story]
        }
    }

    var fill: CGSize? {
        switch self {
        case .post: CGSize(width: 1080, height: 1350)
        case .story: CGSize(width: 1080, height: 1920)
        default: nil
        }
    }

    var longSide: CGFloat? {
        switch self {
        case .large: 2048
        case .medium: 1080
        default: nil
        }
    }

    var shortSide: CGFloat? {
        switch self {
        case .p1080: 1080
        case .p720: 720
        default: nil
        }
    }

    func pixels(for size: CGSize) -> CGSize {
        if let fill { return fill }
        if let shortSide {
            return size.downscaled(by: shortSide / min(size.width, size.height))
        }
        if let longSide {
            return size.downscaled(by: longSide / max(size.width, size.height))
        }
        return size
    }
}

nonisolated enum VideoCodec: String, CaseIterable {
    case hevc = "HEVC", h264 = "H.264"
    var preset: String { self == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality }
}

nonisolated struct ExportOptions {
    var format = ExportFormat.jpeg
    var quality = 95.0
    var size = ExportSize.original
    var codec = VideoCodec.hevc
    var keepMetadata = true
    var removeLocation = false
}

nonisolated enum Exporter {
    static let maxSide = PresetEngine.maxRenderSide

    static func fileName(for edit: EditSettings) -> String {
        "cLUT_" + (edit.preset.map { "\($0.name)_\($0.code)" } ?? "edit")
    }

    static func render(source: CIImage, edit: EditSettings, options: ExportOptions,
                       engine: PresetEngine) -> Data? {
        let base = engine.downscaled(source, maxSide: maxSide)
        let full = engine.outputSize(of: base, edit: edit)
        let target = options.size.pixels(for: full)

        let fitRatio = min(target.width / full.width, target.height / full.height)
        let coverRatio = max(target.width / full.width, target.height / full.height)
        let scale = min(options.size.fill == nil ? fitRatio : coverRatio, 1)
        let input = scale < 0.999 ? engine.scaled(base, by: scale) : base

        var output = engine.apply(input, edit: edit)

        if let fill = options.size.fill {
            let extent = output.extent
            if extent.width < fill.width || extent.height < fill.height {
                output = engine.scaled(output, by: max(fill.width / extent.width, fill.height / extent.height))
            }
            output = output.centerCropped(to: fill)
        }

        if options.keepMetadata {
            output = output.settingProperties(metadata(from: source, removeLocation: options.removeLocation))
        }

        switch options.format {
        case .jpeg: return engine.jpegData(output, quality: options.quality / 100)
        case .png: return engine.pngData(output)
        }
    }

    static func metadata(from source: CIImage, removeLocation: Bool) -> [String: Any] {
        let upright = CGImagePropertyOrientation.up.rawValue
        var properties = source.properties
        properties[kCGImagePropertyOrientation as String] = upright
        properties.removeValue(forKey: kCGImagePropertyPixelWidth as String)
        properties.removeValue(forKey: kCGImagePropertyPixelHeight as String)
        if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = upright
            properties[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        if removeLocation {
            properties.removeValue(forKey: kCGImagePropertyGPSDictionary as String)
        }
        return properties
    }

    static func saveToPhotos(_ data: Data) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.noPhotosAccess
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
            request.creationDate = Date()
        }
    }
}

nonisolated enum ExportError: LocalizedError {
    case renderFailed, noPhotosAccess
    var errorDescription: String? {
        switch self {
        case .renderFailed: "Could not render the photo."
        case .noPhotosAccess: "No access to Photos. Allow it in Settings → cLUT → Photos."
        }
    }
}

struct ExportItem: Identifiable {
    let id = UUID()
    let source: CIImage
    let edit: EditSettings
    let thumbnail: UIImage?
    var videoAssetID: String? = nil
    var isVideo: Bool { videoAssetID != nil }
}

func itemsLabel(photos: Int, videos: Int) -> String {
    var parts: [String] = []
    if photos > 0 { parts.append(photos == 1 ? "1 photo" : "\(photos) photos") }
    if videos > 0 { parts.append(videos == 1 ? "1 video" : "\(videos) videos") }
    return parts.joined(separator: " · ")
}

@Observable final class ExportRun {
    var fraction: Double?
}

struct ExportSheet: View {
    let items: [ExportItem]
    let engine: PresetEngine
    var onSaved: () -> Void = {}

    @State private var options = ExportOptions()
    @State private var isWorking = false
    @State private var progressText: String?
    @State private var saved = false
    @State private var errorText: String?
    @State private var shareURLs: [URL] = []
    @State private var job: Task<Void, Never>?
    @State private var run = ExportRun()
    @Environment(\.dismiss) private var dismiss

    private var isBatch: Bool { items.count > 1 }
    private var photoCount: Int { items.filter { !$0.isVideo }.count }
    private var videoCount: Int { items.filter(\.isVideo).count }
    private var sizes: [ExportSize] { ExportSize.choices(photos: photoCount > 0, videos: videoCount > 0) }

    private var baseSize: CGSize {
        guard let first = items.first else { return .zero }
        return engine.outputSize(of: engine.downscaled(first.source, maxSide: Exporter.maxSide), edit: first.edit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if photoCount > 0 {
                sectionTitle(videoCount > 0 ? "Photo format" : "Format")
                CapsuleSegments(items: ExportFormat.allCases.map { ($0, $0.rawValue) },
                                selection: $options.format,
                                background: Color(hex: 0x232327), selectedBackground: Color(hex: 0x4A4A52))
            }

            if photoCount > 0, options.format == .jpeg {
                HStack(spacing: 8) {
                    Text("Quality").font(Theme.font(15)).frame(width: 70, alignment: .leading)
                    Slider(value: $options.quality, in: 50...100, step: 1).tint(Theme.accent)
                    Text("\(Int(options.quality))%")
                        .font(Theme.font(15, .semibold)).monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                .padding(.top, 10)
            }

            if videoCount > 0 {
                sectionTitle(photoCount > 0 ? "Video codec" : "Codec")
                CapsuleSegments(items: VideoCodec.allCases.map { ($0, $0.rawValue) },
                                selection: $options.codec,
                                background: Color(hex: 0x232327), selectedBackground: Color(hex: 0x4A4A52))
                Text(options.codec == .hevc ? "Smaller files. Plays on Apple devices and most modern apps."
                                            : "Larger files. Plays everywhere.")
                    .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    .padding(.top, 6).padding(.leading, 4)
            }

            sectionTitle("Size")
            VStack(spacing: 0) {
                ForEach(sizes) { size in
                    Button { options.size = size } label: {
                        HStack(spacing: 10) {
                            Text(size.rawValue).font(Theme.font(15))
                            Spacer()
                            Text(dimensions(size)).font(Theme.font(13)).foregroundStyle(Theme.secondary).monospacedDigit()
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .bold))
                                .opacity(options.size == size ? 1 : 0)
                                .frame(width: 18)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if size != sizes.last {
                        Rectangle().fill(Theme.separator).frame(height: 1)
                    }
                }
            }
            .background(Theme.group, in: RoundedRectangle(cornerRadius: 22))

            VStack(spacing: 0) {
                Toggle("Keep date & camera info", isOn: $options.keepMetadata)
                    .padding(.horizontal, 14).frame(minHeight: 46)
                Rectangle().fill(Theme.separator).frame(height: 1)
                Toggle("Remove location", isOn: $options.removeLocation)
                    .padding(.horizontal, 14).frame(minHeight: 46)
                    .disabled(!options.keepMetadata)
            }
            .font(Theme.font(15))
            .tint(Color(hex: 0x34C759))
            .background(Theme.group, in: RoundedRectangle(cornerRadius: 22))
            .padding(.top, 14)

            Spacer(minLength: 12)

            if let errorText {
                Text(errorText).font(Theme.font(13)).foregroundStyle(.red).padding(.bottom, 8)
            }

            Button {
                start { await save() }
            } label: {
                HStack(spacing: 8) {
                    if isWorking { ProgressView().tint(Theme.onAccent) }
                    Text(saved ? "Saved to Gallery ✓" : (isWorking ? workingText : "Save to Gallery"))
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle())
            .disabled(isWorking)

            if isWorking {
                Button {
                    job?.cancel()
                } label: {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(height: 48, fontSize: 16, filled: false))
                .padding(.top, 8)
            } else {
                Button {
                    start { await share() }
                } label: {
                    Label("Share…", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(height: 48, fontSize: 16, filled: false))
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 12)
        .foregroundStyle(Theme.text)
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .onChange(of: optionsKey) { saved = false }
        .interactiveDismissDisabled(isWorking)
        .onDisappear { job?.cancel() }
        .sheet(isPresented: Binding(get: { !shareURLs.isEmpty }, set: { if !$0 { shareURLs = [] } })) {
            ShareSheet(items: shareURLs)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                if isBatch {
                    thumb(items[1].thumbnail).rotationEffect(.degrees(6)).offset(x: 4)
                }
                thumb(items.first?.thumbnail)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Export").font(Theme.font(28)).tracking(-0.5)
                Text(subtitle)
                    .font(Theme.font(13)).foregroundStyle(Theme.secondary).monospacedDigit()
            }
        }
    }

    private var subtitle: String {
        if isBatch { return itemsLabel(photos: photoCount, videos: videoCount) }
        let kind = videoCount > 0 ? options.codec.rawValue : options.format.rawValue
        return "\(kind) · \(dimensions(options.size))"
    }

    private var workingText: String {
        let percent = run.fraction.map { " \(Int(($0 * 100).rounded()))%" } ?? ""
        return (progressText ?? "Saving…") + percent
    }

    private func thumb(_ image: UIImage?) -> some View {
        Color(hex: 0x222222)
            .frame(width: 48, height: 60)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.sheet, lineWidth: 1.5))
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(Theme.font(13)).foregroundStyle(Theme.secondary)
            .padding(.top, 16).padding(.bottom, 6)
    }

    private func dimensions(_ size: ExportSize) -> String {
        if isBatch {
            switch size {
            case .original: return "Full size"
            case .large: return "2048 px"
            case .medium: return "1080 px"
            case .p1080: return "1080p"
            case .p720: return "720p"
            case .post, .story: break
            }
        }
        var pixels = size.pixels(for: baseSize)
        if videoCount > 0 {
            pixels = CGSize(width: pixels.width.evenFloor, height: pixels.height.evenFloor)
        }
        return "\(Int(pixels.width)) × \(Int(pixels.height))"
    }

    private var optionsKey: String {
        "\(options.format)\(options.quality)\(options.size)\(options.codec)\(options.keepMetadata)\(options.removeLocation)"
    }

    // MARK: - Actions

    private func start(_ action: @escaping () async -> Void) {
        guard job == nil else { return }
        job = Task {
            await action()
            job = nil
        }
    }

    private func render(_ item: ExportItem) async -> Data? {
        let source = item.source, edit = item.edit, options = options, engine = engine
        return await Task.detached(priority: .userInitiated) {
            Exporter.render(source: source, edit: edit, options: options, engine: engine)
        }.value
    }

    private func renderVideo(_ item: ExportItem) async throws -> URL {
        guard let assetID = item.videoAssetID else { throw ExportError.renderFailed }
        let run = run
        run.fraction = 0
        defer { run.fraction = nil }
        return try await VideoExporter.render(assetID: assetID, edit: item.edit, engine: engine,
                                              options: options) { fraction in
            Task { @MainActor in
                if run.fraction != nil { run.fraction = fraction }
            }
        }
    }

    private func save() async {
        isWorking = true
        errorText = nil
        defer {
            isWorking = false
            progressText = nil
        }
        for (i, item) in items.enumerated() {
            progressText = isBatch ? "Saving \(i + 1) of \(items.count)…" : "Saving…"
            do {
                try Task.checkCancellation()
                if item.isVideo {
                    let url = try await renderVideo(item)
                    try Task.checkCancellation()
                    try await VideoExporter.saveToPhotos(url)
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                } else {
                    guard let data = await render(item) else { throw ExportError.renderFailed }
                    try Task.checkCancellation()
                    try await Exporter.saveToPhotos(data)
                }
            } catch is CancellationError {
                errorText = i > 0 ? "Cancelled. \(i) of \(items.count) saved to Gallery." : nil
                return
            } catch {
                errorText = error.localizedDescription
                return
            }
        }
        saved = true
        onSaved()
        dismiss()
    }

    private func share() async {
        isWorking = true
        errorText = nil
        defer {
            isWorking = false
            progressText = nil
        }
        var urls: [URL] = []
        for (i, item) in items.enumerated() {
            progressText = isBatch ? "Preparing \(i + 1) of \(items.count)…" : "Preparing…"
            do {
                try Task.checkCancellation()
                if item.isVideo {
                    urls.append(try await renderVideo(item))
                } else {
                    guard let data = await render(item) else { throw ExportError.renderFailed }
                    let name = Exporter.fileName(for: item.edit) + (isBatch ? "_\(i + 1)" : "")
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent(name + "." + options.format.fileExtension)
                    try data.write(to: url, options: .atomic)
                    urls.append(url)
                }
            } catch is CancellationError {
                return
            } catch {
                errorText = error.localizedDescription
                return
            }
        }
        shareURLs = urls
    }
}

private extension CGSize {
    nonisolated func downscaled(by ratio: CGFloat) -> CGSize {
        guard ratio < 1 else { return self }
        return CGSize(width: (width * ratio).rounded(.down), height: (height * ratio).rounded(.down))
    }
}
