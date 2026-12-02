import SwiftUI
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Photos
import AVFoundation

@Observable
final class Project: Identifiable, Hashable {
    let id: UUID
    let created: Date
    let originalFile: String
    let source: CIImage
    let preview: CIImage
    let isTestGrid: Bool
    let videoAssetID: String?
    let duration: Double
    var edit: EditSettings
    var thumbnail: UIImage?

    var isVideo: Bool { videoAssetID != nil }

    init(id: UUID = UUID(), created: Date = .now, originalFile: String,
         source: CIImage, preview: CIImage, isTestGrid: Bool,
         videoAssetID: String? = nil, duration: Double = 0, edit: EditSettings = EditSettings()) {
        self.id = id
        self.created = created
        self.originalFile = originalFile
        self.source = source
        self.preview = preview
        self.isTestGrid = isTestGrid
        self.videoAssetID = videoAssetID
        self.duration = duration
        self.edit = edit
    }

    var isEdited: Bool { edit != EditSettings() }

    static func == (lhs: Project, rhs: Project) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

nonisolated struct UserPreset: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    let created: Date
    let look: EditSettings
}

struct CopiedEdits {
    let edit: EditSettings
    let thumbnail: UIImage?
}

nonisolated private struct StoredProject: Codable {
    var version = 1
    let id: UUID
    let created: Date
    let originalFile: String
    let isTestGrid: Bool
    var videoAssetID: String?
    var duration: Double?
    let edit: EditSettings
}

@Observable
final class Library {
    let engine = PresetEngine()
    private(set) var projects: [Project] = []
    private(set) var userPresets: [UserPreset] = []
    var clipboard: CopiedEdits?
    var errorText: String? = Kernels.loadError

    private static let previewMaxSide: CGFloat = 1600

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private let fileManager = FileManager.default
    private let root: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Projects", isDirectory: true)

    private var presetsFile: URL {
        root.deletingLastPathComponent().appendingPathComponent("UserPresets.json")
    }

    init() {
        load()
        loadUserPresets()
    }

    // MARK: - Import

    func importPhoto(data: Data) -> Project? {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            errorText = "Could not read this image."
            return nil
        }
        return add(image, data: data, fileExtension: Self.fileExtension(of: data), isTestGrid: false)
    }

    func importTestGrid() -> Project? {
        guard let url = Bundle.main.url(forResource: "color_grid_33", withExtension: "png"),
              let data = try? Data(contentsOf: url),
              let image = CIImage(data: data) else {
            errorText = "color_grid_33.png is missing from the app."
            return nil
        }
        return add(image, data: data, fileExtension: "png", isTestGrid: true)
    }

    // MARK: - Video

    static let maxVideoSeconds: Double = 4 * 60

    nonisolated enum VideoImportError: LocalizedError {
        case noAccess, notFound, tooLong, unreadable
        var errorDescription: String? {
            switch self {
            case .noAccess: "Allow access to Photos to edit videos (Settings → cLUT → Photos)."
            case .notFound: "This video isn't available. If you gave access to selected items only, add this video in Settings → cLUT → Photos."
            case .tooLong: "Videos up to 4 minutes can be edited."
            case .unreadable: "Could not read this video."
            }
        }
    }

    func importVideo(assetID: String) async -> Project? {
        errorText = nil
        do {
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard status == .authorized || status == .limited else { throw VideoImportError.noAccess }
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject
            else { throw VideoImportError.notFound }
            guard asset.duration <= Self.maxVideoSeconds + 0.5 else { throw VideoImportError.tooLong }
            let video = try await Self.avAsset(for: asset)
            let poster = try await Self.posterFrame(video)

            let id = UUID()
            let fileName = "original.jpg"
            try fileManager.createDirectory(at: folder(id), withIntermediateDirectories: true)
            let jpeg = engine.jpegData(poster, quality: 0.95) ?? Data()
            try jpeg.write(to: folder(id).appendingPathComponent(fileName), options: .atomic)

            let project = Project(id: id, originalFile: fileName, source: poster,
                                  preview: engine.downscaled(poster, maxSide: Self.previewMaxSide), isTestGrid: false,
                                  videoAssetID: assetID, duration: asset.duration)
            projects.insert(project, at: 0)
            save(project)
            refreshThumbnail(project)
            return project
        } catch {
            errorText = error.localizedDescription
            return nil
        }
    }

    nonisolated static func avAsset(for asset: PHAsset) async throws -> AVAsset {
        try await withCheckedThrowingContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            options.deliveryMode = .highQualityFormat
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, _ in
                if let video {
                    continuation.resume(returning: video)
                } else {
                    continuation.resume(throwing: VideoImportError.unreadable)
                }
            }
        }
    }

    nonisolated static func avAsset(localIdentifier: String) async throws -> AVAsset {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject
        else { throw VideoImportError.notFound }
        return try await avAsset(for: asset)
    }

    nonisolated static func posterFrame(_ video: AVAsset) async throws -> CIImage {
        let generator = AVAssetImageGenerator(asset: video)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let (frame, _) = try await generator.image(at: .zero)
        return CIImage(cgImage: frame)
    }

    private func add(_ image: CIImage, data: Data, fileExtension: String, isTestGrid: Bool) -> Project {
        errorText = nil
        let id = UUID()
        let fileName = "original." + fileExtension
        do {
            try fileManager.createDirectory(at: folder(id), withIntermediateDirectories: true)
            try data.write(to: folder(id).appendingPathComponent(fileName), options: .atomic)
        } catch {
            errorText = "Could not save the photo in the app: \(error.localizedDescription)"
        }
        let project = Project(id: id, originalFile: fileName, source: image,
                              preview: engine.downscaled(image, maxSide: Self.previewMaxSide),
                              isTestGrid: isTestGrid)
        projects.insert(project, at: 0)
        save(project)
        refreshThumbnail(project)
        return project
    }

    // MARK: - Saving

    func save(_ project: Project) {
        let stored = StoredProject(id: project.id, created: project.created,
                                   originalFile: project.originalFile,
                                   isTestGrid: project.isTestGrid,
                                   videoAssetID: project.videoAssetID,
                                   duration: project.isVideo ? project.duration : nil,
                                   edit: project.edit)
        do {
            try Self.encoder.encode(stored).write(to: folder(project.id).appendingPathComponent("project.json"),
                                                  options: .atomic)
        } catch {
            errorText = "Could not save changes: \(error.localizedDescription)"
        }
    }

    func remove(_ ids: Set<UUID>) {
        projects.removeAll { ids.contains($0.id) }
        for id in ids { try? fileManager.removeItem(at: folder(id)) }
    }

    func exportItem(for project: Project) -> ExportItem {
        ExportItem(source: project.source, edit: project.edit, thumbnail: project.thumbnail,
                   videoAssetID: project.videoAssetID)
    }

    func refreshThumbnail(_ project: Project) {
        let small = engine.downscaled(project.preview, maxSide: 400)
        let output = engine.apply(small, edit: project.edit)
        guard let rendered = engine.cgImage(output) else { return }
        let image = UIImage(cgImage: rendered)
        project.thumbnail = image
        try? image.jpegData(compressionQuality: 0.85)?
            .write(to: folder(project.id).appendingPathComponent("thumb.jpg"), options: .atomic)
    }

    // MARK: - Copy and paste

    func copyEdits(from project: Project) {
        clipboard = CopiedEdits(edit: project.edit.look, thumbnail: project.thumbnail)
    }

    func paste(_ groups: Set<EditGroup>, to ids: Set<UUID>) {
        guard let source = clipboard?.edit else { return }
        for project in projects where ids.contains(project.id) {
            project.edit = project.edit.pasting(groups, from: source)
            save(project)
            refreshThumbnail(project)
        }
    }

    // MARK: - My presets

    @discardableResult
    func addUserPreset(name: String, look: EditSettings) -> UserPreset {
        let preset = UserPreset(id: UUID(), name: name, created: .now, look: look.look)
        userPresets.insert(preset, at: 0)
        saveUserPresets()
        return preset
    }

    func renameUserPreset(_ id: UUID, to name: String) {
        guard let index = userPresets.firstIndex(where: { $0.id == id }) else { return }
        userPresets[index].name = name
        saveUserPresets()
    }

    func deleteUserPreset(_ id: UUID) {
        userPresets.removeAll { $0.id == id }
        saveUserPresets()
    }

    private func saveUserPresets() {
        do {
            try Self.encoder.encode(userPresets).write(to: presetsFile, options: .atomic)
        } catch {
            errorText = "Could not save presets: \(error.localizedDescription)"
        }
    }

    private func loadUserPresets() {
        guard let data = try? Data(contentsOf: presetsFile),
              let list = try? Self.decoder.decode([UserPreset].self, from: data) else { return }
        userPresets = list
    }

    // MARK: - Loading

    private func load() {
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let folders = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []

        var loaded: [Project] = []
        for directory in folders {
            guard let json = try? Data(contentsOf: directory.appendingPathComponent("project.json")),
                  let stored = try? Self.decoder.decode(StoredProject.self, from: json),
                  let image = CIImage(contentsOf: directory.appendingPathComponent(stored.originalFile),
                                      options: [.applyOrientationProperty: true])
            else { continue }
            let project = Project(id: stored.id, created: stored.created, originalFile: stored.originalFile,
                                  source: image, preview: engine.downscaled(image, maxSide: Self.previewMaxSide),
                                  isTestGrid: stored.isTestGrid,
                                  videoAssetID: stored.videoAssetID, duration: stored.duration ?? 0,
                                  edit: stored.edit)
            project.thumbnail = UIImage(contentsOfFile: directory.appendingPathComponent("thumb.jpg").path)
            loaded.append(project)
        }
        projects = loaded.sorted { $0.created > $1.created }
        for project in projects where project.thumbnail == nil { refreshThumbnail(project) }
    }

    private func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func fileExtension(of data: Data) -> String {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(imageSource) as String?,
              let fileExtension = UTType(type)?.preferredFilenameExtension else { return "jpg" }
        return fileExtension
    }
}
