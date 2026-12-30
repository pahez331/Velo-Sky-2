import SwiftUI

/// Bausteine des Startbildschirms – Reihenfolge und Sichtbarkeit frei wählbar
enum HomeSection: String, CaseIterable, Identifiable {
    case tiles, nowcast, consensus, commute, ki, hourly, matrix, legend
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tiles: "Kacheln & Mini-Radar"
        case .nowcast: "Regen der nächsten 2 Stunden"
        case .consensus: "Anbieter-Ampel"
        case .commute: "Pendeln"
        case .ki: "KI-Einschätzung"
        case .hourly: "Stündlich"
        case .matrix: "Matrixvorhersage"
        case .legend: "Legende"
        }
    }
    var icon: String {
        switch self {
        case .tiles: "square.grid.2x2"
        case .nowcast: "cloud.rain"
        case .consensus: "circle.grid.3x3.fill"
        case .commute: "car"
        case .ki: "sparkles"
        case .hourly: "clock"
        case .matrix: "tablecells"
        case .legend: "info.circle"
        }
    }
}

enum HomeLayout {
    static func order(_ raw: String) -> [HomeSection] {
        var list = raw.split(separator: ",").compactMap { HomeSection(rawValue: String($0)) }
        for s in HomeSection.allCases where !list.contains(s) {
            // neue Bausteine an ihrer vorgesehenen Stelle einfügen
            if let i = HomeSection.allCases.firstIndex(of: s), i > 0, let j = list.firstIndex(of: HomeSection.allCases[i - 1]) {
                list.insert(s, at: j + 1)
            } else { list.append(s) }
        }
        return list
    }
    static func hidden(_ raw: String) -> Set<HomeSection> {
        Set(raw.split(separator: ",").compactMap { HomeSection(rawValue: String($0)) })
    }
    static func visible(order: String, hidden: String) -> [HomeSection] {
        let h = Self.hidden(hidden)
        return Self.order(order).filter { !h.contains($0) }
    }
}

struct HomeLayoutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("homeOrder") private var homeOrder = ""
    @AppStorage("homeHidden") private var homeHidden = ""
    @State private var items: [HomeSection] = []
    @State private var hidden: Set<HomeSection> = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items) { s in
                        HStack(spacing: 12) {
                            Image(systemName: s.icon).frame(width: 24)
                            Text(s.title)
                            Spacer()
                            Toggle("", isOn: Binding(get: { !hidden.contains(s) },
                                                     set: { on in if on { hidden.remove(s) } else { hidden.insert(s) } }))
                                .labelsHidden()
                        }
                    }
                    .onMove { from, to in items.move(fromOffsets: from, toOffset: to) }
                } footer: {
                    Text("Zum Verschieben die Griffe rechts ziehen. Mit dem Schalter blendest du einen Baustein aus.")
                }
                Section {
                    Button("Zurücksetzen") { items = HomeSection.allCases; hidden = [] }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Startbildschirm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") {
                        homeOrder = items.map(\.rawValue).joined(separator: ",")
                        homeHidden = hidden.map(\.rawValue).joined(separator: ",")
                        dismiss()
                    }
                }
            }
            .onAppear {
                items = HomeLayout.order(homeOrder)
                hidden = HomeLayout.hidden(homeHidden)
            }
        }
    }
}
