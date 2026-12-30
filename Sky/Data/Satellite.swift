import Foundation
import MapKit
import UIKit

/// Ein Satellitenbild (EUMETSAT MTG GeoColour) über einem festen Kartenausschnitt
struct CloudFrame {
    let time: Date
    let image: CGImage
}

enum Satellite {
    /// Ausschnitt um den Ort (groß genug für die Radarkarte)
    static func rect(around c: CLLocationCoordinate2D) -> MKMapRect {
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: c.latitude + 3.2, longitude: c.longitude - 4.8))
        let b = MKMapPoint(CLLocationCoordinate2D(latitude: c.latitude - 3.2, longitude: c.longitude + 4.8))
        return MKMapRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// Europa (gleicher Rahmen wie das Wettergitter)
    static var europe: MKMapRect {
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: SynopticField.north, longitude: SynopticField.west))
        let b = MKMapPoint(CLLocationCoordinate2D(latitude: SynopticField.south, longitude: SynopticField.east))
        return MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// Nur das neueste Bild (für die kleine Karte)
    static func latest(rect: MKMapRect, px: Int = 600) async -> CloudFrame? {
        await load(rect: rect, time: nil, px: px)
    }

    /// Letzte ~60 Minuten im 10-Minuten-Takt (die Bilder kommen mit ca. 20 Min. Verzögerung)
    static func frames(rect: MKMapRect, px: Int = 900) async -> [CloudFrame] {
        let step: TimeInterval = 600
        let base = floor(Date().addingTimeInterval(-20 * 60).timeIntervalSince1970 / step) * step
        let times = (0..<7).map { Date(timeIntervalSince1970: base - Double($0) * step) }
        let out = await withTaskGroup(of: CloudFrame?.self) { group -> [CloudFrame] in
            for t in times { group.addTask { await load(rect: rect, time: t, px: px) } }
            var r: [CloudFrame] = []
            for await f in group { if let f { r.append(f) } }
            return r.sorted { $0.time < $1.time }
        }
        if !out.isEmpty { return out }
        // Falls der Server keine Zeitangabe annimmt: nur das neueste Bild
        if let f = await load(rect: rect, time: nil, px: px) { return [f] }
        return []
    }

    private static func load(rect: MKMapRect, time: Date?, px: Int) async -> CloudFrame? {
        let w = MKMapSize.world.width
        let half = 20037508.342789244
        func mx(_ x: Double) -> Double { x / w * 2 * half - half }
        func my(_ y: Double) -> Double { half - y / w * 2 * half }
        let py = Int(Double(px) * rect.height / rect.width)
        var s = "https://view.eumetsat.int/geoserver/wms?service=WMS&version=1.3.0&request=GetMap"
            + "&layers=mtg_fd:rgb_geocolour&styles=&crs=EPSG:3857"
            + "&bbox=\(mx(rect.minX)),\(my(rect.maxY)),\(mx(rect.maxX)),\(my(rect.minY))"
            + "&width=\(px)&height=\(py)&format=image/jpeg"
        if let time { s += "&time=" + Fmt.iso.string(from: time) }
        guard let url = URL(string: s) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        guard let res = try? await URLSession.shared.data(for: req),
              (res.1 as? HTTPURLResponse)?.statusCode == 200,
              let img = UIImage(data: res.0)?.cgImage else { return nil }
        return CloudFrame(time: time ?? Date(), image: img)
    }
}
