import SwiftUI

/// Reiter „Regen“: Kurzfassung, Regen der nächsten 2 h, 24 h und 10 Tage, kleines Radar
struct PrecipView: View {
    @EnvironmentObject var store: WeatherStore
    var openMap: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                nowcastCard
                dayCard
                tenDayCard
                radarCard
                Text("Daten: DWD-Radar (2 h), DWD MOSMIX (10 Tage), ab Tag 11 ECMWF")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
            }
            .padding(.horizontal, Layout.margin)
            .padding(.top, 16)
            .padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .refreshable { await store.refresh() }
    }

    // MARK: Kurzfassung

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: summary.icon).font(.system(size: 30)).symbolRenderingMode(.multicolor)
            Text(summary.title)
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
            Label(store.placeName, systemImage: "location.fill")
                .font(.system(size: 17)).foregroundStyle(Theme.text2)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    private var summary: (title: String, icon: String) {
        let now = Date()
        let pts = store.nowcast.filter { $0.time >= now.addingTimeInterval(-150) }
        let wetNow = (pts.first?.mmPerHour ?? 0) >= Rain.limit
        if wetNow {
            let peak = pts.prefix { $0.mmPerHour >= Rain.limit }.map(\.mmPerHour).max() ?? Rain.limit
            if let dry = pts.first(where: { $0.mmPerHour < Rain.limit }) {
                return ("\(Intensity.text(peak)) bis \(Fmt.hm.string(from: dry.time)).", "cloud.rain.fill")
            }
            return ("\(Intensity.text(peak)), hält an.", "cloud.heavyrain.fill")
        }
        if let first = pts.first(where: { $0.mmPerHour >= Rain.limit }) {
            let peak = pts.drop { $0.mmPerHour < Rain.limit }.prefix { $0.mmPerHour >= Rain.limit }.map(\.mmPerHour).max() ?? Rain.limit
            return ("\(Intensity.text(peak)) um \(Fmt.hm.string(from: first.time)).", "cloud.drizzle.fill")
        }
        if let h = (store.hours + store.trendHours).first(where: { $0.time > now && $0.precip >= Rain.limit && ($0.prob ?? 100) > 15 }) {
            let day = Fmt.calendar.isDateInToday(h.time) ? "heute" : (Fmt.calendar.isDateInTomorrow(h.time) ? "morgen" : Fmt.weekday.string(from: h.time) + ".")
            return ("Trocken. Nächster Regen \(day) gegen \(Fmt.h.string(from: h.time)) Uhr.", "sun.max.fill")
        }
        return ("Die nächsten Tage trocken.", "sun.max.fill")
    }

    // MARK: Karten

    private var nowcastCard: some View {
        let now = Date()
        let pts = Array(store.nowcast.filter { $0.time >= now.addingTimeInterval(-150) }.prefix(24))
        let items = pts.enumerated().map { i, p in
            ModernBars.Item(id: i, value: p.mmPerHour, prob: nil,
                            label: i % 6 == 0 ? (i == 0 ? "Jetzt" : Fmt.hm.string(from: p.time)) : nil,
                            top: nil, detail: Fmt.hm.string(from: p.time))
        }
        return chartCard("NÄCHSTE 2 STUNDEN", unit: "mm/h", empty: pts.isEmpty ? "Radar nicht erreichbar" : nil) {
            ModernBars(items: items, height: 120, unit: "mm/h", minTop: 0.5)
        }
    }

    private var dayCard: some View {
        let now = Date()
        let start = Fmt.calendar.dateInterval(of: .hour, for: now)?.start ?? now
        let hs = store.hours.filter { $0.time >= start && $0.time < start.addingTimeInterval(24 * 3600) }
        let items = hs.enumerated().map { i, h in
            ModernBars.Item(id: i, value: h.precip, prob: h.prob,
                            label: i % 4 == 0 ? (i == 0 ? "Jetzt" : Fmt.h.string(from: h.time) + " Uhr") : nil,
                            top: nil, detail: Fmt.h.string(from: h.time) + " Uhr")
        }
        let sum = hs.map(\.precip).reduce(0, +)
        return chartCard("NÄCHSTE 24 STUNDEN", unit: "Summe \(Fmt.num(sum, 1)) mm", empty: hs.isEmpty ? "Keine Daten" : nil) {
            ModernBars(items: items, height: 120, unit: "mm", minTop: 0.5)
        }
    }

    private var tenDayCard: some View {
        let days = Array(store.days.prefix(10))
        let items = days.enumerated().map { i, d in
            let sum = d.hours.map(\.precip).reduce(0, +)
            let prob = d.hours.compactMap(\.prob).max()
            return ModernBars.Item(id: i, value: sum, prob: prob,
                                   label: Fmt.calendar.isDateInToday(d.date) ? "Heute" : Fmt.weekday.string(from: d.date),
                                   top: sum >= 0.05 ? Fmt.num(sum, sum >= 10 ? 0 : 1) : "–",
                                   detail: Fmt.calendar.isDateInToday(d.date) ? "Heute" : Fmt.weekday.string(from: d.date))
        }
        return chartCard("10 TAGE", unit: "mm am Tag", empty: days.isEmpty ? "Keine Daten" : nil) {
            ModernBars(items: items, height: 130, unit: "mm", minTop: 2, spacing: 8, colorScale: 0.25)
        }
    }

    private var radarCard: some View {
        let m = store.rainMosaic
        let last = m?.frames.last
        return Button(action: openMap) {
            ZStack(alignment: .bottomLeading) {
                RadarMap(center: store.coordinate, span: 1.6,
                         showClouds: false, stations: [],
                         mosaicRect: m?.rect, detailRect: m?.detailRect,
                         rainLayers: (m != nil && last != nil) ? [m!.layer(last!)] : [],
                         rainOffsets: [miniOffset(m, last)],
                         local: store.localRadar.min { abs($0.time.timeIntervalSinceNow) < abs($1.time.timeIntervalSinceNow) }, interactive: false)
                    .allowsHitTesting(false)
                HStack(spacing: 6) {
                    Image(systemName: "map.fill")
                    Text("Radar öffnen")
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 36)
                .background(Capsule().fill(.ultraThinMaterial))
                .padding(12)
            }
            .frame(height: 230)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Radar öffnen")
    }

    private func miniOffset(_ m: RainMosaic?, _ last: RainMosaicFrame?) -> (x: Double, y: Double) {
        guard let m, let last else { return (0, 0) }
        return m.offset(minutes: max(0, Date().timeIntervalSince(last.time) / 60), at: store.coordinate)
    }

    private func chartCard<C: View>(_ title: String, unit: String, empty: String?, @ViewBuilder _ content: () -> C) -> some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(title, systemImage: "clock").font(.system(size: 13, weight: .semibold)).tracking(0.6)
                    Spacer()
                    Text(unit).font(.system(size: 13)).foregroundStyle(Theme.dim)
                }
                .foregroundStyle(Theme.text2)
                if let empty {
                    Text(empty).font(.system(size: 14)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    content()
                }
            }
        }
    }
}

/// Moderne Regen-Balken: abgerundete Säulen auf einer dezenten Spur, Höhe = Menge,
/// Farbe nach Stärke (wie die Radar-Skala), blasser bei kleiner Wahrscheinlichkeit. Antippen zeigt den Wert.
struct ModernBars: View {
    struct Item: Identifiable {
        let id: Int
        let value: Double
        let prob: Double?
        let label: String?
        let top: String?
        let detail: String
    }

    let items: [Item]
    var height: CGFloat = 120
    var unit = "mm"
    var minTop = 0.5
    var spacing: CGFloat = 3
    /// Tagessummen sind größer als Stundenwerte – für die Farbe herunterrechnen
    var colorScale = 1.0
    @State private var selected: Int?

    static func color(_ mmh: Double) -> Color {
        switch mmh {
        case ..<0.5: Color(hex: 0x8CD2F5)
        case ..<2: Color(hex: 0x3FA4F0)
        case ..<5: Color(hex: 0x1F5FD6)
        case ..<10: Color(hex: 0xFFC83C)
        case ..<25: Color(hex: 0xE63228)
        default: Color(hex: 0xF03CC8)
        }
    }

    private var top: Double { max(minTop, (items.map(\.value).max() ?? 0) * 1.1) }

    var body: some View {
        VStack(spacing: 6) {
            bubble.frame(height: 30)
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(items) { it in
                    VStack(spacing: 5) {
                        if items.contains(where: { $0.top != nil }) {
                            Text(it.top ?? "").font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(it.value >= Rain.limit ? .white : Theme.dim)
                                .lineLimit(1).minimumScaleFactor(0.6)
                        }
                        bar(it)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { selected = selected == it.id ? nil : it.id } }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(it.detail)
                    .accessibilityValue(it.value >= 0.05 ? "\(Fmt.num(it.value, 1)) \(unit)" : "trocken")
                }
            }
            // Beschriftung unter den Säulen – frei positioniert, damit sie nicht in schmale Spalten gequetscht wird
            GeometryReader { g in
                axisLabels(width: g.size.width)
            }
            .frame(height: 16)
        }
    }

    private func axisLabels(width: CGFloat) -> some View {
        let gaps: CGFloat = spacing * CGFloat(max(0, items.count - 1))
        let column: CGFloat = (width - gaps) / CGFloat(max(1, items.count))
        let labels: [Item] = items.filter { $0.label != nil }
        return ForEach(labels) { item in
            let center: CGFloat = CGFloat(item.id) * (column + spacing) + column / 2
            let x: CGFloat = min(max(center, 18), width - 18)
            let weight: Font.Weight = item.id == 0 ? .semibold : .regular
            let color: Color = item.id == 0 ? Theme.accent : Theme.text2
            Text(item.label ?? "")
                .font(.system(size: 12, weight: weight))
                .foregroundStyle(color)
                .fixedSize()
                .position(x: x, y: 8)
        }
    }

    private func bar(_ it: Item) -> some View {
        let f = it.value >= 0.02 ? max(0.05, min(1, it.value / top)) : 0
        let c = ModernBars.color(it.value * colorScale)
        let sel = selected == it.id
        return ZStack(alignment: .bottom) {
            Capsule().fill(Color.white.opacity(sel ? 0.16 : 0.07))
            if f > 0 {
                Capsule()
                    .fill(LinearGradient(colors: [c, c.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                    .frame(height: max(6, height * f))
                    .opacity(it.prob.map { 0.4 + 0.6 * min(1, $0 / 100) } ?? 1)
                    .shadow(color: c.opacity(0.45), radius: sel ? 6 : 3, y: 0)
            }
        }
        .frame(height: height)
    }

    @ViewBuilder private var bubble: some View {
        if let s = selected, let it = items.first(where: { $0.id == s }) {
            HStack(spacing: 6) {
                Text(it.detail).foregroundStyle(Theme.text2)
                Text(it.value >= 0.05 ? "\(Fmt.num(it.value, it.value < 10 ? 1 : 0)) \(unit)" : "trocken").fontWeight(.semibold)
                if let p = it.prob { Text("· \(Int(p.rounded())) %").foregroundStyle(Theme.text2) }
            }
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 10).frame(height: 28)
            .background(Capsule().fill(Color.black.opacity(0.35)))
            .frame(maxWidth: .infinity)
        } else {
            Text("Antippen für Werte").font(.system(size: 12)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}
