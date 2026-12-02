import SwiftUI
import CoreText

enum Theme {
    static let bg = Color(hex: 0x0B0B0C)
    static let text = Color(hex: 0xF4F4F5)
    static let panel = Color(hex: 0x141416)
    static let border = Color(hex: 0x26262B)
    static let secondary = Color(hex: 0xA1A1AA)
    static let muted = Color(hex: 0x8E8E96)
    static let soft = Color(hex: 0xC7C7CC)
    static let track = Color(hex: 0x1C1C20)
    static let trackOn = Color(hex: 0x3A3A40)
    static let control = Color(hex: 0x232327)
    static let outline = Color(hex: 0x3A3A40)
    static let disabled = Color(hex: 0x5A5A62)
    static let sheet = Color(hex: 0x161618)
    static let group = Color(hex: 0x1E1E21)
    static let separator = Color(hex: 0x2E2E33)
    static let accent = Color.white
    static let onAccent = Color(hex: 0x0B0B0C)

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Urbanist", size: size).weight(weight)
    }

    static func registerFonts() {
        for name in ["Urbanist", "Unbounded-Light"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

struct PillButtonStyle: ButtonStyle {
    var height: CGFloat = 52
    var fontSize: CGFloat = 17
    var filled = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.font(fontSize, filled ? .semibold : .medium))
            .padding(.horizontal, 20)
            .frame(minHeight: height)
            .background(filled ? Theme.accent : Theme.control, in: Capsule())
            .foregroundStyle(filled ? Theme.onAccent : Theme.text)
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct ChipView: View {
    let title: String
    let selected: Bool
    var height: CGFloat = 34

    var body: some View {
        Text(title)
            .font(Theme.font(14, .medium))
            .padding(.horizontal, 14)
            .frame(minHeight: height)
            .background(selected ? Theme.text : Color.clear, in: Capsule())
            .overlay {
                if !selected { Capsule().stroke(Theme.outline, lineWidth: 1) }
            }
            .foregroundStyle(selected ? Theme.onAccent : Theme.soft)
            .contentShape(Capsule())
    }
}

struct CapsuleSegments<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var background = Theme.track
    var selectedBackground = Theme.trackOn

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0) { item in
                Button {
                    selection = item.0
                } label: {
                    Text(item.1)
                        .font(Theme.font(14, .medium))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(selection == item.0 ? selectedBackground : Color.clear, in: Capsule())
                        .foregroundStyle(selection == item.0 ? Theme.text : Theme.secondary)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(background, in: Capsule())
    }
}
