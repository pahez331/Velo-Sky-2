import SwiftUI

/// Farben im Stil der Vorlage: tiefes Wetterblau, helle Glas-Karten
enum Theme {
    static let bg = Color(hex: 0x335676)
    static let bgTop = Color(hex: 0x335676)
    static let bgBottom = Color(hex: 0x335676)
    static let card = Color(hex: 0x0A1A2A).opacity(0.16)
    static let pill = Color.white.opacity(0.12)
    static let tabSelected = Color(hex: 0x24496F)
    static let rainPast = Color(hex: 0x4390A4)
    static let cardStroke = Color.white.opacity(0.16)
    static let text = Color.white
    static let text2 = Color(hex: 0xD3DEE8)
    static let dim = Color(hex: 0xA9BCCD)
    static let muted = Color(hex: 0x8FA6BB)
    static let accent = Color(hex: 0xF3AE3D)      // Orange: „jetzt“, Hervorhebungen
    static let mint = Color(hex: 0x7CF5C4)
    static let rain = Color(hex: 0x71F3FC)
    static let warn = Color(hex: 0xEE8632)

    static func display(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

/// Abgerundete Karte wie in der Vorlage
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
    }
}

/// Kleine Pille, z. B. für Einheiten
struct UnitPill: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 15, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(0.14)))
    }
}

/// Segment-Umschalter (1h / 3h / 12h)
struct Segments<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items.indices, id: \.self) { i in
                let item = items[i]
                Button { selection = item.0 } label: {
                    Text(item.1).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        .frame(minWidth: 38).frame(height: 30).padding(.horizontal, 2)
                        .foregroundStyle(.white)
                        .background(Capsule().fill(selection == item.0 ? Color.white.opacity(0.22) : .clear))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.1)))
    }
}
