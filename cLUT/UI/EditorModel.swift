import SwiftUI
import CoreImage

enum AdjustTool: Hashable, Identifiable {
    case measured(Adjustment)
    case highlights, blacks, fade, dehaze, glow, vignette, grain, blur, sharpness

    var id: String { short }

    var title: String {
        switch self {
        case .measured(let adjustment): adjustment.title
        case .highlights: "Highlights"
        case .blacks: "Blacks"
        case .fade: "Fade"
        case .dehaze: "Dehaze"
        case .glow: "Glow"
        case .vignette: "Vignette"
        case .grain: "Grain"
        case .blur: "Blur"
        case .sharpness: "Sharpness"
        }
    }

    var short: String {
        switch self {
        case .measured(.brightness): "Br"
        case .measured(.contrast): "Co"
        case .measured(.shadows): "Sh"
        case .measured(.whites): "Wh"
        case .measured(.saturation): "Sa"
        case .measured(.temperature): "Te"
        case .measured(.tint): "Ti"
        case .highlights: "Hi"
        case .blacks: "Bk"
        case .fade: "Fa"
        case .dehaze: "Dh"
        case .glow: "Gl"
        case .vignette: "Vi"
        case .grain: "Gr"
        case .blur: "Bl"
        case .sharpness: "Sp"
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .measured, .highlights, .blacks, .dehaze, .vignette: -100...100
        case .fade, .glow, .grain, .blur, .sharpness: 0...100
        }
    }

    private var keyPath: WritableKeyPath<EditSettings, Double>? {
        switch self {
        case .measured: nil
        case .highlights: \.highlights
        case .blacks: \.blacks
        case .fade: \.fade
        case .dehaze: \.dehaze
        case .glow: \.glow
        case .vignette: \.vignette
        case .grain: \.grain
        case .blur: \.blur
        case .sharpness: \.sharpness
        }
    }

    func value(in edit: EditSettings) -> Double {
        if case .measured(let adjustment) = self { return edit.adjustment(adjustment) }
        return keyPath.map { edit[keyPath: $0] } ?? 0
    }

    func set(_ value: Double, in edit: inout EditSettings) {
        if case .measured(let adjustment) = self {
            edit.adjustments[adjustment] = value
        } else if let keyPath {
            edit[keyPath: keyPath] = value
        }
    }
}

enum AdjustGroup: String, CaseIterable, Identifiable {
    case light = "Light", color = "Color", effects = "Effects"
    var id: String { rawValue }

    var tools: [AdjustTool] {
        switch self {
        case .light: [.measured(.brightness), .measured(.contrast), .highlights,
                      .measured(.shadows), .measured(.whites), .blacks]
        case .color: [.measured(.saturation), .measured(.temperature), .measured(.tint)]
        case .effects: [.fade, .vignette, .grain, .blur, .glow, .sharpness, .dehaze]
        }
    }
}

enum EditorTab: String, CaseIterable {
    case presets = "Presets", adjust = "Adjust", color = "Color", curves = "Curves", crop = "Crop", trim = "Trim"

    var icon: String {
        switch self {
        case .presets: "camera.filters"
        case .adjust: "slider.horizontal.3"
        case .color: "paintpalette"
        case .curves: "point.topleft.down.to.point.bottomright.curvepath"
        case .crop: "crop"
        case .trim: "timeline.selection"
        }
    }
}

@Observable
final class EditorModel: Identifiable, Hashable {
    static func == (lhs: EditorModel, rhs: EditorModel) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    let project: Project
    let engine: PresetEngine

    var edit: EditSettings {
        didSet {
            if isCropping && edit.ignoringCrop == oldValue.ignoringCrop { return }
            render()
        }
    }

    var tab = EditorTab.presets {
        didSet {
            guard (tab == .crop) != (oldValue == .crop) else { return }
            if tab == .crop {
                tabBeforeCrop = oldValue
                cropBackup = (edit.rotation, edit.crop, aspect)
            } else {
                cropBackup = nil
                commit()
            }
            render()
        }
    }
    private var tabBeforeCrop = EditorTab.presets
    private var cropBackup: (rotation: Int, crop: CGRect, aspect: CropAspect)?
    var isCropping: Bool { tab == .crop }

    var group = AdjustGroup.light
    var tool = AdjustTool.measured(.brightness)
    var aspect = CropAspect.free

    private(set) var preview: UIImage?
    private(set) var originalPreview: UIImage?
    var showingOriginal = false {
        didSet {
            if showingOriginal { renderOriginal() }
            video?.update(edit: edit, showOriginal: showingOriginal)
        }
    }

    private(set) var video: VideoController?
    private(set) var presetThumbnails: [String: UIImage] = [:]

    struct DetailTile {
        let image: UIImage
        let region: CGRect
        let edit: EditSettings
        let original: Bool
    }
    private(set) var detail: DetailTile?
    private var detailTask: Task<Void, Never>?
    private let gestureSettleDelay = 120
    private let detailMaxSide: CGFloat = 2400

    private var history: [EditSettings] = []
    private var historyIndex = 0

    private(set) var savedEdit: EditSettings
    var hasUnsavedChanges: Bool { edit != savedEdit }
    private(set) var isSaving = false
    var toast: String?

    private(set) var hasSaved = false
    var isSaved: Bool { hasSaved && !hasUnsavedChanges }

    let library: Library

    init(project: Project, library: Library) {
        self.project = project
        self.library = library
        self.engine = library.engine
        self.edit = project.edit
        self.savedEdit = project.edit
        history = [project.edit]
        render()
        makePresetThumbnails()
        if let assetID = project.videoAssetID {
            let controller = VideoController(engine: library.engine)
            video = controller
            let initialEdit = project.edit
            Task { await controller.load(assetID: assetID, edit: initialEdit) }
        }
    }

    // MARK: - Rendering

    private var isRendering = false
    private var needsRender = false

    private func render() {
        if !isCropping { video?.update(edit: edit, showOriginal: showingOriginal) }
        needsRender = true
        if !isRendering { startRender() }
    }

    private func startRender() {
        needsRender = false
        isRendering = true
        let source = project.preview, current = edit, applyCrop = !isCropping, engine = engine
        Task {
            let image = await Task.detached(priority: .userInitiated) {
                engine.cgImage(engine.apply(source, edit: current, applyCrop: applyCrop))
            }.value
            if let image { preview = UIImage(cgImage: image) }
            isRendering = false
            if needsRender { startRender() }
        }
    }

    private func renderOriginal() {
        let plain = edit.framingOnly
        let source = project.preview, applyCrop = !isCropping, engine = engine
        Task {
            let image = await Task.detached(priority: .userInitiated) {
                engine.cgImage(engine.apply(source, edit: plain, applyCrop: applyCrop))
            }.value
            originalPreview = image.map { UIImage(cgImage: $0) }
        }
    }

    private func persist(_ edit: EditSettings) {
        project.edit = edit
        library.save(project)
    }

    private func makePresetThumbnails() {
        makeUserPresetThumbnails()
        let source = project.preview, engine = engine
        Task {
            let result = await Task.detached(priority: .utility) { () -> [String: CGImage] in
                let small = engine.downscaled(source, maxSide: 200)
                var thumbnails: [String: CGImage] = [:]
                thumbnails["original"] = engine.cgImage(engine.apply(small, edit: EditSettings()))
                for preset in Preset.all {
                    var edit = EditSettings()
                    edit.preset = preset
                    thumbnails[preset.id] = engine.cgImage(engine.apply(small, edit: edit))
                }
                return thumbnails
            }.value
            presetThumbnails = result.mapValues { UIImage(cgImage: $0) }
        }
    }

    func requestDetail(region: CGRect, original: Bool) {
        detailTask?.cancel()
        let current = edit
        let target = original ? current.framingOnly : current
        let source = project.source, engine = engine, maxSide = detailMaxSide
        detailTask = Task {
            try? await Task.sleep(for: .milliseconds(gestureSettleDelay))
            if Task.isCancelled { return }
            let result = await Task.detached(priority: .userInitiated) {
                engine.renderRegion(of: source, edit: target, normalizedTopLeftRegion: region, maxSide: maxSide)
            }.value
            guard !Task.isCancelled, let result, current == edit else { return }
            detail = DetailTile(image: UIImage(cgImage: result.image), region: result.region,
                                edit: current, original: original)
        }
    }

    func clearDetail() {
        detailTask?.cancel()
        detail = nil
    }

    // MARK: - History

    var canUndo: Bool { historyIndex > 0 }
    var canRedo: Bool { historyIndex < history.count - 1 }

    func commit() {
        guard history[historyIndex] != edit else { return }
        history.removeSubrange((historyIndex + 1)...)
        history.append(edit)
        historyIndex += 1
        persist(edit)
    }

    func undo() {
        guard canUndo else { return }
        historyIndex -= 1
        edit = history[historyIndex]
        persist(edit)
    }

    func redo() {
        guard canRedo else { return }
        historyIndex += 1
        edit = history[historyIndex]
        persist(edit)
    }

    // MARK: - Saving

    func markSaved() {
        savedEdit = edit
        hasSaved = true
    }

    func discardChanges() {
        edit = savedEdit
        persist(edit)
    }

    private(set) var saveProgress: Double?
    private var saveTask: Task<Void, Never>?

    func startSave() {
        guard !isSaving else { return }
        saveTask = Task { await saveToPhotos() }
    }

    func cancelSave() {
        saveTask?.cancel()
    }

    func saveToPhotos() async {
        if project.isVideo { return await saveVideo() }
        isSaving = true
        defer { isSaving = false }
        let source = project.source, current = edit, engine = engine
        let data = await Task.detached(priority: .userInitiated) {
            Exporter.render(source: source, edit: current, options: ExportOptions(), engine: engine)
        }.value
        guard let data else {
            toast = ExportError.renderFailed.localizedDescription
            return
        }
        do {
            try await Exporter.saveToPhotos(data)
            savedEdit = current
            hasSaved = true
        } catch {
            toast = error.localizedDescription
        }
    }

    private func saveVideo() async {
        guard let assetID = project.videoAssetID else { return }
        isSaving = true
        saveProgress = 0
        video?.pause()
        defer {
            isSaving = false
            saveProgress = nil
        }
        let current = edit, engine = engine
        do {
            let url = try await VideoExporter.render(assetID: assetID, edit: current, engine: engine) { fraction in
                Task { @MainActor in self.saveProgress = fraction }
            }
            try Task.checkCancellation()
            try await VideoExporter.saveToPhotos(url)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            savedEdit = current
            hasSaved = true
            toast = "Video saved to Gallery"
        } catch is CancellationError {
            toast = "Saving cancelled"
        } catch {
            toast = error.localizedDescription
        }
    }

    func close(library: Library) {
        video?.stop()
        project.edit = edit
        library.save(project)
        library.refreshThumbnail(project)
    }

    // MARK: - My presets

    private(set) var userPresetThumbnails: [UUID: UIImage] = [:]
    private(set) var userPresets: [UserPreset] = []

    func renamePreset(_ id: UUID, to name: String) {
        library.renameUserPreset(id, to: name)
        userPresets = library.userPresets
    }

    func deletePreset(_ id: UUID) {
        library.deleteUserPreset(id)
        userPresets = library.userPresets
        userPresetThumbnails[id] = nil
    }

    func makeUserPresetThumbnails() {
        userPresets = library.userPresets
        let source = project.preview, engine = engine
        let looks = library.userPresets.map { ($0.id, $0.look) }
        Task {
            let result = await Task.detached(priority: .utility) { () -> [UUID: CGImage] in
                let small = engine.downscaled(source, maxSide: 200)
                var thumbnails: [UUID: CGImage] = [:]
                for (id, look) in looks { thumbnails[id] = engine.cgImage(engine.apply(small, edit: look)) }
                return thumbnails
            }.value
            userPresetThumbnails = result.mapValues { UIImage(cgImage: $0) }
        }
    }

    var matchingUserPreset: UUID? {
        let look = edit.look
        return userPresets.first { $0.look == look }?.id
    }

    func apply(_ preset: UserPreset) {
        edit = edit.pasting(Set(EditGroup.allCases), from: preset.look)
        commit()
    }

    func saveAsPreset(name: String) {
        library.addUserPreset(name: name, look: edit)
        makeUserPresetThumbnails()
        toast = "Preset saved"
    }

    // MARK: - Copy and paste

    func copyEdits() {
        library.clipboard = CopiedEdits(edit: edit.look, thumbnail: preview)
        toast = "Edits copied"
    }

    func paste(_ groups: Set<EditGroup>) {
        guard let source = library.clipboard?.edit else { return }
        edit = edit.pasting(groups, from: source)
        commit()
        toast = "Edits pasted"
    }

    // MARK: - Presets

    func pick(_ preset: Preset?) {
        if matchingUserPreset != nil {
            var framing = edit.framingOnly
            framing.preset = preset
            edit = framing
            commit()
            return
        }
        guard edit.preset != preset else { return }
        update {
            $0.preset = preset
            $0.intensity = 100
        }
        commit()
    }

    // MARK: - Adjust

    func value(of tool: AdjustTool) -> Double { tool.value(in: edit) }

    func setValue(_ value: Double, for tool: AdjustTool) {
        update { tool.set(value, in: &$0) }
    }

    func pickGroup(_ newGroup: AdjustGroup) {
        group = newGroup
        if let first = newGroup.tools.first { tool = first }
    }

    // MARK: - Crop

    var frameAspect: CGFloat {
        let extent = project.preview.extent
        guard extent.height > 0 else { return 1 }
        return edit.rotation % 2 == 0 ? extent.width / extent.height : extent.height / extent.width
    }

    var aspectRatio: CGFloat? { aspect.ratio(frameAspect: frameAspect) }

    func setAspect(_ newAspect: CropAspect) {
        aspect = newAspect
        fitAspect()
        commit()
    }

    private func fitAspect() {
        guard let ratio = aspectRatio else { return }
        var width: CGFloat = 1
        var height = frameAspect / ratio
        if height > 1 {
            height = 1
            width = ratio / frameAspect
        }
        edit.crop = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
    }

    func rotate() {
        update {
            $0.rotation = ($0.rotation + 1) % 4
            $0.crop = EditSettings.fullFrame
        }
        fitAspect()
        commit()
    }

    func applyCrop() {
        tab = tabBeforeCrop
    }

    func cancelCrop() {
        if let backup = cropBackup {
            aspect = backup.aspect
            update {
                $0.rotation = backup.rotation
                $0.crop = backup.crop
            }
        }
        tab = tabBeforeCrop
    }

    func resetCrop() {
        aspect = .free
        update {
            $0.rotation = 0
            $0.flipH = false
            $0.flipV = false
            $0.straighten = 0
            $0.crop = EditSettings.fullFrame
        }
        commit()
    }

    func flip(horizontal: Bool) {
        update {
            if horizontal {
                $0.flipH.toggle()
                $0.crop.origin.x = 1 - $0.crop.maxX
            } else {
                $0.flipV.toggle()
                $0.crop.origin.y = 1 - $0.crop.maxY
            }
        }
        commit()
    }

    // MARK: - Color

    enum ColorMode: String, CaseIterable { case hsl = "HSL", split = "Split toning" }
    var colorMode = ColorMode.hsl
    var band = ColorBand.orange

    func hslValue(_ keyPath: WritableKeyPath<HSLAdjust, Double>) -> Double {
        edit.hsl[band.rawValue][keyPath: keyPath]
    }

    func setHSL(_ keyPath: WritableKeyPath<HSLAdjust, Double>, _ value: Double) {
        let index = band.rawValue
        update { $0.hsl[index][keyPath: keyPath] = value }
    }

    func setSplit(_ keyPath: WritableKeyPath<SplitToning, Double>, _ value: Double) {
        update { $0.split[keyPath: keyPath] = value }
    }

    func resetColor() {
        let mode = colorMode
        update {
            switch mode {
            case .hsl: $0.hsl = EditSettings().hsl
            case .split: $0.split = SplitToning()
            }
        }
        commit()
    }

    // MARK: - Curves

    var channel = CurveChannel.rgb

    func setCurve(_ points: [CGPoint]) {
        let channel = channel
        update { $0.curves[channel] = points }
    }

    func resetCurve() {
        let channel = channel
        update { $0.curves[channel] = Curves.identity }
        commit()
    }

    // MARK: - Video

    var tabs: [EditorTab] {
        project.isVideo ? EditorTab.allCases : EditorTab.allCases.filter { $0 != .trim }
    }

    func toggleMute() {
        update { $0.muted.toggle() }
        commit()
    }

    func resetTrim() {
        update {
            $0.trimStart = 0
            $0.trimEnd = nil
        }
        commit()
    }

    private func update(_ change: (inout EditSettings) -> Void) {
        var copy = edit
        change(&copy)
        edit = copy
    }
}
