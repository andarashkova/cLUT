import SwiftUI

// MARK: - New preset

struct SavePresetSheet: View {
    let edit: EditSettings
    let thumbnail: UIImage?
    var onSave: (String) -> Void

    @State private var name = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private let maxNameLength = 30
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var canSave: Bool { !trimmed.isEmpty && !edit.changeList.isEmpty }

    private func save() {
        guard canSave else { return }
        onSave(trimmed)
        dismiss()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button("Cancel") { dismiss() }
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Text("New preset").font(Theme.font(17, .semibold))
                Spacer()
                Button("Save", action: save)
                .font(Theme.font(16, .semibold))
                .foregroundStyle(canSave ? Theme.text : Theme.disabled)
                .disabled(!canSave)
            }
            .font(Theme.font(16))
            .padding(.bottom, 20)

            HStack(spacing: 14) {
                Color(hex: 0x222222)
                    .frame(width: 64, height: 84)
                    .overlay { if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() } }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Name").font(Theme.font(13)).foregroundStyle(Theme.secondary)
                    TextField("", text: $name, prompt: Text("Warm film").foregroundStyle(Theme.muted))
                        .font(Theme.font(17))
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .onChange(of: name) { _, newName in
                            if newName.count > maxNameLength { name = String(newName.prefix(maxNameLength)) }
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(Theme.group, in: RoundedRectangle(cornerRadius: 12))
                    Text("\(name.count)/\(maxNameLength)").font(Theme.font(11)).foregroundStyle(Theme.muted)
                }
            }

            Text("Saved in this preset")
                .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                .padding(.top, 22).padding(.bottom, 8)

            if edit.changeList.isEmpty {
                Text("Nothing to save yet. Pick a preset or move a slider first.")
                    .font(Theme.font(14)).foregroundStyle(Theme.muted)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(edit.changeList, id: \.self) { item in
                        Text(item)
                            .font(Theme.font(13, .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Theme.control, in: Capsule())
                    }
                }
            }

            Text("Crop and rotation stay with the photo and are not saved.")
                .font(Theme.font(12)).foregroundStyle(Theme.muted)
                .padding(.top, 14)

            Spacer(minLength: 0)
        }
        .padding(20)
        .foregroundStyle(Theme.text)
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .onAppear { focused = true }
    }
}

// MARK: - Paste edits

struct PasteSheet: View {
    let source: EditSettings
    let targetLabel: String
    var onPaste: (Set<EditGroup>) -> Void

    @State private var chosen: Set<EditGroup> = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Paste edits").font(Theme.font(28)).tracking(-0.5)
                Spacer()
                Button(chosen.count == EditGroup.allCases.count ? "Deselect all" : "Select all") {
                    chosen = chosen.count == EditGroup.allCases.count ? [] : Set(EditGroup.allCases)
                }
                .font(Theme.font(15, .medium))
                .foregroundStyle(Theme.secondary)
            }
            .padding(.bottom, 16)

            VStack(spacing: 0) {
                ForEach(EditGroup.allCases) { group in
                    Button {
                        if chosen.contains(group) { chosen.remove(group) } else { chosen.insert(group) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: chosen.contains(group) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundStyle(chosen.contains(group) ? Theme.accent : Theme.outline)
                            Text(group.rawValue).font(Theme.font(16))
                            Spacer()
                            Text(source.summary(of: group) ?? "Not changed")
                                .font(Theme.font(13))
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 50)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if group != EditGroup.allCases.last {
                        Rectangle().fill(Theme.separator).frame(height: 1)
                    }
                }
            }
            .background(Theme.group, in: RoundedRectangle(cornerRadius: 22))

            Text("Crop and rotation are never pasted. Every photo keeps its own framing.")
                .font(Theme.font(12)).foregroundStyle(Theme.muted)
                .padding(.top, 12)

            Spacer(minLength: 16)

            Button {
                onPaste(chosen)
                dismiss()
            } label: {
                Text(chosen.isEmpty ? "Choose what to paste"
                     : "Paste \(chosen.count) group\(chosen.count == 1 ? "" : "s") \(targetLabel)")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(filled: !chosen.isEmpty))
            .disabled(chosen.isEmpty)
        }
        .padding(20)
        .foregroundStyle(Theme.text)
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .onAppear {
            chosen = Set(EditGroup.allCases.filter { source.summary(of: $0) != nil })
        }
    }
}

// MARK: - Flow layout

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxX, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
