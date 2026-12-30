import Foundation

// Selbsttest: prüft das Einlesen der DWD-/Bright-Sky-Formate mit gespeicherten Beispielantworten.
// Läuft in Codemagic vor dem Bauen. Schlägt ein Test fehl, wird keine App gebaut.

var failed = 0
func check(_ ok: Bool, _ msg: String) {
    print(ok ? "ok    \(msg)" : "FEHLER \(msg)")
    if !ok { failed += 1 }
}
let dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/Fixtures"
func load(_ name: String) -> Data { (try? Data(contentsOf: URL(fileURLWithPath: dir + "/" + name))) ?? Data() }

do {
    let r = try DWD.parseRadar(load("radar_plain.json"))
    check(r.frames.count == 2, "Radar: 2 Bilder")
    check(r.corners.count == 4, "Radar: 4 Ecken")
    check(r.point?.x == 1 && r.point?.y == 1, "Radar: Ortsposition relativ zum Ausschnitt")
    check(abs((r.nowcast.first?.mmPerHour ?? 0) - 12.0 / 9 / 100 * 12) < 0.001, "Radar: Niederschlag am Ort (3×3 gemittelt)")
    check(r.frameCorners.map { $0.tl.latitude > $0.bl.latitude && $0.tr.longitude > $0.tl.longitude } ?? false, "Radar: Ecken richtig zugeordnet")
} catch { check(false, "Radar (plain) einlesen: \(error)") }

do {
    let r = try DWD.parseRadar(load("radar_packed.json"))
    let g = r.frames.first?.grid ?? []
    check(g.count == 4 && g.first?.count == 5, "Radar gepackt: 4 × 5 Raster")
    check(g.count == 4 && g[3][4] == 34 && g[1][2] == 12, "Radar gepackt: Werte richtig entpackt")
    check(r.point?.x == 2 && r.point?.y == 1, "Radar gepackt: Ortsposition")
} catch { check(false, "Radar (gepackt) einlesen: \(error)") }

do {
    let w = try DWD.parseWeather(load("weather.json"))
    check(w.hours.count == 3, "Wetter: 3 Stunden")
    check(w.hours.first?.source == .observed, "Wetter: erste Stunde ist Messung")
    check(w.hours.first?.precip == 0.4 && w.hours.first?.prob == 40, "Wetter: Niederschlag gilt für die Stunde danach")
    check(w.stationID == "10384", "Wetter: MOSMIX-Station erkannt")
} catch { check(false, "Wetter einlesen: \(error)") }

if let kml = MOSMIX.unzipFirst(load("mosmix.kmz")) {
    let h = MOSMIX.parse(kml: kml, lat: 48.14, lon: 11.58)
    check(h.count == 3, "MOSMIX direkt: 3 Zeitschritte")
    check(abs((h.first?.temp ?? 0) - 7.0) < 0.01, "MOSMIX direkt: Kelvin → °C")
    check(h.first?.prob == 60 && h.first?.precip == 0.5, "MOSMIX direkt: Regen der Folgestunde")
    check(abs((h.first?.gust ?? 0) - 28.8) < 0.01, "MOSMIX direkt: Böen m/s → km/h")
    check(h.first?.condition == "rain" && h.last?.condition == "rain", "MOSMIX direkt: Wetterschlüssel")
    check(abs((h.first?.pressure ?? 0) - 1012.3) < 0.01, "MOSMIX direkt: Luftdruck Pa → hPa")
} else { check(false, "MOSMIX direkt: KMZ entpacken") }

check(Sun.elevation(lat: 48.14, lon: 11.58, date: Fmt.iso.date(from: "2026-06-21T11:30:00Z")!) > 60, "Sonnenstand Mittag Sommer")
check(Sun.isNight(lat: 48.14, lon: 11.58, date: Fmt.iso.date(from: "2026-12-23T21:00:00Z")!), "Sonnenstand Nacht Winter")

do {
    let start = Date(timeIntervalSince1970: 1000000)
    let target = start.addingTimeInterval(1800)
    var history = RadarHistory()
    for issued in [start,start,target,target] {
        let frame = RadarFrame(time: target, grid: [[5]], issued: issued)
        history.record(site: "test", data: RadarData(frames: [frame], corners: [], point: nil), now: issued)
    }
    check(history.counts["30-true"] == [1,1], "Vorhersage gegen spätere Messung nur einmal zählen")
}
check(Rain.skill([true,false], [true,false]) == 1, "Exakter Treffer")
var fieldA = Array(repeating: Array(repeating: 0, count: 40), count: 40)
var fieldB = fieldA
for y in 7...11 {
    for x in 7...11 {
        fieldA[y][x] = 8
        fieldB[y+2][x+3] = 8
    }
}
let arrows = Rain.tracks(fieldA,fieldB)
check(arrows.count == 1 && abs(arrows[0].1.x-arrows[0].0.x-0.075) < 0.001, "Lokale Zugrichtung")
check(Rain.skill([true,false], [false,true]) > Rain.skill([true,false], [false,false]), "Schauer mit Zeitversatz")
let missingRadar = RadarData(frames: [RadarFrame(time: Date(), grid: [[-1]])], corners: [], point: nil)
check(missingRadar.nowcast.isEmpty, "Fehlendes Raster ist kein Trockenwert")
// Abgleich Stundenvorhersage ↔ Radar
do {
    let t0 = Fmt.iso.date(from: "2026-12-25T09:00:00Z")!
    func hp(_ t: Date, precip: Double, prob: Double, cond: String) -> HourPoint {
        HourPoint(time: t, temp: 6, precip: precip, prob: prob, cloud: 90, sun: 0, wind: 10, gust: 20, windDir: 240,
                  pressure: nil, visibility: nil, condition: cond, icon: cond == "rain" ? "rain" : "cloudy", source: .mosmix)
    }
    let hours = [hp(t0, precip: 0, prob: 10, cond: "dry"), hp(t0.addingTimeInterval(3600), precip: 1.2, prob: 80, cond: "rain"),
                 hp(t0.addingTimeInterval(7200), precip: 0, prob: 10, cond: "dry"), hp(t0.addingTimeInterval(4 * 3600), precip: 0.4, prob: 50, cond: "rain")]
    // Radar: erste Stunde leichter Regen in 3 von 12 Werten, zweite Stunde trocken
    var nc: [NowcastPoint] = []
    for i in 0..<24 { nc.append(NowcastPoint(time: t0.addingTimeInterval(Double(i) * 300), mmPerHour: i >= 4 && i < 7 ? 0.3 : 0)) }
    let b = Blend.apply(hours, nowcast: nc, now: t0)
    check(b[0].precip > 0 && b[0].condition == "rain" && (b[0].prob ?? 0) >= 60, "Abgleich: Radar-Regen erscheint in der Stunde")
    check(b[1].precip == 0 && b[1].condition == "dry" && (b[1].prob ?? 100) <= 20, "Abgleich: Radar trocken → Stunde trocken")
    check(b[2].precip == 0 && b[2].source == .mosmix, "Abgleich: ohne Radar-Abdeckung bleibt MOSMIX")
    check(b[3].precip == 0.4, "Abgleich: spätere Stunden unverändert")
}

// Anbieter-Ampel
do {
    let now = Fmt.iso.date(from: "2026-12-25T09:30:00Z")!
    let t0 = Fmt.calendar.dateInterval(of: .hour, for: now)!.start
    func series(_ id: String, rainFrom: Int?, tempOffset: Double) -> ProviderSeries {
        let hs = (0..<48).map { i -> HourPoint in
            let wet = rainFrom.map { i >= $0 && i < $0 + 3 } ?? false
            return HourPoint(time: t0.addingTimeInterval(Double(i) * 3600), temp: 5 + tempOffset, precip: wet ? 0.5 : 0, prob: nil, cloud: 80,
                             sun: 0, wind: 10, gust: 20, windDir: 240, pressure: nil, visibility: nil,
                             condition: wet ? "rain" : "dry", icon: "cloudy", source: .model)
        }
        return ProviderSeries(id: id, name: id, color: 0xFFFFFF, hours: hs)
    }
    let same = Consensus.make([series("a", rainFrom: 8, tempOffset: 0), series("b", rainFrom: 8, tempOffset: 1), series("c", rainFrom: 8, tempOffset: -0.5)], now: now)
    check(same.hours.first?.level == 0 && same.level == 0, "Ampel: alle gleich → grün")
    check(same.summary.contains("trocken, danach Regen"), "Ampel: Kurzfassung nennt den Regenbeginn")
    let split = Consensus.make([series("a", rainFrom: 0, tempOffset: 0), series("b", rainFrom: nil, tempOffset: 0)], now: now)
    check(split.hours.first?.level == 2, "Ampel: zwei Anbieter uneinig → rot")
    let most = Consensus.make([series("a", rainFrom: 0, tempOffset: 0), series("b", rainFrom: 0, tempOffset: 0), series("c", rainFrom: 0, tempOffset: 0), series("d", rainFrom: nil, tempOffset: 0)], now: now)
    check(most.hours.first?.level == 1, "Ampel: Mehrheit einig → gelb")
    let warm = Consensus.make([series("a", rainFrom: nil, tempOffset: 0), series("b", rainFrom: nil, tempOffset: 5)], now: now)
    check(warm.hours.first?.level == 2, "Ampel: 5° Unterschied → rot")
}

print(failed == 0 ? "\nAlle Tests bestanden." : "\n\(failed) Test(s) fehlgeschlagen.")
exit(failed == 0 ? 0 : 1)
