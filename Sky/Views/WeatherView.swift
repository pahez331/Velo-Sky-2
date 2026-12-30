import SwiftUI

struct WeatherView: View {
    @EnvironmentObject var store: WeatherStore
    var openMap: () -> Void
    var openWarnings: () -> Void
    @AppStorage("wxParam") private var paramRaw = WxParam.temp.rawValue
    @AppStorage("matrixNumbers") private var numbers = true
    @AppStorage("probThreshold") private var threshold = 20
    @State private var step = 1
    @State private var showLegend = false
    @State private var showInfo = false
    @State private var showKI = false
    @State private var showThreshold = false
    @State private var showLayout = false
    @AppStorage("homeOrder") private var homeOrder = ""
    @AppStorage("homeHidden") private var homeHidden = ""

    private var param: WxParam { WxParam(rawValue: paramRaw) ?? .temp }

    var body: some View {
        ScrollView {
            VStack(spacing: Layout.gap) {
                header
                if let err = store.errorText, store.hours.isEmpty {
                    Card { Text(err).font(.system(size: 16)).foregroundStyle(.white) }
                } else if store.hours.isEmpty {
                    ProgressView().tint(.white).padding(.top, 80)
                } else {
                    statusLine
                    ForEach(HomeLayout.visible(order: homeOrder, hidden: homeHidden)) { sec in
                        section(sec)
                    }
                    Button { showLayout = true } label: {
                        Label("Startbildschirm anpassen", systemImage: "square.grid.3x1.below.line.grid.1x2")
                            .font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 16).frame(height: 38)
                            .background(Capsule().fill(Color.white.opacity(0.1)))
                    }
                    .foregroundStyle(.white)
                    .padding(.top, 4)
                    Text("Daten: Deutscher Wetterdienst · ab Tag 11: ECMWF · Vergleich: ICON-D2, MeteoSchweiz, Météo-France")
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
            }
            .padding(.horizontal, Layout.margin)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .refreshable { await store.refresh() }
        .sheet(isPresented: $showInfo) { InfoSheet().environmentObject(store).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showKI) { KISheet().environmentObject(store).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showThreshold) { ThresholdSheet().environmentObject(store).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showLayout) { HomeLayoutEditor().presentationDetents([.medium, .large]) }
    }

    @ViewBuilder private func section(_ s: HomeSection) -> some View {
        switch s {
        case .tiles: tiles
        case .nowcast: nowcastCard.padding(.top, 6)
        case .consensus: ConsensusCard()
        case .commute: if let c = store.commute { commuteCard(c) }
        case .ki: kiCard
        case .hourly: hourlyCard
        case .matrix: VStack(spacing: Layout.gap) { picker; matrixCard }
        case .legend: legendCard
        }
    }

    // MARK: Kopfzeile

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: store.selectedPlace.isEmpty ? "location.fill" : "sun.max").font(.system(size: 20, weight: .medium))
            Menu {
                Button { Task { await store.select("") } } label: {
                    Label("Aktueller Standort", systemImage: store.selectedPlace.isEmpty ? "checkmark" : "location")
                }
                ForEach(store.places) { p in
                    Button { Task { await store.select(p.id.uuidString) } } label: {
                        Label(p.name, systemImage: store.selectedPlace == p.id.uuidString ? "checkmark" : "mappin")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(store.placeName).font(.system(size: 21)).lineLimit(1).minimumScaleFactor(0.6)
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold))
                }
            }
            .accessibilityLabel("Ort wählen, aktuell \(store.placeName)")
            Spacer(minLength: 4)
            if store.loading { ProgressView().tint(.white).scaleEffect(0.8) }
            Button { showInfo = true } label: { Image(systemName: "info.circle").font(.system(size: 21)) }
                .accessibilityLabel("Datenquelle")
            Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.right.circle").font(.system(size: 21)) }
                .accessibilityLabel("Aktualisieren")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).frame(height: 42)
        .background(Capsule().fill(Theme.pill))
        .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 1))
        .padding(.top, 2)
    }

    // MARK: Status (offline, fehlende Quellen)

    @ViewBuilder private var statusLine: some View {
        let old = store.dataTime.map { Date().timeIntervalSince($0) > 20 * 60 } ?? false
        if store.offline || old || !store.issues.isEmpty || store.viaFallback {
            HStack(spacing: 6) {
                Image(systemName: store.offline ? "wifi.slash" : "exclamationmark.circle").font(.system(size: 13))
                Text(statusText).font(.system(size: 13)).lineLimit(2).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 4)
        }
    }

    private var statusText: String {
        var parts: [String] = []
        if let t = store.dataTime, store.offline || Date().timeIntervalSince(t) > 20 * 60 {
            parts.append("Stand \(Fmt.hm.string(from: t))" + (store.offline ? " (offline)" : ""))
        }
        if store.viaFallback { parts.append("Vorhersage direkt vom DWD") }
        let miss = store.issues.filter { !(store.offline && $0 == "Vorhersage") }
        if !miss.isEmpty { parts.append("Nicht erreichbar: " + miss.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Pendeln

    private func commuteCard(_ c: Commute) -> some View {
        let v = Commute.verdict(start: store.commuteStart, end: store.commuteEnd)
        return Card(padding: 14) {
            HStack(spacing: 12) {
                Image(systemName: "car.fill").font(.system(size: 22))
                    .foregroundStyle(v.warn ? Theme.warn : Theme.mint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(c.title) · \(Fmt.calendar.isDateInToday(c.departure) ? "" : "morgen ")\(Fmt.hm.string(from: c.departure))")
                        .font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    Text("\(c.from.name) → \(c.to.name): \(v.text)")
                        .font(.system(size: 14)).foregroundStyle(v.warn ? Theme.accent : Theme.text2)
                        .lineLimit(2).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Kacheln

    private var tiles: some View {
        HStack(alignment: .top, spacing: Layout.gap) {
            VStack(spacing: Layout.gap) {
                HStack(spacing: Layout.gap) {
                    TempTile(now: store.current?.temp ?? store.hours.first?.temp ?? 0,
                             low: store.today?.tMin ?? 0, high: store.today?.tMax ?? 0)
                    ConditionTile(text: WxIcon.text(store.nowState.icon, condition: store.nowState.condition))
                }
                HStack(spacing: Layout.gap) {
                    WindTile(dir: store.current?.windDir ?? 0, gust: max(store.current?.gust ?? 0, store.today?.gustMax ?? 0))
                    PressureTile(value: store.current?.pressure ?? store.hours.last(where: { $0.time <= Date() })?.pressure,
                                 trend: store.pressureTrend)
                }
            }
            MiniMapTile(openMap: openMap, openWarnings: openWarnings)
        }
    }

    // MARK: Kurzfrist (Radar)

    private var nowcastCard: some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    nowcastText.font(.system(size: 17)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(action: openMap) { Image(systemName: "info.circle").font(.system(size: 18)) }
                        .foregroundStyle(.white).accessibilityLabel("Zum Radar")
                }
                NowcastChart(points: store.nowcast).frame(height: 104)
            }
        }
    }

    private var nowcastText: Text {
        let parts = store.analysis?.nowcastLine ?? [.init(text: "Radar wird geladen …", highlight: false)]
        var n = 0
        return parts.reduce(Text("")) { acc, p in
            guard p.highlight else { return acc + Text(p.text).foregroundColor(.white) }
            n += 1
            return acc + Text(p.text).foregroundColor(n == 1 ? Theme.accent : Theme.warn).fontWeight(.semibold)
        }
    }

    // MARK: KI

    private var kiCard: some View {
        Button { showKI = true } label: {
            Card(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("KI-Einschätzung", systemImage: "sparkles").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.mint).lineLimit(1)
                        Spacer(minLength: 4)
                        if let a = store.analysis { Ampel(confidence: a.confidence, compact: true) }
                    }
                    Text(store.analysis?.summary ?? "Analyse läuft …").font(.system(size: 15))
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: Stündlich

    private var hourlyCard: some View {
        let start = Fmt.calendar.dateInterval(of: .hour, for: Date())?.start ?? Date()
        let base = (store.hours + store.trendHours).filter { $0.time >= start }
        let items = Array(ParamStyle.aggregate(base, step: step).prefix(step == 12 ? 20 : 30))
        return Card(padding: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Stündlich").font(.system(size: 24, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                    UnitPill(text: param.unit)
                    Spacer(minLength: 4)
                    Segments(items: [(1, "1h"), (3, "3h"), (12, "12h")], selection: $step)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.offset) { i, h in
                            VStack(spacing: 8) {
                                Text(i == 0 ? "jetzt" : label(h.time))
                                    .font(.system(size: 15, weight: i == 0 ? .semibold : .regular))
                                    .foregroundStyle(i == 0 ? Theme.accent : Theme.text2)
                                    .lineLimit(1).minimumScaleFactor(0.6)
                                Image(systemName: WxIcon.symbol(h.icon, condition: h.condition))
                                    .symbolRenderingMode(.multicolor).font(.system(size: 26)).frame(height: 34)
                                Text(param == .temp ? "\(Int(h.temp.rounded()))" : ParamStyle.text(param, h))
                                    .font(.system(size: 22)).lineLimit(1).minimumScaleFactor(0.5)
                                Capsule().fill(ParamStyle.barColor(param, h, threshold: threshold))
                                    .frame(width: 46, height: 5)
                            }
                            .frame(width: 57)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 14).fill(i == 0 ? Color.white.opacity(0.1) : .clear))
                        }
                    }
                }
            }
            .foregroundStyle(.white)
        }
    }

    private func label(_ t: Date) -> String {
        step == 12 ? Fmt.weekday.string(from: t) + " " + Fmt.h.string(from: t) : Fmt.hm.string(from: t)
    }

    // MARK: Parameterwahl

    private var picker: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(WxParam.allCases) { p in
                    Button { paramRaw = p.rawValue } label: {
                        Image(systemName: p.icon).font(.system(size: 18))
                            .frame(width: 36, height: 34)
                            .background(Capsule().fill(param == p ? Color.white.opacity(0.25) : .clear))
                    }
                    .accessibilityLabel(p.title)
                }
            }
            .padding(3)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            Rectangle().fill(Color.white.opacity(0.25)).frame(width: 1, height: 26)
            Button { showThreshold = true } label: { Image(systemName: "slider.horizontal.3").font(.system(size: 20)) }
                .accessibilityLabel("Regenschwelle")
        }
        .foregroundStyle(.white)
        .padding(.vertical, 4)
    }

    // MARK: Matrix

    private var matrixCard: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Matrixvorhersage").font(.system(size: 19, weight: .bold)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button { numbers.toggle() } label: {
                        HStack(spacing: 8) {
                            Text("123").font(.system(size: 19))
                            Image(systemName: "ruler").font(.system(size: 15))
                        }
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(Capsule().fill(Color.white.opacity(numbers ? 0.18 : 0.08)))
                    }
                    .accessibilityLabel(numbers ? "Zahlen ausblenden" : "Zahlen einblenden")
                }
                MatrixGrid(days: Array(store.days.prefix(14)), param: param, numbers: numbers, threshold: threshold,
                           cell: Layout.cell, dayConfidence: store.dayConfidence)
                    .frame(maxWidth: .infinity)
            }
            .foregroundStyle(.white)
        }
    }

    private var legendCard: some View {
        Button { withAnimation(.easeInOut(duration: 0.2)) { showLegend.toggle() } } label: {
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(param.title).font(.system(size: 21, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                        Image(systemName: showLegend ? "chevron.up" : "chevron.down").font(.system(size: 15, weight: .semibold))
                        Spacer(minLength: 0)
                    }
                    if showLegend {
                        Text(param.legend(threshold: threshold)).font(.system(size: 14)).foregroundStyle(Theme.text2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Punkt rechts: Verlässlichkeit des Tages. Blassere Zeilen: Trend nach ECMWF.")
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                }
                .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Kurzfrist-Diagramm (wie Vorlage: gestrichelte „Leicht“-Linie, Jetzt-Strich, Stundenmarken)

struct NowcastChart: View {
    let points: [NowcastPoint]

    var body: some View {
        GeometryReader { g in
            let left: CGFloat = 42
            let w = g.size.width - left, h = g.size.height - 26
            let now = Date()
            let t0 = points.first?.time ?? now.addingTimeInterval(-3600)
            let t1 = points.last?.time ?? now.addingTimeInterval(7200)
            let span = max(1, t1.timeIntervalSince(t0))
            let x: (Date) -> CGFloat = { left + CGFloat($0.timeIntervalSince(t0) / span) * w }
            let yv: (Double) -> CGFloat = { CGFloat(min(1, sqrt($0 / 4))) * h }   // Wurzelskala: Niesel sichtbar
            let barW = max(2, w / CGFloat(max(1, points.count)) - 2)
            ZStack(alignment: .topLeading) {
                Text("Leicht").font(.system(size: 12)).foregroundStyle(Theme.dim).fixedSize()
                    .position(x: 18, y: h - yv(2.5))
                Path { p in p.move(to: CGPoint(x: left, y: h - yv(2.5))); p.addLine(to: CGPoint(x: left + w, y: h - yv(2.5))) }
                    .stroke(Theme.dim, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                ForEach(points) { p in
                    if p.mmPerHour >= Rain.limit {
                        let bh = max(3, yv(p.mmPerHour))
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(p.time <= now ? Theme.rainPast : Theme.rain)
                            .frame(width: barW, height: bh)
                            .position(x: x(p.time), y: h - bh / 2)
                    }
                }
                Path { p in p.move(to: CGPoint(x: left, y: h)); p.addLine(to: CGPoint(x: left + w, y: h)) }
                    .stroke(Theme.dim.opacity(0.7), lineWidth: 1)
                Rectangle().fill(Theme.accent).frame(width: 2, height: h + 4).position(x: x(now), y: h / 2 - 2)
                ForEach(hourMarks(t0, t1), id: \.self) { t in
                    Path { p in p.move(to: CGPoint(x: x(t), y: h)); p.addLine(to: CGPoint(x: x(t), y: h + 20)) }
                        .stroke(Theme.dim.opacity(0.7), lineWidth: 1)
                    Text("\(Fmt.h.string(from: t)) Uhr").font(.system(size: 13)).foregroundStyle(Theme.text2)
                        .lineLimit(1).fixedSize()
                        .position(x: min(x(t) + 26, left + w - 22), y: h + 12)
                }
            }
        }
    }

    private func hourMarks(_ a: Date, _ b: Date) -> [Date] {
        var out: [Date] = []
        guard var t = Fmt.calendar.dateInterval(of: .hour, for: a)?.end else { return out }
        while t < b.addingTimeInterval(-20 * 60) { out.append(t); t = t.addingTimeInterval(3600) }
        return out
    }
}
