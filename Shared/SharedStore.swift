import Foundation
import CoreLocation
import UIKit

/// Gemeinsamer Speicher von App und Widget (wie bei Traffic: App-Gruppe, sonst benannte Zwischenablage)
enum AppGroup {
    static let fixedID = "group.de.patrick.velosky"

    static let resolvedID: String? = {
        var candidates = provisionGroups()
        if let bid = Bundle.main.bundleIdentifier {
            let appID = bid.hasSuffix(".widget") ? String(bid.dropLast(".widget".count)) : bid
            candidates.append("group." + appID)
        }
        candidates.append(fixedID)
        return candidates.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
    }()

    static let defaults: UserDefaults = resolvedID.flatMap { UserDefaults(suiteName: $0) } ?? .standard

    static var fileURL: URL? {
        resolvedID.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }?
            .appendingPathComponent("velosky-shared.json")
    }

    private static func provisionGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>", range: start.lowerBound..<text.endIndex) else { return [] }
        let plistData = Data(text[start.lowerBound..<end.upperBound].utf8)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let ent = plist["Entitlements"] as? [String: Any],
              let groups = ent["com.apple.security.application-groups"] as? [String] else { return [] }
        return groups.filter { !$0.contains("*") }
    }
}

/// Was die App dem Widget mitgibt
struct SharedState: Codable {
    var lat: Double
    var lon: Double
    var place: String
    var threshold: Int
}

enum Shared {
    /// Neutraler Rückfall ohne Standort
    static let home = CLLocationCoordinate2D(latitude: 52.5200, longitude: 13.4050)
    private static let pbName = UIPasteboard.Name("de.patrick.velosky.share")
    private static let pbType = "de.patrick.velosky.state"

    static func write(_ s: SharedState) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        if let url = AppGroup.fileURL { try? data.write(to: url, options: .atomic) }
        AppGroup.defaults.set(data, forKey: "state")
        UIPasteboard(name: pbName, create: true)?.setData(data, forPasteboardType: pbType)
    }

    static func read() -> SharedState {
        let dec = JSONDecoder()
        if let url = AppGroup.fileURL, let d = try? Data(contentsOf: url), let s = try? dec.decode(SharedState.self, from: d) { return s }
        if let d = AppGroup.defaults.data(forKey: "state"), let s = try? dec.decode(SharedState.self, from: d) { return s }
        let isExtension = Bundle.main.bundlePath.hasSuffix(".appex")
        if !isExtension, let d = UIPasteboard(name: pbName, create: false)?.data(forPasteboardType: pbType),
           let s = try? dec.decode(SharedState.self, from: d) { return s }
        return SharedState(lat: home.latitude, lon: home.longitude, place: "Berlin", threshold: 20)
    }
}
