import SwiftUI

/// Woher die Daten kommen
struct InfoSheet: View {
    @EnvironmentObject var store: WeatherStore
    var body: some View {
        NavigationStack {
            List {
                Section("Vorhersage") {
                    row("Quelle", "DWD MOSMIX (Punktvorhersage, 10 Tage)")
                    row("Station", store.stationName ?? "–")
                    if let d = store.stationDistance { row("Entfernung", "\(Fmt.num(d / 1000)) km") }
                    row("Tag 11–15", "ECMWF HRES (Trend)")
                }
                Section("Jetzt") {
                    row("Messung", store.current?.stationName ?? "–")
                    if let t = store.current?.time { row("Stand", Fmt.hm.string(from: t)) }
                    row("Radar", "DWD-Komposit, 1 km, alle 5 Min., +2 h")
                    row("Warnungen", "DWD (amtlich)")
                }
                if let t = store.lastUpdate { Section { row("Zuletzt geladen", Fmt.hm.string(from: t)) } }
                Section { Text("Die Daten kommen direkt aus den offenen DWD-Daten über Bright Sky – ohne Konto, ohne Kennung, ohne Werbung.").font(.footnote) }
            }
            .navigationTitle("Datenquellen")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k); Spacer(); Text(v).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
    }
}

/// Ausführliche KI-Einschätzung
struct KISheet: View {
    @EnvironmentObject var store: WeatherStore
    var body: some View {
        NavigationStack {
            List {
                if let a = store.analysis {
                    Section { Ampel(confidence: a.confidence); Text(a.summary) }
                    Section("Warum") {
                        ForEach(a.reasons) { r in
                            Label { Text(r.text) } icon: {
                                Circle().fill(r.good ? Ampel.colors[0] : Ampel.colors[1]).frame(width: 8, height: 8)
                            }
                        }
                    }
                    if let t = Calibration.tempStats() {
                        Section("Treffsicherheit hier") {
                            HStack { Text("Temperatur (3–6 h vorher)"); Spacer(); Text("Ø \(Fmt.num(t.mean))°").foregroundStyle(.secondary) }
                            HStack { Text("Ausgewertet"); Spacer(); Text("\(t.count) Std.").foregroundStyle(.secondary) }
                        }
                    }
                    Section("Für dich") {
                        ForEach(a.tips) { t in
                            HStack { Text(t.key); Spacer(); Text(t.value).foregroundStyle(t.warn ? .orange : .secondary) }
                        }
                    }
                }
            }
            .navigationTitle("KI-Einschätzung")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Ab wie viel Prozent die Regenwahrscheinlichkeit eingefärbt wird – mit eigener Auswertung vor Ort
struct ThresholdSheet: View {
    @EnvironmentObject var store: WeatherStore
    @AppStorage("probThreshold") private var threshold = 20

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading) {
                        Text("Einfärben ab \(threshold) %").font(.headline)
                        Slider(value: Binding(get: { Double(threshold) }, set: { threshold = Int($0) }), in: 10...60, step: 5, onEditingChanged: { editing in
                            if !editing { store.threshold = threshold; store.thresholdChanged() }
                        })
                    }
                    Text("Der DWD gibt pro Stunde an, wie wahrscheinlich mehr als 0,1 mm fallen. Unter etwa 20 % bleibt es fast immer trocken, ab 50 % regnet es in der Regel. Für eine ruhige Matrix sind 20–30 % ein guter Startwert.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("So oft hat es hier wirklich geregnet") {
                    let rows = Calibration.rows().filter { $0.cases > 0 }
                    if rows.isEmpty {
                        Text("Velo Sky vergleicht ab jetzt jede Stunde die DWD-Wahrscheinlichkeit mit der Messung. Nach ein paar Tagen steht hier, ab welchem Wert es bei dir tatsächlich regnet.")
                            .font(.footnote)
                    } else {
                        ForEach(rows) { r in
                            HStack {
                                Text(r.range)
                                Spacer()
                                Text(r.rainShare.map { "\(Int(($0 * 100).rounded())) % Regen" } ?? "–")
                                Text("(\(r.cases))").foregroundStyle(.secondary)
                            }
                        }
                        if let s = Calibration.suggestedThreshold() {
                            Button("Empfehlung übernehmen: \(s) %") { threshold = s; store.threshold = s; store.thresholdChanged() }
                        }
                    }
                }
            }
            .navigationTitle("Regenschwelle")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
