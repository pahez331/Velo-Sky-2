import WidgetKit
import SwiftUI

// Kleine Homescreen-Widgets (systemSmall). Gleiche Daten wie die großen Widgets:
// DWD MOSMIX, mit dem DWD-Radar abgeglichen, Radarbild von RainViewer.

struct SmallWidgets: WidgetBundle {
    var body: some Widget {
        NowDaysWidget()
        SmallTempMatrixWidget()
        SmallPrecipMatrixWidget()
        SmallSkyMatrixWidget()
        RainCountdownWidget()
        SmallRadarWidget()
        RainTodayWidget()
        ThreeDaysWidget()
    }
}

// MARK: - Bausteine

private enum SmallStyle {
    static let bg = LinearGradient(colors: [Color(hex: 0x2C5FAE), Color(hex: 0x132F5E)], startPoint: .top, endPoint: .bottom)
    static let dark = LinearGradient(colors: [Color(hex: 0x16294A), Color(hex: 0x0C1A33)], startPoint: .top, endPoint: .bottom)
    static let rain = LinearGradient(colors: [Color(hex: 0x1E4F8F), Color(hex: 0x0F2E5C)], startPoint: .top, endPoint: .bottom)
    static let ring = LinearGradient(colors: [Color(hex: 0x25306E), Color(hex: 0x141A45)], startPoint: .top, endPoint: .bottom)

    /// Farbe nach Regenstärke (mm/h), wie im Regen-Reiter
    static func rainColor(_ mmh: Double) -> Color {
        switch mmh {
        case ..<0.5: Color(hex: 0x8CD2F5)
        case ..<2: Color(hex: 0x3FA4F0)
        case ..<5: Color(hex: 0x1F5FD6)
        case ..<10: Color(hex: 0xFFC83C)
        case ..<25: Color(hex: 0xE63228)
        default: Color(hex: 0xF03CC8)
        }
    }
}

private struct Loading: View {
    let entry: SkyEntry
    var body: some View {
        Text(entry.message ?? "Lade …").font(.system(size: 12)).foregroundStyle(Theme.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Die nächsten Tage ab morgen
private func nextDays(_ e: SkyEntry, _ n: Int) -> [DayPoint] {
    Array(e.days.filter { !Fmt.calendar.isDateInToday($0.date) }.prefix(n))
}

/// Zeilen „Do ☂ 2° ━━━ 8°“ mit gemeinsamer Temperaturskala
private struct DayRows: View {
    let days: [DayPoint]
    var body: some View {
        let lo = days.map(\.tMin).min() ?? 0, hi = days.map(\.tMax).max() ?? 1
        let span = max(1, hi - lo)
        VStack(spacing: 5) {
            ForEach(days) { d in
                HStack(spacing: 5) {
                    Text(String(Fmt.weekday.string(from: d.date).prefix(2)))
                        .font(.system(size: 12, weight: .bold)).frame(width: 20, alignment: .leading)
                    Image(systemName: WxIcon.symbol(d.icon)).symbolRenderingMode(.multicolor)
                        .font(.system(size: 12)).frame(width: 18)
                    Text(Fmt.temp(d.tMin)).font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .monospacedDigit().frame(width: 26, alignment: .trailing)
                    GeometryReader { g in
                        let a = (d.tMin - lo) / span, b = (d.tMax - lo) / span
                        Capsule().fill(Color.white.opacity(0.15))
                            .overlay(alignment: .leading) {
                                Capsule().fill(LinearGradient(colors: [Color(hex: 0x7CC4FF), Color(hex: 0xFFD84A)],
                                                              startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(5, g.size.width * (b - a)))
                                    .offset(x: g.size.width * a)
                            }
                    }
                    .frame(height: 4)
                    Text(Fmt.temp(d.tMax)).font(.system(size: 12, weight: .bold))
                        .monospacedDigit().frame(width: 26, alignment: .trailing)
                }
            }
        }
        .foregroundStyle(.white)
    }
}

// MARK: - Jetzt + 3 Tage

struct NowDaysView: View {
    let entry: SkyEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if entry.days.isEmpty { Loading(entry: entry) } else {
                let c = entry.current
                let temp = c?.temp ?? entry.now?.temp ?? 0
                let icon = c?.icon ?? entry.now?.icon ?? "cloudy"
                let cond = c?.condition ?? entry.now?.condition ?? "dry"
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Fmt.temp(temp)).font(.system(size: 38, weight: .light)).minimumScaleFactor(0.7)
                        Text("Stand \(Fmt.hm.string(from: entry.fetched))").font(.system(size: 11)).foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: WxIcon.symbol(icon, condition: cond)).symbolRenderingMode(.multicolor)
                        .font(.system(size: 24))
                }
                Spacer(minLength: 4)
                DayRows(days: nextDays(entry, 3))
            }
        }
        .foregroundStyle(.white)
        .padding(13)
        .containerBackground(for: .widget) { SmallStyle.bg }
    }
}

struct NowDaysWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkySmallNowDays", provider: MatrixProvider()) { NowDaysView(entry: $0) }
            .configurationDisplayName("Jetzt + 3 Tage")
            .description("Aktuelle Temperatur mit Uhrzeit der Aktualisierung, darunter die nächsten 3 Tage.")
            .supportedFamilies([.systemSmall])
            .contentMarginsDisabled()
    }
}

// MARK: - 3 Tage

struct ThreeDaysView: View {
    let entry: SkyEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if entry.days.isEmpty { Loading(entry: entry) } else {
                let days = nextDays(entry, 3)
                Text("Vorschau").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
                Spacer(minLength: 4)
                DayRows(days: days)
                Spacer(minLength: 4)
                Text(rainLine(days)).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(hex: 0x7CC4FF)).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .foregroundStyle(.white)
        .padding(13)
        .containerBackground(for: .widget) { SmallStyle.bg }
    }

    private func rainLine(_ days: [DayPoint]) -> String {
        guard let d = days.first(where: { $0.probMax >= 50 && $0.precip >= 0.2 }) else { return "Kein Regen in Sicht" }
        return "\(Fmt.weekday.string(from: d.date).prefix(2)) Regen \(Int(d.probMax.rounded())) % · \(ParamStyle.mm(d.precip)) mm"
    }
}

struct ThreeDaysWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkySmallThreeDays", provider: MatrixProvider()) { ThreeDaysView(entry: $0) }
            .configurationDisplayName("3 Tage")
            .description("Kurzvorschau der nächsten 3 Tage mit Temperaturbalken.")
            .supportedFamilies([.systemSmall])
            .contentMarginsDisabled()
    }
}

// MARK: - Kleine Matrix (5 Tage × 24 Stunden, nur Farben)

struct SmallMatrixView: View {
    let entry: SkyEntry
    let param: WxParam
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold))
                Spacer()
                if let n = entry.now {
                    Text(Fmt.temp(entry.current?.temp ?? n.temp)).font(.system(size: 12, weight: .bold))
                }
            }
            if entry.days.isEmpty { Loading(entry: entry) } else {
                matrix(Array(entry.days.prefix(5)))
            }
        }
        .foregroundStyle(.white)
        .padding(11)
        .containerBackground(for: .widget) { SmallStyle.dark }
    }

    private func matrix(_ days: [DayPoint]) -> some View {
        let cal = Fmt.calendar
        let labelW: CGFloat = 17
        return GeometryReader { g in
            let axisH: CGFloat = 10
            let cw = (g.size.width - labelW) / 24
            let ch = min(cw * 2.2, (g.size.height - axisH - 2) / CGFloat(max(1, days.count)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: labelW)
                    ForEach([0, 6, 12, 18], id: \.self) { h in
                        Text("\(h)").font(.system(size: 8)).foregroundStyle(Theme.dim)
                            .frame(width: cw * 6, alignment: .leading)
                    }
                }
                .frame(height: axisH)
                ForEach(days) { d in
                    let today = cal.isDateInToday(d.date)
                    HStack(spacing: 0) {
                        Text(String(Fmt.weekday.string(from: d.date).prefix(2)))
                            .font(.system(size: 9, weight: today ? .heavy : .bold))
                            .foregroundStyle(today ? Theme.accent : .white)
                            .frame(width: labelW, alignment: .leading)
                        Canvas { ctx, size in
                            let byHour = Dictionary(d.hours.map { (cal.component(.hour, from: $0.time), $0) }, uniquingKeysWith: { a, _ in a })
                            for h in 0..<24 {
                                let r = CGRect(x: CGFloat(h) * cw + 0.4, y: 0.4, width: cw - 0.8, height: size.height - 0.8)
                                let color: Color
                                if let p = byHour[h] {
                                    color = ParamStyle.fill(param, p, threshold: entry.threshold) == nil
                                        ? Color.white.opacity(0.08) : ParamStyle.color(param, p, threshold: entry.threshold)
                                } else {
                                    color = Color.white.opacity(0.03)
                                }
                                ctx.fill(Path(roundedRect: r, cornerRadius: 1.2), with: .color(color))
                            }
                            if today {
                                let x = CGFloat(cal.component(.hour, from: entry.date)) * cw
                                ctx.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1.2, height: size.height)), with: .color(Theme.accent))
                            }
                        }
                        .frame(width: cw * 24, height: ch)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                }
            }
        }
    }
}

struct SmallTempMatrixWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkySmallMatrixTemp", provider: MatrixProvider()) {
            SmallMatrixView(entry: $0, param: .temp, title: "Temperatur")
        }
        .configurationDisplayName("Matrix Temperatur")
        .description("Heute + 4 Tage, jede Stunde ein Kästchen.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

struct SmallPrecipMatrixWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkySmallMatrixPrecip", provider: MatrixProvider()) {
            SmallMatrixView(entry: $0, param: .precip, title: "Regenmenge")
        }
        .configurationDisplayName("Matrix Regenmenge")
        .description("Niederschlag je Stunde, heute + 4 Tage. Je dunkler, desto mehr.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

struct SmallSkyMatrixWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkySmallMatrixSky", provider: MatrixProvider()) {
            SmallMatrixView(entry: $0, param: .sky, title: "Wetterzustand")
        }
        .configurationDisplayName("Matrix Wetterzustand")
        .description("Sonne, Wolken, Regen je Stunde, heute + 4 Tage.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

// MARK: - Regen-Countdown

/// Gleiche Daten, aber alle 5 Minuten ein Eintrag, damit „in X Min.“ mitläuft
struct CountdownProvider: TimelineProvider {
    func placeholder(in context: Context) -> SkyEntry {
        SkyEntry(date: Date(), days: [], place: "Berlin", threshold: 20, now: nil, message: "Lade …")
    }
    func getSnapshot(in context: Context, completion: @escaping (SkyEntry) -> Void) {
        Task { completion(await WidgetData.entry(withTrend: false)) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SkyEntry>) -> Void) {
        Task {
            let base = await WidgetData.entry(withTrend: false)
            let now = Date()
            let list = stride(from: 0, through: 30, by: 5).map { m -> SkyEntry in
                var e = SkyEntry(date: now.addingTimeInterval(Double(m) * 60), days: base.days, place: base.place,
                                 threshold: base.threshold, now: base.now, message: base.message)
                e.nowcast = base.nowcast
                e.current = base.current
                e.fetched = base.fetched
                return e
            }
            completion(Timeline(entries: list, policy: .after(now.addingTimeInterval(base.days.isEmpty ? 600 : 900))))
        }
    }
}

struct RainCountdownView: View {
    let entry: SkyEntry

    private var points: [NowcastPoint] {
        Array(entry.nowcast.filter { $0.time >= entry.date.addingTimeInterval(-150) }.prefix(24))
    }

    var body: some View {
        let pts = points
        VStack(alignment: .leading, spacing: 0) {
            Label(entry.place, systemImage: "umbrella.fill").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.dim).lineLimit(1)
            Spacer(minLength: 4)
            if pts.isEmpty {
                Text(entry.message ?? "Radar lädt …").font(.system(size: 13)).foregroundStyle(Theme.dim)
            } else {
                let t = texts(pts)
                Text(t.0).font(.system(size: 19, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
                Text(t.1).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 6)
            bars(pts)
        }
        .foregroundStyle(.white)
        .padding(13)
        .containerBackground(for: .widget) { SmallStyle.rain }
    }

    private func texts(_ pts: [NowcastPoint]) -> (String, String) {
        let limit = Rain.limit
        guard let si = pts.firstIndex(where: { $0.mmPerHour >= limit }) else {
            return ("Kein Regen\nin 2 Std.", "Radar \(Fmt.hm.string(from: entry.fetched))")
        }
        let rest = pts[si...]
        let ei = rest.firstIndex { $0.mmPerHour < limit }
        let peak = (ei.map { Array(pts[si..<$0]) } ?? Array(rest)).map(\.mmPerHour).max() ?? 0
        let kind = Intensity.text(peak)
        if si == 0 {
            let until = ei.map { "bis \(Fmt.hm.string(from: pts[$0].time))" } ?? "noch über 2 Std."
            return ("Regnet\ngerade", "\(kind), \(until)")
        }
        let mins = max(5, Int((pts[si].time.timeIntervalSince(entry.date) / 60).rounded()))
        let dur = ei.map { " · ca. \(Int(pts[$0].time.timeIntervalSince(pts[si].time) / 60)) Min." } ?? ""
        return ("Regen in\n\(mins) Min.", "\(kind)\(dur)")
    }

    private func bars(_ pts: [NowcastPoint]) -> some View {
        let top = max(1.0, (pts.map(\.mmPerHour).max() ?? 0) * 1.1)
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(pts.enumerated()), id: \.offset) { _, p in
                GeometryReader { g in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if p.mmPerHour >= Rain.limit {
                            Capsule().fill(LinearGradient(colors: [SmallStyle.rainColor(p.mmPerHour), SmallStyle.rainColor(p.mmPerHour).opacity(0.7)],
                                                          startPoint: .top, endPoint: .bottom))
                                .frame(height: max(4, g.size.height * min(1, p.mmPerHour / top)))
                        } else {
                            Capsule().fill(Color.white.opacity(0.12)).frame(height: 3)
                        }
                    }
                }
            }
        }
        .frame(height: 36)
    }
}

struct RainCountdownWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkySmallCountdown", provider: CountdownProvider()) { RainCountdownView(entry: $0) }
            .configurationDisplayName("Regen-Countdown")
            .description("Wann der Regen kommt, mit Säulen für die nächsten 2 Stunden (DWD-Radar).")
            .supportedFamilies([.systemSmall])
            .contentMarginsDisabled()
    }
}

// MARK: - Mini-Radar

struct SmallRadarView: View {
    let entry: SkyEntry
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let img = entry.radar {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Text("Radar lädt …").font(.system(size: 12)).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(alignment: .leading) {
                Text(entry.place).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                Spacer()
                if let t = entry.radarTime {
                    Text(Fmt.hm.string(from: t)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                }
            }
            .foregroundStyle(.white)
            .padding(9)
        }
        .containerBackground(for: .widget) { Color(hex: 0x13263F) }
    }
}

struct SmallRadarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkySmallRadar", provider: ComboProvider()) { SmallRadarView(entry: $0) }
            .configurationDisplayName("Mini-Radar")
            .description("Regenradar rund um deinen Standort, zeigt die nächste Stunde in Viertelstunden.")
            .supportedFamilies([.systemSmall])
            .contentMarginsDisabled()
    }
}

// MARK: - Regen heute

struct RainTodayView: View {
    let entry: SkyEntry
    var body: some View {
        VStack(spacing: 4) {
            if let d = entry.days.first(where: { Fmt.calendar.isDateInToday($0.date) }) {
                let rest = d.hours.filter { $0.time >= entry.date.addingTimeInterval(-3600) }
                let sum = rest.map(\.precip).reduce(0, +)
                let prob = rest.compactMap(\.prob).max() ?? 0
                ZStack {
                    Circle().stroke(Color.white.opacity(0.12), lineWidth: 10)
                    Circle().trim(from: 0, to: max(0.02, prob / 100))
                        .stroke(SmallStyle.rainColor(max(0.3, sum / 3)), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text(sum < 0.05 ? "0" : ParamStyle.mm(sum)).font(.system(size: 24, weight: .bold)).minimumScaleFactor(0.6)
                        Text("mm heute").font(.system(size: 10)).foregroundStyle(Theme.dim)
                    }
                }
                .padding(.horizontal, 10)
                Text(detail(rest, sum: sum, prob: prob)).font(.system(size: 11)).foregroundStyle(Theme.dim)
                    .lineLimit(1).minimumScaleFactor(0.7)
            } else {
                Loading(entry: entry)
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .containerBackground(for: .widget) { SmallStyle.ring }
    }

    /// „62 % · meist 14–17 Uhr“: stärkster 3-Stunden-Abschnitt des restlichen Tages
    private func detail(_ hrs: [HourPoint], sum: Double, prob: Double) -> String {
        guard sum >= 0.1, hrs.count > 0 else { return "Heute trocken" }
        var best = 0, bestSum = -1.0
        for i in 0..<hrs.count {
            let s = hrs[i..<min(i + 3, hrs.count)].map(\.precip).reduce(0, +)
            if s > bestSum { bestSum = s; best = i }
        }
        let a = Fmt.calendar.component(.hour, from: hrs[best].time)
        let b = Fmt.calendar.component(.hour, from: hrs[min(best + 2, hrs.count - 1)].time) + 1
        return "\(Int(prob.rounded())) % · meist \(a)–\(b) Uhr"
    }
}

struct RainTodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkySmallRainToday", provider: MatrixProvider()) { RainTodayView(entry: $0) }
            .configurationDisplayName("Regen heute")
            .description("Regenmenge für den restlichen Tag, Ring = Regenwahrscheinlichkeit.")
            .supportedFamilies([.systemSmall])
            .contentMarginsDisabled()
    }
}
