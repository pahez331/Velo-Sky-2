import SwiftUI

/// Matrixvorhersage wie in der Vorlage: Zeilen = Tage, Spalten = Stunden 0–23,
/// quadratische Zellen mit feinen dunklen Linien, Stundenachse oben und unten.
struct MatrixGrid: View {
    let days: [DayPoint]
    let param: WxParam
    let numbers: Bool
    let threshold: Int
    /// Kantenlänge einer Zelle (Vorlage: ca. 12,8 pt)
    var cell: CGFloat = 12.8
    var showAxis = true
    var bottomAxis = true
    var dayConfidence: [Int] = []

    private let cal = Fmt.calendar
    private var labelFont: CGFloat { max(8, cell * 0.78) }
    private var dayW: CGFloat { cell * 1.75 }
    private var wdW: CGFloat { cell * 1.3 }

    var body: some View {
        let nowHour = cal.component(.hour, from: Date())
        VStack(alignment: .leading, spacing: 3) {
            if showAxis { axis(nowHour: nowHour) }
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    ForEach(days) { d in
                        let today = cal.isDateInToday(d.date), we = cal.isDateInWeekend(d.date)
                        Text("\(cal.component(.day, from: d.date))")
                            .font(.system(size: labelFont, weight: we || today ? .bold : .regular))
                            .foregroundStyle(today ? Theme.accent : (we ? Color.white : Theme.dim))
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(width: dayW, height: cell, alignment: .leading)
                    }
                }
                VStack(spacing: 0) {
                    ForEach(days) { d in row(d) }
                }
                .clipShape(RoundedRectangle(cornerRadius: cell * 0.6, style: .continuous))
                VStack(spacing: 0) {
                    ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                        let today = cal.isDateInToday(d.date), we = cal.isDateInWeekend(d.date)
                        Text(String(Fmt.weekday.string(from: d.date).prefix(1)))
                            .font(.system(size: labelFont, weight: we || today ? .bold : .regular))
                            .foregroundStyle(today ? Theme.accent : (we ? Color.white : Theme.dim))
                            .frame(width: wdW, height: cell)
                            .overlay(alignment: .trailing) {
                                if i < dayConfidence.count {
                                    Circle().fill(Ampel.colors[dayConfidence[i] >= 75 ? 0 : (dayConfidence[i] >= 50 ? 1 : 2)])
                                        .frame(width: 3.5, height: 3.5)
                                }
                            }
                    }
                }
            }
            if showAxis && bottomAxis { axis(nowHour: nil) }
        }
        .fixedSize()
    }

    private func row(_ d: DayPoint) -> some View {
        let lookup = Dictionary(d.hours.map { (cal.component(.hour, from: $0.time), $0) }, uniquingKeysWith: { a, _ in a })
        let today = cal.isDateInToday(d.date)
        let nowHour = cal.component(.hour, from: Date())
        return HStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hr in
                cellView(lookup[hr], isNow: today && hr == nowHour)
            }
        }
        .opacity(d.source == .ecmwf ? 0.8 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary(d))
    }

    /// Vorlesetext für VoiceOver: ganzer Tag in einem Satz
    private func summary(_ d: DayPoint) -> String {
        var s = "\(Fmt.weekdayLong.string(from: d.date)) \(Fmt.dayMonth.string(from: d.date)): "
        s += "\(Int(d.tMin.rounded())) bis \(Int(d.tMax.rounded())) Grad"
        if d.probMax > 0 { s += ", Regenrisiko bis \(Int(d.probMax)) Prozent" }
        if d.precip >= 0.1 { s += ", \(Fmt.num(d.precip)) Millimeter" }
        if d.sunHours >= 0.5 { s += ", \(Fmt.num(d.sunHours)) Sonnenstunden" }
        return s
    }

    private func axis(nowHour: Int?) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: dayW, height: 1)
            ZStack(alignment: .leading) {
                Color.clear.frame(width: cell * 24, height: labelFont + 2)
                ForEach([0, 3, 6, 9, 12, 15, 18, 21], id: \.self) { h in
                    Text("\(h)")
                        .font(.system(size: labelFont))
                        .foregroundStyle(nowHour.map { $0 / 3 * 3 == h } == true ? Theme.accent : Theme.dim)
                        .fixedSize()
                        .frame(width: cell * 2, alignment: .center)
                        .offset(x: cell * CGFloat(h) - cell * 0.5)
                }
            }
        }
    }

    @ViewBuilder
    private func cellView(_ h: HourPoint?, isNow: Bool) -> some View {
        if let h {
            ZStack {
                Rectangle().fill(ParamStyle.color(param, h, threshold: threshold))
                if numbers {
                    Text(ParamStyle.text(param, h))
                        .font(.system(size: cell * 0.66, weight: .regular))
                        .foregroundStyle(ParamStyle.textColor(param, h, threshold: threshold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .padding(.horizontal, 0.5)
                }
            }
            .frame(width: cell, height: cell)
            .overlay(Rectangle().stroke(Color(hex: 0x1C3349), lineWidth: 0.6))
            .overlay(Rectangle().inset(by: 0.8).stroke(isNow ? Color(hex: 0xEB8131) : .clear, lineWidth: 1.6))
        } else {
            Color.clear.frame(width: cell, height: cell)
        }
    }
}

extension Array where Element == HourPoint {
    /// Stunden zu Tagen gruppieren (ab heute)
    func groupedByDay(limit: Int) -> [DayPoint] {
        let cal = Fmt.calendar
        let today = cal.startOfDay(for: Date())
        let groups = Dictionary(grouping: self) { cal.startOfDay(for: $0.time) }
        return groups.keys.filter { $0 >= today }.sorted().prefix(limit).map { k in
            DayPoint(date: k, hours: (groups[k] ?? []).sorted { $0.time < $1.time })
        }
    }
}
