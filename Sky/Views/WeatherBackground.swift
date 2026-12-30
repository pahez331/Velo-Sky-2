import SwiftUI

/// Hintergrund je nach Wetterlage; nach Sonnenuntergang dunkler. Regen/Schnee leicht animiert (20 fps, sparsam).
struct WeatherBackground: View {
    let condition: String
    let icon: String
    let night: Bool
    var animate = true

    private enum Kind { case clear, partly, cloudy, rain, snow, thunder, fog }

    private var kind: Kind {
        switch condition {
        case "thunderstorm", "hail": return .thunder
        case "snow", "sleet": return .snow
        case "rain": return .rain
        case "fog": return .fog
        default: break
        }
        switch icon {
        case "clear-day", "clear-night": return .clear
        case "partly-cloudy-day", "partly-cloudy-night": return .partly
        case "fog": return .fog
        case "rain": return .rain
        case "snow", "sleet": return .snow
        case "thunderstorm": return .thunder
        default: return .cloudy
        }
    }

    /// Tagesfarben (oben, unten); nachts werden sie abgedunkelt
    private var colors: (UInt32, UInt32) {
        switch kind {
        case .clear: (0x3D79B8, 0x335676)
        case .partly: (0x3F6D98, 0x335676)
        case .cloudy: (0x56697B, 0x3E5366)
        case .rain: (0x46576A, 0x2F4255)
        case .snow: (0x7A8C9E, 0x52667A)
        case .thunder: (0x353B56, 0x23293D)
        case .fog: (0x7B848C, 0x5A646D)
        }
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: colors.0), Color(hex: colors.1)], startPoint: .top, endPoint: .bottom)
            if night { Color(hex: 0x081424).opacity(0.45) }
            if animate && (kind == .rain || kind == .snow || kind == .thunder) {
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, size in draw(&ctx, size, t) }
                }
            }
            if night && kind == .clear {
                Canvas { ctx, size in
                    for i in 0..<60 {
                        let x = rnd(i, 1) * size.width, y = rnd(i, 2) * size.height * 0.45
                        let r = 0.5 + rnd(i, 3) * 1.1
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.25 + 0.5 * rnd(i, 4))))
                    }
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.8), value: night)
    }

    private func rnd(_ i: Int, _ s: Double) -> Double {
        let v = sin(Double(i) * 12.9898 + s * 78.233) * 43758.5453
        return v - floor(v)
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ t: Double) {
        let w = size.width, h = size.height
        if kind == .snow {
            for i in 0..<70 {
                let r = 1 + rnd(i, 14) * 1.8
                let y = (rnd(i, 15) * (h + 20) + t * (25 + rnd(i, 16) * 30)).truncatingRemainder(dividingBy: h + 20) - 10
                let x = rnd(i, 17) * w + sin(t * 0.7 + Double(i)) * 10
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.35 + rnd(i, 18) * 0.3)))
            }
        } else {
            let n = kind == .thunder ? 110 : 70
            var p = Path()
            for i in 0..<n {
                let len = 10 + rnd(i, 10) * 8
                let y = (rnd(i, 12) * (h + 40) + t * 600 * (0.8 + rnd(i, 13) * 0.4)).truncatingRemainder(dividingBy: h + 40) - 20
                let x = rnd(i, 11) * (w + 30) - (y / h) * 25
                p.move(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x - 2.5, y: y + len))
            }
            ctx.stroke(p, with: .color(.white.opacity(0.16)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
            if kind == .thunder {
                let ph = t.truncatingRemainder(dividingBy: 8)
                if ph > 7.5 && ph < 7.75 { ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(0.12))) }
            }
        }
    }
}
