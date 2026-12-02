import SwiftUI

struct EditorView: View {
    @Bindable var model: EditorModel
    let library: Library
    @State private var showExport = false
    @State private var confirmLeave = false
    @State private var confirmRemove = false
    @State private var showSavePreset = false
    @State private var showPaste = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            topBar
            photoArea
            bottomPanel
        }
        .background(Theme.bg.ignoresSafeArea())
        .foregroundStyle(Theme.text)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .onDisappear { model.close(library: library) }
        .sheet(isPresented: $showSavePreset) {
            SavePresetSheet(edit: model.edit, thumbnail: model.preview) { name in
                model.saveAsPreset(name: name)
            }
        }
        .sheet(isPresented: $showPaste) {
            if let source = library.clipboard?.edit {
                PasteSheet(source: source, targetLabel: "to this photo") { groups in
                    model.paste(groups)
                }
            }
        }
        .sheet(isPresented: $showExport) {
            ExportSheet(items: [ExportItem(source: model.project.source, edit: model.edit,
                                           thumbnail: model.preview, videoAssetID: model.project.videoAssetID)],
                        engine: model.engine, onSaved: {
                            model.markSaved()
                            model.toast = model.project.isVideo ? "Video saved to Gallery" : "Saved to Photos"
                        })
        }
        .confirmationDialog("Remove this photo from the gallery?",
                            isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                library.remove([model.project.id])
                dismiss()
            }
        } message: {
            Text("The original stays in Photos.")
        }
        .alert("Leave without saving?", isPresented: $confirmLeave) {
            Button("Save & Leave") {
                Task {
                    await model.saveToPhotos()
                    if !model.hasUnsavedChanges { dismiss() }
                }
            }
            Button("Discard Changes", role: .destructive) {
                model.discardChanges()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your edits haven't been saved to Photos.")
        }
        .overlay {
            if let toast = model.toast {
                Text(toast)
                    .font(Theme.font(14, .medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.control, in: Capsule())
                    .overlay(Capsule().stroke(Theme.outline, lineWidth: 1))
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.toast)
        .task(id: model.toast) {
            guard model.toast != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            model.toast = nil
        }
    }

    // MARK: - Top bar

    @ViewBuilder
    private var topBar: some View {
        if model.isCropping { cropTopBar } else { mainTopBar }
    }

    private var cropTopBar: some View {
        ZStack {
            Text("Crop").font(Theme.font(17, .semibold))
            HStack {
                Button("Cancel") { model.cancelCrop() }
                    .font(Theme.font(16, .medium))
                    .foregroundStyle(Theme.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.leading, 12)
                Spacer()
                Button("Done") { model.applyCrop() }
                    .buttonStyle(PillButtonStyle(height: 40, fontSize: 15))
                    .padding(.trailing, 8)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
    }

    private var mainTopBar: some View {
        HStack(spacing: 4) {
            iconButton("chevron.left", label: "Back") {
                if model.hasUnsavedChanges { confirmLeave = true } else { dismiss() }
            }
            iconButton("arrow.uturn.backward", label: "Undo", enabled: model.canUndo) { model.undo() }
            iconButton("arrow.uturn.forward", label: "Redo", enabled: model.canRedo) { model.redo() }
            Spacer()
            Menu {
                Button {
                    model.copyEdits()
                } label: {
                    Label("Copy Edits", systemImage: "doc.on.doc")
                }
                Button {
                    showPaste = true
                } label: {
                    Label("Paste Edits…", systemImage: "doc.on.clipboard")
                }
                .disabled(library.clipboard == nil)
                Button {
                    showSavePreset = true
                } label: {
                    Label("Save as Preset…", systemImage: "plus.square.on.square")
                }
                Divider()
                Button {
                    model.video?.pause()
                    showExport = true
                } label: {
                    Label("Export…", systemImage: "square.and.arrow.up")
                }
                Divider()
                Button(role: .destructive) {
                    confirmRemove = true
                } label: {
                    Label("Remove from Gallery", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(Theme.text)
            }
            .accessibilityLabel("More")
            if model.saveProgress != nil {
                Button { model.cancelSave() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(Theme.control, in: Circle())
                        .foregroundStyle(Theme.text)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel saving")
                .transition(.scale.combined(with: .opacity))
            }
            Button {
                model.startSave()
            } label: {
                ZStack {
                    if model.isSaved {
                        Label("Saved", systemImage: "checkmark")
                    } else {
                        Text("Save").opacity(model.isSaving ? 0 : 1)
                        if let progress = model.saveProgress {
                            Text("\(Int(progress * 100))%").monospacedDigit()
                        } else if model.isSaving {
                            ProgressView().tint(Theme.onAccent)
                        }
                    }
                }
            }
            .buttonStyle(PillButtonStyle(height: 40, fontSize: 15, filled: !model.isSaved))
            .disabled(model.isSaving || model.isSaved)
            .animation(.easeOut(duration: 0.2), value: model.isSaved)
            .padding(.trailing, 8)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
    }

    private func iconButton(_ symbol: String, label: String, enabled: Bool = true,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .foregroundStyle(enabled ? Theme.text : Theme.disabled)
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    // MARK: - Photo

    private var photoArea: some View {
        Group {
            if model.isCropping {
                if let image = model.preview {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .overlay {
                            CropOverlay(crop: $model.edit.crop,
                                        ratio: model.aspectRatio,
                                        frameAspect: model.frameAspect,
                                        onEnd: { model.commit() })
                        }
                        .padding(16)
                }
            } else if let video = model.video {
                VideoArea(model: model, video: video)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            } else {
                ZoomablePhoto(model: model)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if model.showingOriginal {
                Text("Original")
                    .font(Theme.font(13, .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.65), in: Capsule())
                    .padding(.top, 16)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Bottom panel

    private var bottomPanel: some View {
        VStack(spacing: 0) {
            Group {
                switch model.tab {
                case .presets: PresetsPanel(model: model)
                case .adjust: AdjustPanel(model: model)
                case .color: ColorPanel(model: model)
                case .curves: CurvesPanel(model: model)
                case .crop: CropPanel(model: model)
                case .trim:
                    if let video = model.video { TrimPanel(model: model, video: video) }
                }
            }
            .frame(minHeight: 150, alignment: .top)

            Rectangle().fill(Theme.border).frame(height: 1)

            HStack(spacing: 0) {
                ForEach(model.tabs, id: \.self) { tab in
                    Button {
                        model.tab = tab
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tab.icon).font(.system(size: 20))
                            Text(tab.rawValue).font(Theme.font(11, .medium))
                        }
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(model.tab == tab ? Theme.accent : Theme.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

// MARK: - Presets

struct PresetsPanel: View {
    let model: EditorModel
    @State private var renaming: UserPreset?
    @State private var newName = ""

    var body: some View {
        let userMatch = model.matchingUserPreset

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(model.edit.preset.map { "\($0.name) · \($0.code)" } ?? "Original")
                    .font(Theme.font(14))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .frame(width: 110, alignment: .leading)
                Slider(value: Binding(get: { model.edit.intensity },
                                      set: { model.edit.intensity = $0 }),
                       in: 0...100, step: 1, onEditingChanged: { editing in
                    if !editing { model.commit() }
                })
                .tint(Theme.accent)
                Text("\(Int(model.edit.intensity))")
                    .font(Theme.font(14, .semibold))
                    .monospacedDigit()
                    .frame(width: 36, alignment: .trailing)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .opacity(model.edit.preset == nil ? 0 : 1)
            .disabled(model.edit.preset == nil)
            .accessibilityHidden(model.edit.preset == nil)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    thumb(name: "Original", image: model.presetThumbnails["original"], code: nil,
                          selected: userMatch == nil && model.edit.preset == nil) {
                        model.pick(nil)
                    }

                    if !model.userPresets.isEmpty {
                        ForEach(model.userPresets) { up in
                            thumb(name: up.name, image: model.userPresetThumbnails[up.id], code: nil,
                                  selected: userMatch == up.id) {
                                model.apply(up)
                            }
                            .contextMenu {
                                Button {
                                    newName = up.name
                                    renaming = up
                                } label: { Label("Rename…", systemImage: "pencil") }
                                Button(role: .destructive) {
                                    withAnimation(.easeOut(duration: 0.2)) { model.deletePreset(up.id) }
                                } label: { Label("Delete", systemImage: "trash") }
                            }
                        }
                        Rectangle().fill(Theme.outline).frame(width: 1, height: 70)
                    }

                    ForEach(Preset.all) { preset in
                        thumb(name: preset.name, image: model.presetThumbnails[preset.id], code: preset.code,
                              selected: userMatch == nil && model.edit.preset == preset) {
                            model.pick(preset)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .alert("Rename preset", isPresented: Binding(get: { renaming != nil },
                                                    set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = String(newName.trimmingCharacters(in: .whitespaces).prefix(30))
                if let up = renaming, !name.isEmpty { model.renamePreset(up.id, to: name) }
            }
        }
    }

    private func thumb(name: String, image: UIImage?, code: String?, selected: Bool,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Color(hex: 0x222222)
                    .frame(width: 64, height: 84)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let code {
                            Text(code)
                                .font(Theme.font(10, .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.55), in: Capsule())
                                .padding(4)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .padding(4)
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 11).stroke(Theme.accent, lineWidth: 2)
                        }
                    }
                Text(name)
                    .font(Theme.font(11, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.accent : Theme.soft)
                    .lineLimit(1)
                    .frame(maxWidth: 72)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(code.map { "\(name), \($0)" } ?? name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Adjust

struct AdjustPanel: View {
    let model: EditorModel

    var body: some View {
        let tool = model.tool
        let value = model.value(of: tool)

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(AdjustGroup.allCases) { group in
                    Button { model.pickGroup(group) } label: {
                        ChipView(title: group.rawValue, selected: model.group == group, height: 32)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 12)

            VStack(spacing: 0) {
                HStack {
                    Text(tool.title).font(Theme.font(15, .semibold))
                    Spacer()
                    Text(label(value, signed: tool.range.lowerBound < 0))
                        .font(Theme.font(15, .semibold))
                        .monospacedDigit()
                }
                Slider(value: Binding(get: { model.value(of: tool) },
                                      set: { model.setValue($0, for: tool) }),
                       in: tool.range, step: 1, onEditingChanged: { editing in
                    if !editing { model.commit() }
                })
                .tint(Theme.accent)
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    model.setValue(0, for: tool)
                    model.commit()
                })
                HStack {
                    Text(tool.range.lowerBound < 0 ? "−100" : "0")
                    Spacer()
                    if tool.range.lowerBound < 0 {
                        Text("0")
                        Spacer()
                    }
                    Text("+100")
                }
                .font(Theme.font(11))
                .foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.group.tools) { toolButton($0) }
                }
                .padding(.horizontal, 12)
                .frame(minWidth: UIScreen.main.bounds.width)
            }
            .padding(.vertical, 12)
        }
    }

    private func label(_ value: Double, signed: Bool) -> String {
        let whole = Int(value)
        return signed && whole > 0 ? "+\(whole)" : "\(whole)"
    }

    private func toolButton(_ tool: AdjustTool) -> some View {
        let isSelected = tool == model.tool
        let isChanged = model.value(of: tool) != 0
        return Button { model.tool = tool } label: {
            VStack(spacing: 5) {
                Text(tool.short)
                    .font(Theme.font(13, .semibold))
                    .frame(width: 44, height: 44)
                    .background(isSelected ? Theme.accent : (isChanged ? Theme.control : Color.clear), in: Circle())
                    .overlay {
                        if !isSelected {
                            Circle().stroke(isChanged ? Theme.accent : Theme.outline, lineWidth: isChanged ? 1.5 : 1)
                        }
                    }
                    .foregroundStyle(isSelected ? Theme.onAccent : (isChanged ? Theme.accent : Theme.soft))
                Text(tool.title)
                    .font(Theme.font(11, isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Theme.text : Theme.secondary)
                    .lineLimit(1)
            }
            .frame(width: 64)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Crop

struct CropPanel: View {
    let model: EditorModel

    private func squareButton(_ symbol: String, isOn: Bool, label: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .frame(width: 44, height: 44)
                .background(isOn ? Theme.accent : Theme.control, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(isOn ? Theme.onAccent : Theme.text)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                Button { model.rotate() } label: {
                    Image(systemName: "rotate.right")
                        .font(.system(size: 19))
                        .frame(width: 44, height: 44)
                        .background(Theme.control, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Rotate 90 degrees")
                squareButton("arrow.left.and.right.righttriangle.left.righttriangle.right",
                             isOn: model.edit.flipH, label: "Flip horizontal") { model.flip(horizontal: true) }
                squareButton("arrow.up.and.down.righttriangle.up.righttriangle.down",
                             isOn: model.edit.flipV, label: "Flip vertical") { model.flip(horizontal: false) }
                Spacer()
                Button("Reset") { model.resetCrop() }
                    .font(Theme.font(15, .medium))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 20)

            VStack(spacing: 2) {
                HStack {
                    Text("Straighten").font(Theme.font(14)).foregroundStyle(Theme.secondary)
                    Spacer()
                    Text(String(format: "%+.1f°", model.edit.straighten))
                        .font(Theme.font(14, .semibold)).monospacedDigit()
                }
                Slider(value: Binding(get: { model.edit.straighten },
                                      set: { model.edit.straighten = $0 }),
                       in: -45...45, step: 0.1, onEditingChanged: { if !$0 { model.commit() } })
                    .tint(Theme.accent)
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        model.edit.straighten = 0
                        model.commit()
                    })
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CropAspect.allCases) { aspect in
                        Button { model.setAspect(aspect) } label: {
                            ChipView(title: aspect.rawValue, selected: model.aspect == aspect, height: 36)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.vertical, 14)
    }
}
