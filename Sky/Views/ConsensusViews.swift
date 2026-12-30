import SwiftUI
import Charts

// MARK: - Bausteine

/// Senkrechte Ampel (rot oben, grün unten)
struct TrafficLight: View {
    let level: Int
    var body: some View {
        VStack(spacing: 6) {
            ForEach([2, 1, 0], id: \.self) { i in
                Circle()
                    .fill(i == level ? Ampel.colors[i] : Ampel.colors[i].opacity(0.16))
                    .frame(width: 18, height: 18)
                    .shadow(color: i == level ? Ampel.colors[i].opacity(0.8) : .clear, radius: 6)
            }
        }
        .padding(.vertical, 8).padding(.horizontal, 7)
        .background(Capsule().fill(Color.black.opacity(0.3)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(["Ampel grün", "Ampel gelb", "Ampel rot"][min(2, max(0, level))])
    }
}

/// Ein Balken je Stunde, Farbe = Einigkeit
struct AgreementStrip: View {
    let hours: [HourAgreement]
    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(hours) { h in
                    RoundedRectangle(cornerRadius: 2).fill(Ampel.colors[h.level]).frame(height: 16)
                }
            }
            HStack {
                Text("jetzt")
                Spacer()
                if hours.count > 12 { Text(Fmt.h.string(from: hours[hours.count / 2].time) + " Uhr") }
                Spacer()
                if let l = hours.last { Text(Fmt.h.string(from: l.time.addingTimeInterval(3600)) + " Uhr") }
            }
            .font(.system(size: 11)).foregroundStyle(Theme.dim)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Einigkeit je Stunde: \(hours.filter { $0.level == 0 }.count) grün, \(hours.filter { $0.level == 1 }.count) gelb, \(hours.filter { $0.level == 2 }.count) rot")
    }
}

struct ProviderLegend: View {
    let providers: [ProviderSeries]
    var body: some View {
        FlowRow(spacing: 12) {
            ForEach(providers) { p in
                HStack(spacing: 5) {
                    Capsule().fill(Color(hex: p.color)).frame(width: 12, height: 3)
                    Text(p.name).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1).fixedSize()
                }
            }
        }
    }
}

/// Einfacher Umbruch für die Legende
struct FlowRow: SwiftUI.Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { x = 0; y += rowH + 4; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + 4; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}

/// Temperaturkurven aller Anbieter mit Spanne
struct TempCompareChart: View {
    let consensus: Consensus
    let range: ClosedRange<Date>
    var axis = true

    var body: some View {
        let names = consensus.providers.map(\.name)
        let colors = consensus.providers.map { Color(hex: $0.color) }
        Chart {
            ForEach(consensus.hours.filter { range.contains($0.time) }) { h in
                AreaMark(x: .value("Zeit", h.time), yStart: .value("min", h.tMin), yEnd: .value("max", h.tMax))
                    .foregroundStyle(Color.white.opacity(0.12))
            }
            ForEach(consensus.providers) { p in
                ForEach(p.hours.filter { range.contains($0.time) }) { h in
                    LineMark(x: .value("Zeit", h.time), y: .value("°C", h.temp), series: .value("Anbieter", p.name))
                        .foregroundStyle(by: .value("Anbieter", p.name))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .interpolationMethod(.catmullRom)
                }
            }
        }
        .chartForegroundStyleScale(domain: names, range: colors)
        .chartLegend(.hidden)
        .chartXAxis(axis ? .automatic : .hidden)
        .chartYAxis {
            AxisMarks(position: .leading) { v in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.12))
                if axis { AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d))°").foregroundStyle(Theme.dim) } } }
            }
        }
        .accessibilityLabel("Temperaturkurven der Anbieter")
    }
}

// MARK: - Karte auf dem Startbildschirm

struct ConsensusCard: View {
    @EnvironmentObject var store: WeatherStore
    @State private var showSheet = false

    var body: some View {
        Button { showSheet = true } label: {
            Card(padding: 14) {
                if let c = store.consensus {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 14) {
                            TrafficLight(level: c.level)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("ANBIETER-AMPEL").font(.system(size: 11, weight: .semibold)).tracking(1.2).foregroundStyle(Theme.accent)
                                Text(c.headline).font(.system(size: 21, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                                Text(c.summary).font(.system(size: 14)).foregroundStyle(Theme.text2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        AgreementStrip(hours: Array(c.hours.prefix(24)))
                        let now = Date()
                        TempCompareChart(consensus: c, range: now.addingTimeInterval(-1800)...now.addingTimeInterval(24 * 3600), axis: false)
                            .frame(height: 70)
                        HStack(alignment: .top) {
                            ProviderLegend(providers: c.providers)
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim)
                        }
                    }
                    .foregroundStyle(.white)
                } else {
                    HStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text("Anbieter werden verglichen …").font(.system(size: 14)).foregroundStyle(Theme.text2)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showSheet) {
            ConsensusSheet().environmentObject(store).presentationDetents([.large])
        }
    }
}

// MARK: - Details mit Vergleichsgraphen

struct ConsensusSheet: View {
    @EnvironmentObject var store: WeatherStore
    @Environment(\.dismiss) private var dismiss
    @State private var span = 0   // 0 = 48 h, 1 = 5 Tage

    var body: some View {
        NavigationStack {
            ScrollView {
                if let c = store.consensus {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Zeitraum", selection: $span) {
                            Text("48 h").tag(0)
                            Text("5 Tage").tag(1)
                        }
                        .pickerStyle(.segmented)
                        ProviderLegend(providers: c.providers)
                        tempCard(c)
                        rainCard(c)
                        tableCard(c)
                        rulesCard
                        skillCard(c)
                        Text("Daten: DWD (Bright Sky), ICON-D2, MeteoSchweiz, Météo-France, KNMI und ECMWF über Open-Meteo – alle frei, ohne Konto.")
                            .font(.system(size: 11)).foregroundStyle(Theme.muted)
                    }
                    .padding(14)
                    .foregroundStyle(.white)
                }
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("Anbieter-Ampel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .toolbarBackground(Theme.bg, for: .navigationBar)
        }
    }

    private var range: ClosedRange<Date> {
        let now = Date()
        return now.addingTimeInterval(-1800)...now.addingTimeInterval(span == 0 ? 48 * 3600 : 5 * 86400)
    }

    private func tempCard(_ c: Consensus) -> some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Temperatur").font(.system(size: 16, weight: .bold))
                    Spacer()
                    Text("Fläche = Spanne").font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                TempCompareChart(consensus: c, range: range).frame(height: 180)
                AgreementStrip(hours: c.hours.filter { range.contains($0.time) })
            }
        }
    }

    private func rainCard(_ c: Consensus) -> some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(span == 0 ? "Regen je Stunde" : "Regen je Tag").font(.system(size: 16, weight: .bold))
                    Spacer()
                    Text(span == 0 ? "nächste 24 h" : "Tagessumme").font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                if span == 0 {
                    let now = Fmt.calendar.dateInterval(of: .hour, for: Date())?.start ?? Date()
                    let end = now.addingTimeInterval(24 * 3600)
                    let top = max(1, c.providers.flatMap { $0.hours.filter { $0.time >= now && $0.time < end }.map(\.precip) }.max() ?? 1)
                    ForEach(c.providers) { p in
                        let hs = p.hours.filter { $0.time >= now && $0.time < end }
                        HStack(spacing: 8) {
                            Text(p.name).font(.system(size: 12)).foregroundStyle(Theme.text2).frame(width: 92, alignment: .leading).lineLimit(1)
                            if hs.isEmpty {
                                Text("keine Daten").font(.system(size: 12)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Chart(hs) { h in
                                    BarMark(x: .value("Zeit", h.time, unit: .hour), y: .value("mm", h.precip))
                                        .foregroundStyle(Color(hex: p.color))
                                }
                                .chartXScale(domain: now...end)
                                .chartYScale(domain: 0...top)
                                .chartXAxis(.hidden).chartYAxis(.hidden)
                                .frame(height: 24)
                            }
                            Text(Fmt.num(hs.map(\.precip).reduce(0, +), 1) + " mm").font(.system(size: 12)).frame(width: 48, alignment: .trailing)
                        }
                    }
                } else {
                    let days = c.days.prefix(5)
                    Chart {
                        ForEach(Array(days)) { d in
                            ForEach(c.providers) { p in
                                if let v = d.sums[p.id] {
                                    BarMark(x: .value("Tag", Fmt.weekday.string(from: d.date)), y: .value("mm", v))
                                        .foregroundStyle(by: .value("Anbieter", p.name))
                                        .position(by: .value("Anbieter", p.name))
                                }
                            }
                        }
                    }
                    .chartForegroundStyleScale(domain: c.providers.map(\.name), range: c.providers.map { Color(hex: $0.color) })
                    .chartLegend(.hidden)
                    .chartYAxis { AxisMarks(position: .leading) { v in
                        AxisGridLine().foregroundStyle(Color.white.opacity(0.12))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.num(d, 0)).foregroundStyle(Theme.dim) } }
                    } }
                    .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Theme.dim) } }
                    .frame(height: 160)
                }
            }
        }
    }

    private func tableCard(_ c: Consensus) -> some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tagessummen Regen (mm)").font(.system(size: 16, weight: .bold))
                Grid(horizontalSpacing: 4, verticalSpacing: 6) {
                    GridRow {
                        Text("").gridColumnAlignment(.leading)
                        ForEach(c.providers) { p in
                            Text(short(p)).font(.system(size: 11)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        Text("")
                    }
                    ForEach(c.days.prefix(7)) { d in
                        GridRow {
                            Text(Fmt.calendar.isDateInToday(d.date) ? "Heute" : Fmt.weekday.string(from: d.date))
                                .font(.system(size: 14, weight: .semibold)).frame(width: 46, alignment: .leading)
                            ForEach(c.providers) { p in
                                Text(d.sums[p.id].map { Fmt.num($0, 1) } ?? "–").font(.system(size: 14).monospacedDigit())
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            Circle().fill(Ampel.colors[d.level]).frame(width: 11, height: 11)
                        }
                    }
                }
                Text("– = dieser Anbieter rechnet nicht so weit (ICON-D2 und Météo-France hochauflösend 2 Tage, MeteoSchweiz 5 Tage).")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func short(_ p: ProviderSeries) -> String {
        ["dwd": "DWD", "icon": "ICON", "ch": "Schweiz", "fr": "Frankr.", "ec": "ECMWF"][p.id] ?? p.name
    }

    private var rulesCard: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("SO ENTSTEHT DIE FARBE").font(.system(size: 11, weight: .semibold)).tracking(1.2).foregroundStyle(Theme.accent)
                rule(0, "Grün:", "alle sagen dasselbe – Regen ja oder nein gleich, Temperatur höchstens 2° auseinander.")
                rule(1, "Gelb:", "die Mehrheit ist sich einig, die Temperatur höchstens 4° auseinander.")
                rule(2, "Rot:", "die Anbieter widersprechen sich – lieber kurzfristig nachsehen.")
                Text("Wer bei dir öfter richtig liegt, zählt bei der Mehrheit stärker.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
        }
    }

    private func rule(_ level: Int, _ k: String, _ t: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(Ampel.colors[level]).frame(width: 12, height: 12).padding(.top, 3)
            (Text(k).bold() + Text(" " + t)).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func skillCard(_ c: Consensus) -> some View {
        let rates = ProviderSkill.rates()
        return Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("TREFFER BEI DIR · 30 TAGE").font(.system(size: 11, weight: .semibold)).tracking(1.2).foregroundStyle(Theme.text2)
                    Spacer()
                }
                ForEach(c.providers) { p in
                    HStack(spacing: 8) {
                        Text(p.name).font(.system(size: 13)).frame(width: 100, alignment: .leading).lineLimit(1)
                        if let r = rates[p.id] {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.14))
                                    Capsule().fill(Theme.accent).frame(width: g.size.width * r)
                                }
                            }
                            .frame(height: 7)
                            Text("\(Int((r * 100).rounded())) %").font(.system(size: 13).monospacedDigit()).frame(width: 44, alignment: .trailing)
                        } else {
                            Text("wird noch gesammelt").font(.system(size: 12)).foregroundStyle(Theme.muted)
                            Spacer()
                        }
                    }
                }
                Text("Regen ja/nein, 6–24 h vorher vorhergesagt, gegen die DWD-Messung. Bleibt nur auf deinem iPhone.")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
