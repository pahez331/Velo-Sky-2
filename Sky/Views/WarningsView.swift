import SwiftUI

/// Amtliche DWD-Warnungen für den Ort
struct WarningsView: View {
    @EnvironmentObject var store: WeatherStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Warnungen").font(.system(size: 30, weight: .bold)).padding(.top, 8)
                if store.warnings.isEmpty {
                    Card {
                        Label("Keine amtlichen Warnungen für \(store.placeName).", systemImage: "checkmark.seal")
                            .font(.system(size: 16))
                    }
                }
                ForEach(store.warnings) { w in
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color(w.severity))
                                Text(w.event).font(.system(size: 18, weight: .semibold))
                                Spacer()
                                Text(Fmt.relative(w.onset)).font(.system(size: 14)).foregroundStyle(Theme.dim)
                            }
                            Text(w.headline).font(.system(size: 15, weight: .medium))
                            Text(timeRange(w)).font(.system(size: 13)).foregroundStyle(Theme.dim)
                            if !w.description.isEmpty { Text(w.description).font(.system(size: 14)).foregroundStyle(Theme.text2) }
                            if let i = w.instruction, !i.isEmpty { Text(i).font(.system(size: 13)).foregroundStyle(Theme.dim) }
                        }
                    }
                }
                Text("Quelle: Deutscher Wetterdienst").font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
        }
        .refreshable { await store.refresh() }
    }

    private func timeRange(_ w: Warning) -> String {
        let a = "\(Fmt.weekday.string(from: w.onset)) \(Fmt.hm.string(from: w.onset))"
        guard let e = w.expires else { return "ab \(a)" }
        return "\(a) – \(Fmt.weekday.string(from: e)) \(Fmt.hm.string(from: e))"
    }

    private func color(_ s: String) -> Color {
        switch s {
        case "extreme": Color(hex: 0xC04BDB)
        case "severe": Color(hex: 0xFF5A4E)
        case "moderate": Theme.warn
        default: Color(hex: 0xFFC93C)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: WeatherStore
    @AppStorage("showClouds") private var clouds = true
    @AppStorage("notifyRain") private var notifyRain = false
    @AppStorage("notifyCommute") private var notifyCommute = false
    @AppStorage("liveActivity") private var liveActivity = true
    @AppStorage("commute.work") private var workMinutes = 450
    @AppStorage("commute.home") private var homeMinutes = 1020
    @State private var showThreshold = false
    @State private var showLayout = false
    @State private var editing: Place?

    var body: some View {
        NavigationStack {
            Form {
                Section("Orte") {
                    ForEach(store.places) { p in
                        Button { editing = p } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).foregroundStyle(.primary)
                                Text(p.address).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .onDelete { idx in
                        var all = store.places
                        let fixed = [PlaceBook.homeID, PlaceBook.workID]
                        all.remove(atOffsets: IndexSet(idx.filter { !fixed.contains(all[$0].id) }))
                        store.savePlaces(all)
                    }
                    Button("Ort hinzufügen") { editing = Place(name: "", address: "") }
                }
                Section {
                    DatePicker("Zur Arbeit", selection: minutes($workMinutes), displayedComponents: .hourAndMinute)
                    DatePicker("Nach Hause", selection: minutes($homeMinutes), displayedComponents: .hourAndMinute)
                    Toggle("Warnung vor der Fahrt", isOn: $notifyCommute)
                        .onChange(of: notifyCommute) { _, on in if on { Task { _ = await Notify.requestPermission() } } }
                } header: { Text("Pendeln (Mo–Fr)") } footer: {
                    Text("Bis zu 1½ Stunden vor der Abfahrt prüft Velo Sky Start und Ziel und meldet Regen, Glätte, Gewitter oder Sturm. iOS entscheidet selbst, wann die App im Hintergrund kurz laufen darf – die Mitteilung kommt daher nicht minutengenau.")
                }
                Section {
                    Toggle("Regen-Mitteilung", isOn: $notifyRain)
                        .onChange(of: notifyRain) { _, on in if on { Task { _ = await Notify.requestPermission() } } }
                    Toggle("Live-Aktivität bei Regen", isOn: $liveActivity)
                        .onChange(of: liveActivity) { _, on in if !on { Task { await LiveRain.endAll() } } }
                } header: { Text("Regen") } footer: {
                    Text("Meldet sich, wenn das DWD-Radar in den nächsten 30 Minuten Regen an deinem Ort sieht. Die Live-Aktivität zeigt im Sperrbildschirm und in der Dynamic Island einen Countdown.")
                }
                Section("Anzeige") {
                    Button("Startbildschirm anpassen") { showLayout = true }
                    Button("Regenschwelle: \(store.threshold) %") { showThreshold = true }
                    Toggle("Satellitenwolken im Radar", isOn: $clouds)
                }
                Section("Wie gut stimmt die Vorhersage hier?") {
                    if let t = Calibration.tempStats() {
                        LabeledContent("Temperatur", value: "Ø \(Fmt.num(t.mean))° daneben")
                        LabeledContent("Ausgewertet", value: "\(t.count) Stunden (30 Tage)")
                    } else {
                        Text("Velo Sky vergleicht ab jetzt stündlich die Vorhersage (3–6 h vorher) mit der Messung. Nach ein paar Tagen steht hier, wie genau es bei dir ist.")
                            .font(.footnote)
                    }
                    LabeledContent("Regen-Stunden ausgewertet", value: "\(Calibration.totalCases)")
                }
                Section("Daten") {
                    LabeledContent("Vorhersage", value: store.viaFallback ? "DWD direkt" : "DWD MOSMIX")
                    LabeledContent("Station", value: store.stationName ?? "–")
                    LabeledContent("Radar", value: "DWD, 5 Min.")
                    LabeledContent("Ab Tag 11", value: "ECMWF")
                }
                Section {
                    Text("Velo Sky arbeitet ohne Konto und ohne Tracking. An die Wetterdienste geht nur die Koordinate, nichts sonst. Alles andere bleibt auf deinem iPhone.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Einstellungen")
            .sheet(isPresented: $showThreshold) { ThresholdSheet().environmentObject(store) }
            .sheet(isPresented: $showLayout) { HomeLayoutEditor() }
            .sheet(item: $editing) { p in
                PlaceEditor(place: p) { saved in
                    var all = store.places
                    if let i = all.firstIndex(where: { $0.id == saved.id }) { all[i] = saved } else { all.append(saved) }
                    store.savePlaces(all)
                    Task { await store.loadCommute() }
                }
            }
            .onChange(of: workMinutes) { _, _ in Task { await store.loadCommute() } }
            .onChange(of: homeMinutes) { _, _ in Task { await store.loadCommute() } }
        }
    }

    /// Minuten nach Mitternacht ↔ Uhrzeit
    private func minutes(_ b: Binding<Int>) -> Binding<Date> {
        Binding(get: { Fmt.calendar.startOfDay(for: Date()).addingTimeInterval(Double(b.wrappedValue) * 60) },
                set: { let c = Fmt.calendar.dateComponents([.hour, .minute], from: $0); b.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0) })
    }
}

struct PlaceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var place: Place
    var onSave: (Place) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $place.name)
                TextField("Adresse", text: $place.address).textContentType(.fullStreetAddress)
            }
            .navigationTitle(place.name.isEmpty ? "Neuer Ort" : place.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        var p = place
                        p.lat = nil; p.lon = nil          // Adresse neu nachschlagen
                        if p.name.isEmpty { p.name = "Ort" }
                        onSave(p); dismiss()
                    }
                    .disabled(place.address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
