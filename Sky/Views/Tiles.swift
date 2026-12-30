import SwiftUI

/// Maße aus der Vorlage (iPhone-Breite 393 pt): Rand 13, Abstand 12, Kachel 82, Karte 178
enum Layout {
    static let margin: CGFloat = 13
    static let gap: CGFloat = 12
    static var width: CGFloat { UIScreen.main.bounds.width }
    static var tile: CGFloat { floor((width - 2 * margin - 3 * gap) / 4) }
    static var map: CGFloat { tile * 2 + gap }
    /// Matrixzelle: Kartenbreite − Innenabstand − Beschriftungen, geteilt durch 24
    static var cell: CGFloat { floor((width - 2 * margin - 24) / (24 + 1.75 + 1.3) * 10) / 10 }
}

private struct Tile<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .frame(width: Layout.tile, height: Layout.tile)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
            .foregroundStyle(.white)
    }
}

struct TempTile: View {
    let now: Double, low: Double, high: Double
    var body: some View {
        Tile {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 0) {
                    Text("°C").font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 0)
                    Text("\(Int(now.rounded()))").font(.system(size: 36, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
                Spacer(minLength: 0)
                GeometryReader { g in
                    let f = Swift.min(1, Swift.max(0, (now - low) / Swift.max(1, high - low)))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.28)).frame(height: 6)
                        Circle().fill(.white).frame(width: 10, height: 10).offset(x: f * (g.size.width - 10))
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 10)
                HStack(spacing: 0) {
                    Text("\(Int(low.rounded()))°"); Spacer(minLength: 0); Text("\(Int(high.rounded()))°")
                }
                .font(.system(size: 12)).lineLimit(1)
            }
            .padding(.horizontal, 9).padding(.vertical, 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Temperatur \(Int(now.rounded())) Grad, heute \(Int(low.rounded())) bis \(Int(high.rounded()))")
    }
}

struct ConditionTile: View {
    let text: String
    var body: some View {
        Tile {
            Text(text).font(.system(size: 16)).multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.6).padding(6)
        }
    }
}

struct WindTile: View {
    let dir: Double, gust: Double
    var body: some View {
        Tile {
            ZStack {
                ForEach(0..<16, id: \.self) { i in
                    Capsule().fill(Color.white.opacity(0.55)).frame(width: 1.2, height: i % 4 == 0 ? 6 : 3.5)
                        .offset(y: -Layout.tile * 0.4).rotationEffect(.degrees(Double(i) * 22.5))
                }
                Text("N").font(.system(size: 8, weight: .semibold)).offset(y: -Layout.tile * 0.3)
                Image(systemName: "location.north.fill").font(.system(size: Layout.tile * 0.55))
                    .foregroundStyle(Color.white.opacity(0.2))
                    .rotationEffect(.degrees(dir + 180))
                VStack(spacing: -1) {
                    Text("max").font(.system(size: 10, weight: .bold))
                    Text("\(Int(gust.rounded()))").font(.system(size: 24, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                    Text("km/h").font(.system(size: 9, weight: .bold))
                }
                .frame(width: Layout.tile * 0.7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Böen bis \(Int(gust.rounded())) Kilometer pro Stunde")
    }
}

struct PressureTile: View {
    let value: Double?, trend: Double?
    var body: some View {
        Tile {
            ZStack {
                ForEach(0..<28, id: \.self) { i in
                    Capsule().fill(Color.white.opacity(0.45)).frame(width: 1.2, height: 5)
                        .offset(y: -Layout.tile * 0.4).rotationEffect(.degrees(Double(i) * 10 - 135))
                }
                VStack(spacing: 0) {
                    Image(systemName: arrow).font(.system(size: 15, weight: .bold))
                    Text(value.map { "\(Int($0.rounded()))" } ?? "–").font(.system(size: 21, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text("hPa").font(.system(size: 11))
                }
                .frame(width: Layout.tile * 0.72)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Luftdruck \(value.map { String(Int($0.rounded())) } ?? "unbekannt") Hektopascal")
    }

    private var arrow: String {
        guard let t = trend else { return "arrow.right" }
        return t > 1 ? "arrow.up" : (t < -1 ? "arrow.down" : "arrow.right")
    }
}

struct MiniMapTile: View {
    @EnvironmentObject var store: WeatherStore
    var openMap: () -> Void
    var openWarnings: () -> Void

    var body: some View {
        // gleiches Regenradar wie im Karten-Tab: jüngstes Bild, bis „jetzt“ entlang der Zugbahn weitergeschoben
        let m = store.rainMosaic
        let last = m?.frames.last
        let off = shift(m, last)
        ZStack(alignment: .bottom) {
            RadarMap(center: store.coordinate, span: 0.8,
                     showClouds: store.miniCloud != nil, cloudRect: store.miniCloudRect, cloudImage: store.miniCloud?.image,
                     stations: store.stations,
                     mosaicRect: m?.rect, detailRect: m?.detailRect, rainLayers: (m != nil && last != nil) ? [m!.layer(last!)] : [], rainOffsets: [off],
                     local: store.localRadar.min { abs($0.time.timeIntervalSinceNow) < abs($1.time.timeIntervalSinceNow) }, interactive: false)
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: openMap)
            if let w = store.warnings.first {
                Button(action: openWarnings) {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12))
                        Text(w.event).lineLimit(1).minimumScaleFactor(0.6)
                        Spacer(minLength: 2)
                        Text(Fmt.relative(w.onset)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 9).frame(height: 26)
                    .background(Capsule().fill(color(w.severity)))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 7).padding(.bottom, 8)
            }
        }
        .frame(width: Layout.map, height: Layout.map)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
    }

    /// Verschiebung des jüngsten Radarbildes bis „jetzt“
    private func shift(_ m: RainMosaic?, _ last: RainMosaicFrame?) -> (x: Double, y: Double) {
        guard let m, let last else { return (0, 0) }
        return m.offset(minutes: max(0, Date().timeIntervalSince(last.time) / 60), at: store.coordinate)
    }

    func color(_ severity: String) -> Color {
        switch severity {
        case "extreme": Color(hex: 0x9B2FAE)
        case "severe": Color(hex: 0xD93A2E)
        case "moderate": Theme.warn
        default: Color(hex: 0xE8B92C)
        }
    }
}
