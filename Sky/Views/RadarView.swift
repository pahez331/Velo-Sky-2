import SwiftUI
import MapKit
import Combine

// MARK: - Kartenebenen

/// EUMETSAT-Satellitenbild (MTG GeoColour) als ein Bild über einem festen Ausschnitt – lässt sich verschieben (Wolkenzug)
final class CloudImageOverlay: NSObject, MKOverlay {
    let base: MKMapRect
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D
    init(rect: MKMapRect) {
        base = rect
        boundingMapRect = rect.insetBy(dx: -rect.width * 0.3, dy: -rect.height * 0.3)   // Platz für die Verschiebung
        coordinate = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
    }
}

final class CloudImageRenderer: MKOverlayRenderer {
    var image: CGImage? { didSet { if oldValue !== image { setNeedsDisplay() } } }
    var offset: (x: Double, y: Double) = (0, 0) { didSet { if oldValue != offset { setNeedsDisplay() } } }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        guard let image, let o = overlay as? CloudImageOverlay else { return }
        let r = rect(for: o.base.offsetBy(dx: offset.x, dy: offset.y))
        ctx.saveGState()
        ctx.setAlpha(0.5)
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        ctx.restoreGState()
    }
}

final class PressureAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let center: PressureCenter
    init(_ c: PressureCenter) { coordinate = c.coordinate; center = c }
}

final class StationAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let temp: Double
    init(_ s: StationTemp) { coordinate = s.coordinate; temp = s.temp }
}

/// Regenradar als Core-Animation-Ebenen über der Karte (unter Ortsmarke und Beschriftungen der Anmerkungen).
/// Jede Kachel ist eine Ebene mit festem Bild; beim Abspielen ändern sich nur Lage und Deckkraft.
final class RainLayerView: UIView {
    weak var map: MKMapView?
    var coarseRect: MKMapRect = .null
    var detailRect: MKMapRect = .null
    private var items: [RainLayer] = []
    private var offsets: [(x: Double, y: Double)] = []
    var local: LocalRadar?
    private let raster = CALayer()
    private let vectors = CAShapeLayer()
    private var slots: [CALayer] = []
    private var tiles: [[String: CALayer]] = [[:], [:]]
    private var images: [[String: CGImage]] = [[:], [:]]

    init(map: MKMapView) {
        self.map = map
        super.init(frame: map.bounds)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        for _ in 0..<2 {
            let c = CALayer()
            c.allowsGroupOpacity = true
            layer.addSublayer(c)
            slots.append(c)
        }
        raster.anchorPoint = .zero
        raster.bounds = CGRect(x: 0,y: 0,width: 1,height: 1)
        raster.borderColor = UIColor.systemTeal.cgColor
        raster.opacity = 0.85
        layer.addSublayer(raster)
        vectors.strokeColor = UIColor.white.cgColor
        vectors.fillColor = nil
        vectors.shadowColor = UIColor.black.cgColor
        vectors.shadowOpacity = 1
        vectors.shadowRadius = 2
        vectors.shadowOffset = .zero
        vectors.lineWidth = 2
        layer.addSublayer(vectors)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// unter die Anmerkungen (Ort, H/T, Stationen) legen, sonst ganz oben
    func attach() {
        guard let map else { return }
        if let container = Self.find(in: map, named: "AnnotationContainer"), let parent = container.superview {
            if superview !== parent || parent.subviews.firstIndex(of: self).map({ $0 > (parent.subviews.firstIndex(of: container) ?? 0) }) == true {
                removeFromSuperview()
                parent.insertSubview(self, belowSubview: container)
            }
            frame = map.convert(map.bounds, to: parent)
        } else if superview == nil {
            map.addSubview(self)
            frame = map.bounds
        }
    }

    private static func find(in v: UIView, named: String) -> UIView? {
        for s in v.subviews {
            if String(describing: type(of: s)).contains(named) { return s }
            if let f = find(in: s, named: named) { return f }
        }
        return nil
    }

    func show(_ ls: [RainLayer], offsets o: [(x: Double, y: Double)]) {
        items = ls; offsets = o
        relayout()
    }

    override func layoutSubviews() { super.layoutSubviews(); relayout() }

    func relayout() {
        guard let map, window != nil || superview != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        raster.isHidden = local == nil
        vectors.isHidden = local == nil
        if let frame = local {
            let top = map.convert(frame.corners[0], toPointTo: self)
            let opposite = map.convert(frame.corners[2], toPointTo: self)
            let right = map.convert(frame.corners[3], toPointTo: self)
            let bottom = map.convert(frame.corners[1], toPointTo: self)
            // Abweichung der vierten Ecke gleichmäßig auf alle vier Eckpunkte verteilen.
            let dx = (opposite.x + top.x - right.x - bottom.x) / 4
            let dy = (opposite.y + top.y - right.y - bottom.y) / 4
            let origin = CGPoint(x: top.x-dx, y: top.y-dy)
            let matrix = CGAffineTransform(a: right.x-top.x+2*dx, b: right.y-top.y+2*dy,
                                           c: bottom.x-top.x+2*dx, d: bottom.y-top.y+2*dy, tx: 0, ty: 0)
            raster.position = origin
            raster.setAffineTransform(matrix)
            raster.borderWidth = 1/max(1,abs(matrix.a))
            raster.contents = frame.image
            let path = UIBezierPath()
            for (p,q) in frame.arrows {
                let a = p.applying(matrix), b = q.applying(matrix)
                guard hypot(b.x-a.x,b.y-a.y) > 10 else { continue }
                path.move(to: a); path.addLine(to: b)
                let angle = atan2(b.y-a.y,b.x-a.x)
                for delta: CGFloat in [-0.55,0.55] {
                    path.move(to: b)
                    path.addLine(to: CGPoint(x: b.x-6*cos(angle+delta),y: b.y-6*sin(angle+delta)))
                }
            }
            vectors.position = origin
            vectors.path = path.cgPath
        }
        for s in 0..<2 {
            let c = slots[s]
            c.frame = bounds
            guard s < items.count, !coarseRect.isNull else { c.isHidden = true; continue }
            let item = items[s]
            let off: (x: Double, y: Double) = s < offsets.count ? offsets[s] : (x: 0.0, y: 0.0)
            c.isHidden = false
            c.opacity = Float(0.85 * min(1, max(0, item.alpha)))
            var used = Set<String>()
            place(item.coarse.tiles, prefix: "c", rect: coarseRect, cols: RainViewer.cols, z: 0, off: off, slot: s, map: map, used: &used)
            if let d = item.detail, !detailRect.isNull {
                place(d.tiles, prefix: "d", rect: detailRect, cols: RainMosaic.detailN, z: 1, off: off, slot: s, map: map, used: &used)
            }
            for (k, l) in tiles[s] where !used.contains(k) { l.isHidden = true }
        }
        CATransaction.commit()
    }

    private func place(_ imgs: [Int: CGImage], prefix: String, rect: MKMapRect, cols: Int, z: CGFloat,
                       off: (x: Double, y: Double), slot s: Int, map: MKMapView, used: inout Set<String>) {
        let t = rect.width / Double(cols)
        let vis = bounds.insetBy(dx: -40, dy: -40)
        for (k, img) in imgs {
            let mr = MKMapRect(x: rect.minX + Double(k % cols) * t + off.x, y: rect.minY + Double(k / cols) * t + off.y, width: t, height: t)
            let a = map.convert(MKMapPoint(x: mr.minX, y: mr.minY).coordinate, toPointTo: self)
            let b = map.convert(MKMapPoint(x: mr.maxX, y: mr.maxY).coordinate, toPointTo: self)
            let f = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            guard f.intersects(vis), f.width.isFinite, f.height.isFinite else { continue }
            let key = prefix + String(k)
            let l: CALayer
            if let have = tiles[s][key] { l = have } else {
                l = CALayer()
                l.magnificationFilter = .linear
                l.minificationFilter = .linear
                l.zPosition = z
                slots[s].addSublayer(l)
                tiles[s][key] = l
            }
            if images[s][key] !== img { l.contents = img; images[s][key] = img }
            l.frame = f
            l.isHidden = false
            used.insert(key)
        }
    }
}

struct RadarMap: UIViewRepresentable {
    let center: CLLocationCoordinate2D
    var span: Double = 1.6
    var showClouds = false
    var cloudRect: MKMapRect? = nil
    var cloudImage: CGImage? = nil
    var cloudOffset: (x: Double, y: Double) = (0, 0)
    var stations: [StationTemp] = []
    var centers: [PressureCenter] = []
    var mosaicRect: MKMapRect? = nil
    var detailRect: MKMapRect? = nil
    var rainLayers: [RainLayer] = []
    /// Verschiebung je Ebene (gleiche Reihenfolge wie rainLayers)
    var rainOffsets: [(x: Double, y: Double)] = []
    var local: LocalRadar? = nil
    var interactive = true
    var recenter = 0

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.overrideUserInterfaceStyle = .dark
        map.preferredConfiguration = MKStandardMapConfiguration(emphasisStyle: .muted)
        map.pointOfInterestFilter = .excludingAll
        map.showsUserLocation = true
        map.isUserInteractionEnabled = interactive
        map.delegate = context.coordinator
        map.setRegion(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span * 1.4)), animated: false)
        let rv = RainLayerView(map: map)
        context.coordinator.rainView = rv
        rv.attach()
        update(map, context.coordinator)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) { update(map, context.coordinator) }

    private func update(_ map: MKMapView, _ c: Coordinator) {
        if recenter != c.recenter {
            c.recenter = recenter
            map.setRegion(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span * 1.4)), animated: true)
        }
        if showClouds, let cr = cloudRect, !(c.clouds.map { MKMapRectEqualToRect($0.base, cr) } ?? false) {
            if let old = c.clouds { map.removeOverlay(old) }
            let o = CloudImageOverlay(rect: cr); c.clouds = o
            map.insertOverlay(o, at: 0, level: .aboveRoads)
        } else if !showClouds, let o = c.clouds {
            map.removeOverlay(o); c.clouds = nil; c.cloudRenderer = nil
        }
        c.cloudImage = cloudImage; c.cloudOffset = cloudOffset
        c.cloudRenderer?.image = cloudImage
        c.cloudRenderer?.offset = cloudOffset
        // Regenradar als GPU-Ebenen über der Karte: Bilder werden nur verschoben/überblendet, nie neu gerastert → flüssig
        if let rv = c.rainView {
            rv.local = local
            rv.coarseRect = mosaicRect ?? .null
            rv.detailRect = detailRect ?? .null
            rv.show(local == nil ? rainLayers : [], offsets: rainOffsets)
        }

        if centers != c.centers {
            c.centers = centers
            map.removeAnnotations(map.annotations.filter { $0 is PressureAnnotation })
            map.addAnnotations(centers.map(PressureAnnotation.init))
        }

        let ids = stations.map(\.id).joined()
        if ids != c.stationIDs {
            c.stationIDs = ids
            map.removeAnnotations(map.annotations.filter { $0 is StationAnnotation })
            map.addAnnotations(stations.map(StationAnnotation.init))
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var clouds: CloudImageOverlay?
        var cloudRenderer: CloudImageRenderer?
        var cloudImage: CGImage?
        var cloudOffset: (x: Double, y: Double) = (0, 0)
        var stationIDs = ""
        var centers: [PressureCenter] = []
        var rainView: RainLayerView?
        var recenter = 0

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay is CloudImageOverlay {
                let r = CloudImageRenderer(overlay: overlay); r.image = cloudImage; r.offset = cloudOffset
                cloudRenderer = r; return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { rainView?.relayout() }
        func mapViewDidFinishRenderingMap(_ mapView: MKMapView, fullyRendered: Bool) { rainView?.attach(); rainView?.relayout() }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let p = annotation as? PressureAnnotation {
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: "p") ?? MKAnnotationView(annotation: p, reuseIdentifier: "p")
                v.annotation = p
                v.subviews.forEach { $0.removeFromSuperview() }
                let l = UILabel()
                let big = NSAttributedString(string: p.center.high ? "H" : "T",
                                             attributes: [.font: UIFont.systemFont(ofSize: 26, weight: .heavy), .foregroundColor: UIColor.white])
                let small = NSAttributedString(string: "\n\(p.center.hPa)",
                                               attributes: [.font: UIFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: UIColor.white])
                let t = NSMutableAttributedString(attributedString: big); t.append(small)
                l.attributedText = t
                l.numberOfLines = 2
                l.textAlignment = .center
                l.backgroundColor = p.center.high ? UIColor(red: 0.2, green: 0.45, blue: 0.9, alpha: 0.8) : UIColor(red: 0.85, green: 0.25, blue: 0.2, alpha: 0.8)
                l.layer.cornerRadius = 22
                l.layer.masksToBounds = true
                l.frame = CGRect(x: -22, y: -22, width: 44, height: 44)
                v.addSubview(l)
                v.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
                v.displayPriority = .required
                return v
            }
            guard let a = annotation as? StationAnnotation else { return nil }
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "st") ?? MKAnnotationView(annotation: a, reuseIdentifier: "st")
            v.annotation = a
            v.subviews.forEach { $0.removeFromSuperview() }
            let l = UILabel()
            l.text = "\(Int(a.temp.rounded()))"
            l.font = .systemFont(ofSize: 15, weight: .semibold)
            l.textColor = .white
            l.textAlignment = .center
            l.backgroundColor = UIColor(white: 0.15, alpha: 0.75)
            l.layer.borderColor = UIColor(red: 0.45, green: 0.95, blue: 0.35, alpha: 1).cgColor
            l.layer.borderWidth = 2.5
            l.layer.cornerRadius = 6
            l.layer.masksToBounds = true
            l.frame = CGRect(x: -14, y: -12, width: 28, height: 24)
            v.addSubview(l)
            v.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            return v
        }
    }
}

// MARK: - Karten-Tab

/// Radar wie in professionellen Radar-Apps: zwischen zwei Radarbildern wird bewegungsausgeglichen übergeblendet
/// (beide Bilder wandern entlang der Zugbahn aufeinander zu), die Prognose setzt dieselbe Bewegung nahtlos fort.
struct MapTab: View {
    @EnvironmentObject var store: WeatherStore
    @AppStorage("showClouds") private var clouds = true
    @AppStorage("radarSpeed") private var fast = false
    /// Position auf der Zeitachse in Bild-Einheiten (mit Nachkommastellen → weiche Übergänge)
    @State private var pos: Double = 0
    @State private var playing = true
    @State private var started = false
    @State private var recenter = 0
    @State private var hold = 0
    private static let fps = 24.0
    private let tick = Timer.publish(every: 1 / MapTab.fps, on: .main, in: .common).autoconnect()

    @State private var europe = false
    @State private var clock = Date()
    private var localMode: Bool { !europe && !store.localRadar.isEmpty }
    private var mosaic: RainMosaic? { store.rainMosaic }

    /// Lokale Gültigkeitszeiten oder Zeitachse für Europa.
    private var times: [Date] {
        if localMode { return store.localRadar.map(\.time) }
        guard let m = mosaic, let last = m.frames.last else { return [clock] }
        return m.frames.map(\.time) + (1...12).map { last.time.addingTimeInterval(Double($0) * 600) }
    }
    private var nowIndex: Int {
        let ts = times
        return ts.indices.min { abs(ts[$0].timeIntervalSince(clock)) < abs(ts[$1].timeIntervalSince(clock)) } ?? 0
    }

    private var selected: LocalRadar? {
        guard localMode else { return nil }
        return store.localRadar[min(store.localRadar.count-1,max(0,Int(pos.rounded())))]
    }

    private func time(at p: Double, _ ts: [Date]) -> Date {
        guard ts.count > 1 else { return ts.first ?? Date() }
        let i = min(max(0, Int(p.rounded(.down))), ts.count - 2), f = min(1, max(0, p - Double(i)))
        return ts[i].addingTimeInterval(ts[i + 1].timeIntervalSince(ts[i]) * f)
    }

    var body: some View {
        let ts = times
        let t = selected?.time ?? time(at: pos, ts)
        let rain = rainState(pos, ts)
        let prediction = selected.map { $0.time > $0.issued } ?? rain.future
        ZStack(alignment: .top) {
            RadarMap(center: store.coordinate, span: localMode ? 1.45 : 9,
                     showClouds: clouds, cloudRect: store.cloudRect, cloudImage: cloudImage(t),
                     centers: store.synoptic?.centers(at: t) ?? [],
                     mosaicRect: mosaic?.rect, detailRect: mosaic?.detailRect,
                     rainLayers: rain.layers, rainOffsets: rain.offsets,
                     local: selected, recenter: recenter)
                .ignoresSafeArea()

            HStack(alignment: .top) {
                timePill(t, future: prediction)
                Spacer()
                VStack(spacing: 0) {
                    if !store.localRadar.isEmpty {
                        mapButton(europe ? "scope" : "globe.europe.africa", label: europe ? "Lokales Radar" : "Europa") {
                            europe.toggle()
                            if europe { Task { await store.loadRain() } }
                        }
                    }
                    mapButton(clouds ? "cloud.fill" : "cloud", label: "Satellitenwolken") { clouds.toggle(); Task { await store.loadMapIfNeeded() } }
                    Divider().frame(width: 30).overlay(Color.white.opacity(0.2))
                    mapButton("location", label: "Zu meinem Ort") { recenter += 1 }
                }
                .background(RoundedRectangle(cornerRadius: 24).fill(.ultraThinMaterial))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            VStack { Spacer(); panel(ts, t: t, future: prediction) }
                .padding(.horizontal, 14).padding(.bottom, 10)
        }
        .onReceive(tick) { date in if date.timeIntervalSince(clock) >= 30 { clock = date }; advance(ts) }
        .onChange(of: ts.first) { _, _ in pos = Double(nowIndex) }
        .onChange(of: localMode) { _, _ in recenter += 1; pos = Double(nowIndex) }
        .onAppear { if !started { pos = Double(nowIndex); started = true; playing = false } }
        .task { await store.loadMapIfNeeded() }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 300_000_000_000) } catch { return }
                await store.refresh()
                if europe { await store.loadRain() }
            }
        }
    }

    /// Abspielen: ~2,2 Bilder/s (2× = 4,4), kurzer Halt bei „Jetzt“ und am Ende
    private func advance(_ ts: [Date]) {
        guard playing, ts.count > 1 else { return }
        if hold > 0 { hold -= 1; if hold == 0 && pos >= Double(ts.count - 1) { pos = 0 }; return }
        let step = (fast ? 4.4 : 2.2) / MapTab.fps
        pos += step
        if pos >= Double(ts.count - 1) { pos = Double(ts.count - 1); hold = Int(MapTab.fps * 1.5) }
    }

    /// Was gezeichnet wird – ohne sichtbaren Wechsel zwischen Messung und Prognose:
    /// Vergangenheit: Bild i wandert um f·Δ vorwärts, Bild i+1 kommt von −(1−f)·Δ, beide überblendet.
    /// Zukunft: jüngstes Bild läuft mit derselben Geschwindigkeit weiter.
    private func rainState(_ p: Double, _ ts: [Date]) -> (layers: [RainLayer], offsets: [(x: Double, y: Double)], future: Bool) {
        guard !localMode, let m = mosaic, let last = m.frames.last else { return ([], [], false) }
        let n = m.frames.count
        let c = store.coordinate
        if p < Double(n - 1) {
            let i = max(0, min(Int(p.rounded(.down)), n - 2)), f = p - Double(i)
            let a = m.frames[i], b = m.frames[i + 1]
            let dt = b.time.timeIntervalSince(a.time) / 60
            let fwd = m.offset(minutes: dt * f, at: c), back = m.offset(minutes: -dt * (1 - f), at: c)
            // sanfte Kurve, damit der Wechsel nicht „pumpt“
            let w = f * f * (3 - 2 * f)
            return ([m.layer(a, alpha: 1 - w), m.layer(b, alpha: w)], [fwd, back], false)
        }
        let minutes = max(0, time(at: p, ts).timeIntervalSince(last.time) / 60)
        return ([m.layer(last)], [m.offset(minutes: minutes, at: c)], minutes > 1)
    }

    /// Vergangenheit: Satellitenbild. Zukunft: berechnete Wolken (Höhenwind + ICON-Bewölkung).
    private func cloudImage(_ t: Date) -> CGImage? {
        let sat = store.clouds
        guard let lastSat = sat.last else { return nil }
        if t <= lastSat.time { return (sat.last { $0.time <= t } ?? sat[0]).image }
        return (store.cloudForecast.last { $0.time <= t })?.image ?? lastSat.image
    }

    private func mapButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 22)).foregroundStyle(.white).frame(width: 54, height: 54)
        }
        .accessibilityLabel(label)
    }

    /// Uhrzeit oben links, auf 5 Minuten gerundet; in der Prognose mit Kennzeichnung
    private func timePill(_ t: Date, future: Bool) -> some View {
        let r = Date(timeIntervalSince1970: (t.timeIntervalSince1970 / 300).rounded() * 300)
        return HStack(spacing: 8) {
            Text(Fmt.hm.string(from: r)).font(.system(size: 20, weight: .semibold)).monospacedDigit()
        }
        .fixedSize()
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Capsule().fill(.ultraThinMaterial))
    }

    /// schmale Farbskala wie in Radar-Apps
    private var legend: some View {
        HStack(spacing: 8) {
            Text("Niesel").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize()
            // Farbschema „Universal Blue“ von RainViewer
            LinearGradient(colors: [Color(hex: 0xDCD2AA), Color(hex: 0x8CD2F5), Color(hex: 0x2896EB), Color(hex: 0x0F46B4),
                                    Color(hex: 0xFFC83C), Color(hex: 0xE63228), Color(hex: 0xF03CC8)], startPoint: .leading, endPoint: .trailing)
                .frame(height: 6).clipShape(Capsule())
            Text("Extrem").font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Farbskala von Niesel bis extremer Regen")
    }

    private var outlook: String {
        let points = store.nowcast.filter { $0.time >= clock.addingTimeInterval(-150) }
        guard let first = points.first, first.time.timeIntervalSince(clock) <= 300 else { return "Am Ort fehlen aktuelle Radardaten" }
        var end = first.time
        for p in points {
            if p.time.timeIntervalSince(end) > 301 { break }
            end = p.time
        }
        let sequence = points.filter { $0.time <= end }
        guard let w = RainWindow.from(sequence) else { return "Am Ort trocken bis etwa " + Fmt.hm.string(from: end) }
        let start = w.ongoing ? "Regen jetzt" : "Trocken bis ca. " + Fmt.hm.string(from: w.start) + ", dann Regen"
        let until = w.end.map { " bis ca. " + Fmt.hm.string(from: $0) } ?? " · Ende offen"
        return start + until + String(format: " · Spitze %.1f mm/h", w.peak)
    }

    private func comparison(_ t: Date) -> RegionalRain? {
        guard t >= clock.addingTimeInterval(-150) else { return nil }
        return store.regionalRain.first { $0.end >= t && $0.end.timeIntervalSince(t) < 900 }
    }

    private func selectedRain(_ t: Date) -> String {
        let stamp = Fmt.hm.string(from: t)
        guard let point = store.nowcast.first(where: { abs($0.time.timeIntervalSince(t)) <= 150 }) else {
            return stamp + " · Kein DWD-Wert am Ort"
        }
        let v = point.mmPerHour
        let label = v < Rain.limit ? "Trocken" : v < 2.5 ? "Leichter Regen" : v < 10 ? "Mäßiger Regen" : "Starker Regen"
        return stamp + " · " + label + (v >= Rain.limit ? " · " + Fmt.num(v, 1) + " mm/h" : "")
    }

    private func quality(_ t: Date) -> String {
        guard let issued = store.localRadar.map(\.issued).max(), localMode else {
            guard let m = mosaic, let last = m.frames.last else { return "Keine Radarbilder" }
            let gaps = last.tiles.count < RainViewer.rows * RainViewer.cols ? " · Lücken" : ""
            return "Europa · Stand " + Fmt.hm.string(from: last.time) + " · " + m.motionSource + gaps
        }
        let age = max(0,Int(clock.timeIntervalSince(issued)/60))
        let lead = t.timeIntervalSince(issued)/60
        let agreement = store.consensus?.hours.first { $0.time <= t && t.timeIntervalSince($0.time) < 3600 }
        let split = comparison(t).map { !$0.wet.isEmpty && !$0.dry.isEmpty }
            ?? agreement.map { $0.rainy > 0 && $0.rainy < $0.n } ?? false
        let label = age > 15 ? "veraltet" : lead <= 0 ? "Messung" : lead > 60 || split ? "unsicher" : "Kurzfristprognose"
        return "DWD · Stand vor \(age) Min. · " + label + (split ? " · Modelle uneinig" : "")
    }

    private func modelSummary(_ vote: RegionalRain) -> String {
        let count = vote.wet.count + vote.dry.count
        let names = vote.wet.isEmpty ? "" : " · " + vote.wet.joined(separator: ", ")
        return "15 Min. bis \(Fmt.hm.string(from: vote.end)) · \(vote.wet.count)/\(count) Modelle mit Regen" + names
    }

    private func panel(_ ts: [Date], t: Date, future: Bool) -> some View {
        VStack(spacing: 10) {
            VStack(spacing: 3) {
                Text(selectedRain(t)).font(.subheadline.weight(.semibold))
                Text(outlook).font(.caption)
                if let vote = comparison(t) {
                    Text(modelSummary(vote))
                        .font(.caption2).foregroundStyle(Theme.dim)
                }
                if let frame = selected, frame.time > frame.issued,
                   let point = store.nowcast.first(where: { $0.time == frame.time }),
                   let rate = store.radarHistory.rate(lead: frame.time.timeIntervalSince(frame.issued), wet: point.mmPerHour >= Rain.limit) {
                    Text(rate).font(.caption)
                }
                Text(quality(t)).font(.caption).foregroundStyle(Theme.dim)
            }.multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button {
                    if !playing && pos >= Double(ts.count - 1) { pos = 0 }
                    playing.toggle(); hold = 0
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 20))
                        .frame(width: 48, height: 48).foregroundStyle(.white)
                        .background(Circle().fill(Color.white.opacity(0.15)))
                }
                .accessibilityLabel(playing ? "Anhalten" : "Abspielen")
                VStack(alignment: .leading, spacing: 1) {
                    Text(relative(t)).font(.system(size: 20, weight: .semibold)).monospacedDigit().lineLimit(1)
                    Text(localMode ? (future ? "DWD-Prognose" : "DWD-Messung") : (future ? "Zugschätzung" : "Europa")).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { fast.toggle() } label: {
                    Text(fast ? "2×" : "1×").font(.system(size: 15, weight: .semibold)).monospacedDigit()
                        .frame(width: 44, height: 34)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .foregroundStyle(.white)
                .accessibilityLabel(fast ? "Schnell abspielen" : "Normal abspielen")
                Button { pos = Double(nowIndex); playing = false } label: {
                    Text("Jetzt").font(.system(size: 15, weight: .semibold)).fixedSize()
                        .padding(.horizontal, 12).frame(height: 34)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .foregroundStyle(Theme.accent)
            }
            if ts.count > 1 { scrubber(ts) } else {
                Text(store.loading || store.mapLoading || mosaic == nil && !store.issues.contains("Radar Europa") ? "Radar wird geladen …" : "Radar nicht erreichbar")
                    .font(.system(size: 13)).foregroundStyle(Theme.dim)
            }
            legend
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 30).fill(.ultraThinMaterial))
    }

    /// „vor 40 Min.“ / „Jetzt“ / „in 1 h 10 Min.“ – wie in Radar-Apps
    private func relative(_ t: Date) -> String {
        let last = clock
        let m = Int((t.timeIntervalSince(last) / 60 / 5).rounded()) * 5
        if m == 0 { return "Jetzt" }
        let a = abs(m)
        let text = a >= 60 ? "\(a / 60) h" + (a % 60 > 0 ? " \(a % 60) Min." : "") : "\(a) Min."
        return m < 0 ? "vor \(text)" : "in \(text)"
    }

    private func scrubber(_ ts: [Date]) -> some View {
        let n = Double(max(1, ts.count - 1))
        let nowFrac = Double(nowIndex) / n
        // Striche an vollen Stunden
        let hours: [Double] = ts.indices.dropLast().compactMap { i in
            let a = ts[i], b = ts[i + 1]
            guard let h = Fmt.calendar.dateInterval(of: .hour, for: b)?.start, h > a, h <= b else { return nil }
            return (Double(i) + h.timeIntervalSince(a) / b.timeIntervalSince(a)) / n
        }
        return VStack(spacing: 6) {
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18)).frame(height: 8)
                    Capsule().fill(Color.white.opacity(0.55)).frame(width: max(0, w * min(pos / n, nowFrac)), height: 8)
                    Hatch().stroke(Theme.accent.opacity(0.55), lineWidth: 1.5)
                        .frame(width: w * (1 - nowFrac), height: 8).clipShape(Capsule())
                        .offset(x: w * nowFrac)
                    ForEach(hours, id: \.self) { h in
                        Rectangle().fill(Color.white.opacity(0.5)).frame(width: 1, height: 14).offset(x: w * h)
                    }
                    Rectangle().fill(Theme.accent).frame(width: 2, height: 22).offset(x: w * nowFrac - 1)
                    Circle().fill(.white).frame(width: 24, height: 24).shadow(radius: 3)
                        .offset(x: w * pos / n - 12)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    playing = false; hold = 0
                    // stufenlos – auch zwischen den Bildern
                    pos = min(max(0, v.location.x / w), 1) * n
                })
            }
            .frame(height: 24)
            HStack {
                Text(Fmt.hm.string(from: ts[0]))
                Spacer()

                Text(Fmt.hm.string(from: ts[ts.count-1]))
            }
            .overlay {
                GeometryReader { geo in
                    Text("Jetzt").fontWeight(.semibold).foregroundStyle(Theme.accent)
                        .position(x: geo.size.width * min(0.78, max(0.22, nowFrac)), y: geo.size.height / 2)
                }
            }
            .font(.system(size: 12)).foregroundStyle(Theme.text2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Zeitachse")
        .accessibilityValue(relative(time(at: pos, ts)))
        .accessibilityAdjustableAction { dir in
            playing = false
            pos = dir == .increment ? min(n, pos.rounded() + 1) : max(0, pos.rounded() - 1)
        }
    }
}

/// Schraffur für den Vorhersagebereich
struct Hatch: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        var x = r.minX - r.height
        while x < r.maxX {
            p.move(to: CGPoint(x: x, y: r.maxY)); p.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            x += 6
        }
        return p
    }
}

enum Compass {
    static func name(_ deg: Double) -> String {
        let n = ["Norden", "Nordosten", "Osten", "Südosten", "Süden", "Südwesten", "Westen", "Nordwesten"]
        return n[Int(((deg + 22.5).truncatingRemainder(dividingBy: 360)) / 45) % 8]
    }
}
