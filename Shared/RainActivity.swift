import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// Live-Aktivität „Regen in … Min.“ für Sperrbildschirm und Dynamic Island
struct RainAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var start: Date
        var end: Date?
        var peak: Double      // mm/h
        var raining: Bool
        /// Regen der nächsten 60 Min. in 5-Min.-Schritten (mm/h), DWD-Radar 1 km
        var bars: [Double] = []
        var barsStart: Date = .now
    }
    var place: String
}
#endif
