import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

struct GalleryView: View {
    @Environment(Library.self) private var library
    @State private var pickerItem: PhotosPickerItem?
    @State private var editor: EditorModel?
    @State private var isImporting = false

    @State private var isSelecting = false
    @State private var selection: Set<UUID> = []
    @State private var exportItems: [ExportItem] = []
    @State private var confirmRemove: Set<UUID> = []
    @State private var toast: String?
    @State private var pressedID: UUID?
    @State private var showPaste = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.bg.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                header

                if library.projects.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 2) {
                            ForEach(library.projects) { project in
                                tile(project)
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.bottom, 120)
                    }
                }
            }

            if isSelecting {
                selectionBar
            } else {
                importButton
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $editor) { model in
            EditorView(model: model, library: library)
        }
        .sheet(isPresented: Binding(get: { !exportItems.isEmpty }, set: { if !$0 { exportItems = [] } })) {
            let videos = exportItems.filter(\.isVideo).count, photos = exportItems.count - videos
            ExportSheet(items: exportItems, engine: library.engine, onSaved: {
                toast = photos + videos > 1 ? "\(itemsLabel(photos: photos, videos: videos)) saved to Photos"
                    : (videos == 1 ? "Video saved to Gallery" : "Saved to Photos")
                isSelecting = false
                selection = []
            })
        }
        .overlay {
            if let toast {
                Text(toast)
                    .font(Theme.font(14, .medium))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.control, in: Capsule())
                    .overlay(Capsule().stroke(Theme.outline, lineWidth: 1))
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.25), value: toast)
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            toast = nil
        }
        .sheet(isPresented: $showPaste) {
            if let source = library.clipboard?.edit {
                let count = selection.count
                PasteSheet(source: source,
                           targetLabel: count == 1 ? "to 1 photo" : "to \(count) photos") { groups in
                    library.paste(groups, to: selection)
                    toast = count == 1 ? "Edits pasted" : "Edits pasted to \(count) photos"
                    isSelecting = false
                    selection = []
                }
            }
        }
        .confirmationDialog(
            confirmRemove.count > 1 ? "Remove \(confirmRemove.count) photos from the gallery?" : "Remove this photo from the gallery?",
            isPresented: Binding(get: { !confirmRemove.isEmpty }, set: { if !$0 { confirmRemove = [] } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                library.remove(confirmRemove)
                selection.subtract(confirmRemove)
                confirmRemove = []
                if library.projects.isEmpty { isSelecting = false }
            }
        } message: {
            Text("The originals stay in Photos.")
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            isImporting = true
            Task {
                let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
                if isVideo {
                    if let id = item.itemIdentifier, let project = await library.importVideo(assetID: id) {
                        open(project)
                    } else if item.itemIdentifier == nil {
                        library.errorText = "Could not open this video."
                    }
                } else if let data = try? await item.loadTransferable(type: Data.self),
                          let project = library.importPhoto(data: data) {
                    open(project)
                }
                isImporting = false
                pickerItem = nil
            }
        }
    }

    private func open(_ project: Project) {
        editor = EditorModel(project: project, library: library)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text("Gallery")
                    .font(Theme.font(44, .light))
                    .tracking(-1.5)
                Spacer()
                if !library.projects.isEmpty {
                    Button(isSelecting ? "Cancel" : "Select") {
                        isSelecting.toggle()
                        selection = []
                    }
                    .font(Theme.font(15, .medium))
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(Theme.control, in: Capsule())
                    .buttonStyle(.plain)
                }
            }
            .frame(minHeight: 44)
            .foregroundStyle(Theme.text)

            if isSelecting {
                Text(selection.isEmpty ? "Select photos" : "\(selection.count) selected")
                    .font(Theme.font(15))
                    .foregroundStyle(Theme.secondary)
            }

            if let error = library.errorText {
                Text(error).font(Theme.font(13)).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Text("No photos yet")
                .font(Theme.font(20, .medium))
                .foregroundStyle(Theme.text)
            Text("Import a photo to start editing")
                .font(Theme.font(15))
                .foregroundStyle(Theme.secondary)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Grid

    private let holdToSelect: Double = 2

    private func tile(_ project: Project) -> some View {
        let selected = selection.contains(project.id)
        let pressed = pressedID == project.id
        return Color(hex: 0x222222)
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay {
                if let thumb = project.thumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .overlay {
                if selected { Color.white.opacity(0.18) }
            }
            .overlay(alignment: .bottomLeading) {
                if project.isVideo {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill").font(.system(size: 9))
                        Text(String(format: "%d:%02d", Int(project.duration) / 60, Int(project.duration) % 60))
                            .font(Theme.font(11, .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelecting { selectionCircle(selected) }
            }
            .scaleEffect(pressed ? 0.94 : 1)
            .animation(.easeInOut(duration: pressed ? holdToSelect : 0.15), value: pressed)
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelecting {
                    toggle(project)
                } else {
                    open(project)
                }
            }
            .onLongPressGesture(minimumDuration: holdToSelect, perform: {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                pressedID = nil
                if !isSelecting {
                    isSelecting = true
                    selection = [project.id]
                } else {
                    selection.insert(project.id)
                }
            }, onPressingChanged: { isPressing in
                pressedID = isPressing ? project.id : nil
            })
            .accessibilityElement()
            .accessibilityLabel(project.isTestGrid ? "Test grid" : (project.isVideo ? "Video" : "Photo"))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(named: "Select") {
                if !isSelecting { isSelecting = true }
                selection.insert(project.id)
            }
    }

    private func toggle(_ project: Project) {
        if selection.contains(project.id) {
            selection.remove(project.id)
        } else {
            selection.insert(project.id)
        }
    }

    private func selectionCircle(_ selected: Bool) -> some View {
        ZStack {
            if selected {
                Circle().fill(Color(hex: 0x0A84FF))
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Circle().fill(Color.black.opacity(0.25))
            }
            Circle().stroke(Color.white, lineWidth: 1.5)
        }
        .frame(width: 22, height: 22)
        .shadow(color: .black.opacity(0.3), radius: 2)
        .padding(6)
    }

    // MARK: - Bottom

    private var importButton: some View {
        PhotosPicker(selection: $pickerItem, matching: .any(of: [.images, .videos]),
                     photoLibrary: .shared()) {
            HStack(spacing: 8) {
                if isImporting {
                    ProgressView().tint(Theme.onAccent)
                } else {
                    Image(systemName: "plus").font(.system(size: 17, weight: .bold))
                }
                Text("Import")
            }
            .font(Theme.font(17, .semibold))
            .padding(.horizontal, 28)
            .frame(height: 56)
            .background(Theme.accent, in: Capsule())
            .foregroundStyle(Theme.onAccent)
            .shadow(color: .black.opacity(0.5), radius: 12, y: 8)
        }
        .padding(.bottom, 12)
    }

    private var selectionBar: some View {
        let selectedItems = library.projects.filter { selection.contains($0.id) }
        return HStack {
            Button {
                exportItems = selectedItems.map { library.exportItem(for: $0) }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel("Export selected")
            Menu {
                Button {
                    if let project = selectedItems.first { library.copyEdits(from: project) }
                    toast = "Edits copied"
                } label: {
                    Label("Copy Edits", systemImage: "doc.on.doc")
                }
                .disabled(selection.count != 1)
                Button {
                    showPaste = true
                } label: {
                    Label("Paste Edits…", systemImage: "doc.on.clipboard")
                }
                .disabled(library.clipboard == nil)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel("Copy or paste edits")
            Spacer()
            Text(selection.isEmpty ? "Select photos" : "\(selection.count) selected")
                .font(Theme.font(15, .medium))
            Spacer()
            Button {
                confirmRemove = selection
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel("Remove selected")
        }
        .foregroundStyle(Theme.text)
        .disabled(selection.isEmpty)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .frame(maxWidth: .infinity)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}
