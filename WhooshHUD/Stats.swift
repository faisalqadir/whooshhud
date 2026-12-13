import Foundation

/// Latest values received from MyWhoosh over the Link socket.
/// Every field is optional: MyWhoosh's exact LiveStats shape is not documented,
/// so a field stays nil until a message carries it.
struct RideStats {
    var power: Double?
    var cadence: Double?
    var heartRate: Double?
    var speed: Double?
    var distance: Double?        // as sent (metres or km, see distanceKm)
    var distanceLeft: Double?    // as sent, if MyWhoosh provides it
    var routeLength: Double?     // as sent, if MyWhoosh provides it
    var elapsed: Double?         // seconds
    var gear: String?
    var gradient: Double?        // percent
    var calories: Double?
    var powerZone: String?       // MyWhoosh's own zone, if sent
    var hrZone: String?          // MyWhoosh's own zone, if sent
    var ftp: Double?             // MyWhoosh's FTP, if sent
}

enum StatsParser {
    // Lower-cased key names tried in order for each value. Keys are matched on the
    // leaf name anywhere inside the message, so {"Data":{"Power":"210"}} and
    // {"power":210} both work.
    static let powerKeys = ["power", "currentpower", "watts", "instantpower", "powerwatts"]
    static let cadenceKeys = ["cadence", "currentcadence", "rpm"]
    static let hrKeys = ["heartrate", "currentheartrate", "hr", "bpm"]
    static let speedKeys = ["speed", "currentspeed", "kph", "speedkph"]
    static let distanceKeys = ["currentdistance", "distance", "distancecovered", "ridedistance"]
    static let distanceLeftKeys = ["distanceleft", "remainingdistance", "distanceremaining", "distancetogo"]
    static let routeLengthKeys = ["routelength", "routedistance", "totalroutedistance", "eventdistance", "totaldistance"]
    static let elapsedKeys = ["totalridetime", "elapsedtime", "ridetime", "elapsed"]
    static let gearKeys = ["currentgear", "gear", "gearindex"]
    // MyWhoosh puts the road gradient (%) in live.elevation. Its grade.gradeValue sits
    // near +3 even standing still on the flat, so it is deliberately not used.
    static let gradientKeys = ["elevation", "gradient", "slope", "incline", "currentgradient"]
    static let calorieKeys = ["calories", "kcal"]
    static let powerZoneKeys = ["powerzone", "currentpowerzone", "zone"]
    static let hrZoneKeys = ["heartratezone", "hrzone", "currenthrzone"]
    static let ftpKeys = ["ftp", "userftp", "playerftp"]

    /// Applies one decoded JSON message to `s`. Returns true if any ride value changed.
    @discardableResult
    static func apply(_ json: Any, to s: inout RideStats) -> Bool {
        if let top = json as? [String: Any] {
            // MyWhoosh sends the same message shape for everything; only WriteLiveStats
            // carries real values (the others hold empty strings and junk grade numbers).
            if let type = top.first(where: { $0.key.lowercased() == "connectappsendmessagetype" })?.value as? String,
               type != "WriteLiveStats" { return false }
            // Messages about other riders also carry power/speed: ignore them.
            if let type = top.first(where: { $0.key.lowercased() == "messagetype" })?.value as? String {
                let t = type.lowercased()
                if t.contains("nearby") || t.contains("rider") || t.contains("chat") { return false }
            }
        }

        // MyWhoosh keeps the rider's numbers in fConnectAppWrite.fLiveStats. Read only
        // that object when it's there, so a same-named key elsewhere in the message
        // can never be picked up instead. Other shapes (test tools) are flattened whole.
        var flat: [String: Any] = [:]
        if let top = json as? [String: Any],
           let write = top["fConnectAppWrite"] as? [String: Any],
           let live = write["fLiveStats"] as? [String: Any] {
            flatten(live, into: &flat)
        } else {
            flatten(json, into: &flat)
        }
        if flat.isEmpty { return false }

        var changed = false
        func num(_ keys: [String]) -> Double? {
            for k in keys { if let v = flat[k], let d = toDouble(v) { return d } }
            return nil
        }
        func text(_ keys: [String]) -> String? {
            for k in keys {
                guard let v = flat[k] else { continue }
                if let d = toDouble(v) {
                    return d == d.rounded() ? String(Int(d)) : String(format: "%.1f", d)
                }
                if let str = v as? String, !str.isEmpty { return str }
            }
            return nil
        }
        func set(_ path: WritableKeyPath<RideStats, Double?>, _ keys: [String]) {
            if let v = num(keys) { s[keyPath: path] = v; changed = true }
        }
        func setText(_ path: WritableKeyPath<RideStats, String?>, _ keys: [String]) {
            if let v = text(keys) { s[keyPath: path] = v; changed = true }
        }

        set(\.power, powerKeys)
        set(\.cadence, cadenceKeys)
        set(\.heartRate, hrKeys)
        set(\.speed, speedKeys)
        set(\.distance, distanceKeys)
        set(\.distanceLeft, distanceLeftKeys)
        set(\.routeLength, routeLengthKeys)
        set(\.elapsed, elapsedKeys)
        set(\.gradient, gradientKeys)
        set(\.calories, calorieKeys)
        set(\.ftp, ftpKeys)
        setText(\.gear, gearKeys)
        setText(\.powerZone, powerZoneKeys)
        setText(\.hrZone, hrZoneKeys)
        return changed
    }

    /// Collects leaf values by lower-cased key. Arrays are skipped (they hold lists
    /// of other riders, junctions, devices). JSON embedded in a string is unpacked.
    static func flatten(_ value: Any, into flat: inout [String: Any]) {
        guard let dict = value as? [String: Any] else { return }
        for (key, v) in dict {
            let k = key.lowercased()
            if v is [String: Any] {
                flatten(v, into: &flat)
            } else if v is [Any] {
                continue
            } else if let str = v as? String,
                      str.hasPrefix("{"),
                      let data = str.data(using: .utf8),
                      let inner = try? JSONSerialization.jsonObject(with: data) {
                flatten(inner, into: &flat)
            } else if flat[k] == nil {
                flat[k] = v
            }
        }
    }

    static func toDouble(_ v: Any) -> Double? {
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.doubleValue
        }
        if let s = v as? String {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "%"))
            return Double(trimmed)
        }
        return nil
    }
}

// MARK: - Zones

struct Zone {
    let name: String
    let low: Int
    let high: Int?      // nil = open-ended
    let rgb: (Double, Double, Double)

    var range: String { high.map { "\(low)–\($0)" } ?? "\(low)+" }
}

enum Zones {
    /// Standard 7-zone power model, as % of FTP.
    static func power(_ watts: Double, ftp: Double) -> Zone? {
        guard ftp > 0 else { return nil }
        let bands: [(String, Double, (Double, Double, Double))] = [
            ("Z1", 0.00, (0.60, 0.60, 0.62)),   // recovery: grey
            ("Z2", 0.56, (0.25, 0.55, 0.95)),   // endurance: blue
            ("Z3", 0.76, (0.30, 0.78, 0.40)),   // tempo: green
            ("Z4", 0.91, (0.98, 0.82, 0.20)),   // threshold: yellow
            ("Z5", 1.06, (0.98, 0.55, 0.15)),   // VO2max: orange
            ("Z6", 1.21, (0.93, 0.25, 0.25)),   // anaerobic: red
            ("Z7", 1.51, (0.70, 0.35, 0.90)),   // neuromuscular: purple
        ]
        return pick(watts / ftp, bands: bands, scale: ftp)
    }

    /// 5 heart-rate zones, as % of max HR.
    static func heartRate(_ bpm: Double, maxHR: Double) -> Zone? {
        guard maxHR > 0 else { return nil }
        let bands: [(String, Double, (Double, Double, Double))] = [
            ("Z1", 0.00, (0.60, 0.60, 0.62)),
            ("Z2", 0.60, (0.25, 0.55, 0.95)),
            ("Z3", 0.70, (0.30, 0.78, 0.40)),
            ("Z4", 0.80, (0.98, 0.55, 0.15)),
            ("Z5", 0.90, (0.93, 0.25, 0.25)),
        ]
        return pick(bpm / maxHR, bands: bands, scale: maxHR)
    }

    private static func pick(_ ratio: Double,
                             bands: [(String, Double, (Double, Double, Double))],
                             scale: Double) -> Zone {
        var i = 0
        for (n, b) in bands.enumerated() where ratio >= b.1 { i = n }
        let low = Int((bands[i].1 * scale).rounded())
        let high = i + 1 < bands.count ? Int((bands[i + 1].1 * scale).rounded()) - 1 : nil
        return Zone(name: bands[i].0, low: low, high: high, rgb: bands[i].2)
    }
}
