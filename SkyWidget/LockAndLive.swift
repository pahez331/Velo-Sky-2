import WidgetKit
import SwiftUI
import ActivityKit

// MARK: - Sperrbildschirm-Widgets

struct LockEntry: TimelineEntry {
    let date: Date
    let temp: Double?
    let symbol: String
    let rainText: String       // „Regen 18:40“ / „Trocken“
    let prob: Double           // höchste Regenwahrscheinlichkeit der nächsten Stunde
}

struct LockProvider: TimelineProvider {
    func placeholder(in context: Context) -> LockEntry {
        LockEntry(date: Date(), temp: 7, symbol: "cloud.fill", rainText: "Trocken", prob: 10)
    }
    func getSnapshot(in context: Context, completion: @escaping (LockEntry) -> Void) {
        Task { completion(await load()) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LockEntry>) -> Void) {
        Task { completion(Timeline(entries: [await load()], policy: .after(Date().addingTimeInterval(20 * 60)))) }
    }

    private func load() async -> LockEntry {
        let (lat, lon, _) = WidgetData.location()
        async let f = try? DWD.forecast(lat: lat, lon: lon)
        async let r = try? DWD.radar(lat: lat, lon: lon, distance: 6000, packed: false)
        let radar = await r
        let hours = Blend.apply((await f)?.hours ?? [], nowcast: radar?.nowcast ?? [])
        let start = Fmt.calendar.dateInterval(of: .hour, for: Date())?.start ?? Date()
        let now = hours.first { $0.time >= start }
        let next = hours.filter { $0.time >= start && $0.time < start.addingTimeInterval(2 * 3600) }
        var text = "Trocken"
        if let pts = radar?.nowcast.filter({ $0.time >= Date().addingTimeInterval(-150) }), !pts.isEmpty {
            if pts[0].mmPerHour >= 0.1 {
                text = pts.first(where: { $0.mmPerHour < Rain.limit }).map { "Regen bis \(Fmt.hm.string(from: $0.time))" } ?? "Regen"
            } else if let s = pts.first(where: { $0.mmPerHour >= Rain.limit }) {
                text = "Regen \(Fmt.hm.string(from: s.time))"
            } else { text = "2 h trocken" }
        } else if let r = hours.first(where: { $0.time >= start && (($0.prob ?? 0) >= 50 || $0.precip >= 0.3) }) {
            text = "Regen ab \(Fmt.h.string(from: r.time)) Uhr"
        }
        return LockEntry(date: Date(), temp: now?.temp, symbol: WxIcon.symbol(now?.icon ?? "cloudy", condition: now?.condition ?? "dry"),
                         rainText: text, prob: next.compactMap(\.prob).max() ?? 0)
    }
}

struct LockView: View {
    @Environment(\.widgetFamily) private var family
    let e: LockEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: e.prob, in: 0...100) {
                Image(systemName: "umbrella")
            } currentValueLabel: {
                Text("\(Int(e.prob))")
            }
            .gaugeStyle(.accessoryCircular)
            .containerBackground(for: .widget) { Color.clear }
        case .accessoryInline:
            Text("\(e.temp.map { Fmt.temp($0) } ?? "–") · \(e.rainText)")
                .containerBackground(for: .widget) { Color.clear }
        default:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: e.symbol)
                    Text(e.temp.map { Fmt.temp($0) } ?? "–").font(.headline)
                    Spacer(minLength: 0)
                    Text("\(Int(e.prob)) %").font(.caption)
                }
                Text(e.rainText).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .containerBackground(for: .widget) { Color.clear }
        }
    }
}

struct LockWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkyLock", provider: LockProvider()) { LockView(e: $0) }
            .configurationDisplayName("Regen & Temperatur")
            .description("Für den Sperrbildschirm: nächster Regen laut DWD-Radar.")
            .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

// MARK: - Live-Aktivität „Regen in … Min.“

/// Balkendiagramm: Regen der kommenden Stunde in 5-Min.-Schritten (DWD-Radar, 1 km)
struct RainBars: View {
    let bars: [Double]
    let start: Date
    var height: CGFloat = 54
    var labels = true

    /// Wurzel-Skala bis 10 mm/h – Niesel bleibt sichtbar, Starkregen sprengt nichts
    private func frac(_ v: Double) -> CGFloat { v < Rain.limit ? 0 : CGFloat(max(0.08, min(1, (v / 10).squareRoot()))) }
    private func color(_ v: Double) -> Color {
        v >= 10 ? Color(hex: 0xB52FD8) : v >= 4 ? Color(hex: 0x2F5BEA) : v >= 1 ? Color(hex: 0x3A8DF2) : Color(hex: 0x7CC4FF)
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, v in
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.12))
                        RoundedRectangle(cornerRadius: 2).fill(color(v)).frame(height: height * frac(v))
                    }
                    .frame(height: height)
                }
            }
            if labels {
                HStack {
                    Text("Jetzt")
                    Spacer()
                    Text(Fmt.hm.string(from: start.addingTimeInterval(30 * 60)))
                    Spacer()
                    Text(Fmt.hm.string(from: start.addingTimeInterval(60 * 60)))
                }
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
            }
        }
    }
}

struct RainLiveActivity: Widget {
    private static func title(_ s: RainAttributes.ContentState, _ place: String) -> String {
        s.raining ? "Es regnet in \(place)" : "Regen ab \(Fmt.hm.string(from: s.start))"
    }
    private static func sub(_ s: RainAttributes.ContentState) -> String {
        s.raining ? (s.end.map { "bis \(Fmt.hm.string(from: $0)) · \(Intensity.text(s.peak))" } ?? "länger anhaltend · \(Intensity.text(s.peak))")
                  : Intensity.text(s.peak)
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RainAttributes.self) { ctx in
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "cloud.rain.fill").font(.system(size: 22)).symbolRenderingMode(.multicolor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.title(ctx.state, ctx.attributes.place)).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Text(Self.sub(ctx.state)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    }
                    Spacer()
                    if !ctx.state.raining && ctx.state.start > Date() {
                        Text(timerInterval: Date()...ctx.state.start, countsDown: true)
                            .font(.system(size: 22, weight: .bold)).monospacedDigit().frame(width: 70).multilineTextAlignment(.trailing)
                    }
                }
                if !ctx.state.bars.isEmpty { RainBars(bars: ctx.state.bars, start: ctx.state.barsStart) }
            }
            .foregroundStyle(.white)
            .padding(14)
            .activityBackgroundTint(Color(hex: 0x2E4D6A))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "cloud.rain.fill").font(.system(size: 22)).symbolRenderingMode(.multicolor)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(Self.title(ctx.state, ctx.attributes.place)).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !ctx.state.raining && ctx.state.start > Date() {
                        Text(timerInterval: Date()...ctx.state.start, countsDown: true).monospacedDigit().frame(width: 56)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if ctx.state.bars.isEmpty { Text(Self.sub(ctx.state)).font(.system(size: 13)) }
                    else { RainBars(bars: ctx.state.bars, start: ctx.state.barsStart, height: 40) }
                }
            } compactLeading: {
                Image(systemName: "cloud.rain.fill").symbolRenderingMode(.multicolor)
            } compactTrailing: {
                if !ctx.state.raining && ctx.state.start > Date() {
                    Text(timerInterval: Date()...ctx.state.start, countsDown: true).monospacedDigit().frame(width: 44)
                } else {
                    RainBars(bars: Array(ctx.state.bars.prefix(12)), start: ctx.state.barsStart, height: 14, labels: false).frame(width: 44)
                }
            } minimal: {
                Image(systemName: "cloud.rain.fill").symbolRenderingMode(.multicolor)
            }
        }
    }
}
