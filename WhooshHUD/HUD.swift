import AppKit
import SwiftUI

/// Everything the bar shows. Updated on the main thread.
final class HUDModel: ObservableObject {
    @Published var stats = RideStats()
    @Published var connected = false
    @Published var stale = true
    @Published var statusText = "Starting…"
    @Published var showHelp = false        // "How to connect" steps expanded under the bar
    @Published var linkIP: String?         // address MyWhoosh is calling for Link, once seen
    @Published var routed = false          // that address has been routed to this Mac
    @Published var hrSeen = false          // MyWhoosh sends HR 0 with no strap: hide until real
    var onRoute: (() -> Void)?             // asks for the admin password and adds the route
    @Published var power3s: Double?        // average of the last 3 one-second samples
    @Published var climbedM: Double = 0    // altitude gained this ride, metres
    @Published var ftp: Double
    @Published var maxHR: Double
    @Published var targetKm: Double
    @Published var scale: Double
    var lastUpdate: Date?
    private var distanceInMetres: Bool?
    private var powerSamples: [(time: Date, watts: Double)] = []
    private var lastClimbKm: Double?
    private var lastElapsed: Double?

    private let d = UserDefaults.standard

    init() {
        ftp = d.double(forKey: "ftp")
        maxHR = d.double(forKey: "maxHR")
        targetKm = d.double(forKey: "targetKm")
        scale = d.object(forKey: "scale") as? Double ?? 1.0
    }

    func save() {
        d.set(ftp, forKey: "ftp")
        d.set(maxHR, forKey: "maxHR")
        d.set(targetKm, forKey: "targetKm")
        d.set(scale, forKey: "scale")
    }

    func ingest(_ json: Any) {
        var s = stats
        guard StatsParser.apply(json, to: &s) else { return }
        // If MyWhoosh reports its own FTP and none is set here, use it.
        if ftp == 0, let f = s.ftp, f > 0 { ftp = f; save() }
        stats = s
        if let h = s.heartRate, h > 0 { hrSeen = true }
        let now = Date()
        // This message's own values, so a field it leaves out isn't reused from before.
        var fresh = RideStats()
        StatsParser.apply(json, to: &fresh)
        accumulateClimb(fresh)
        lastUpdate = now
        stale = false
        // MyWhoosh sends power once a second, so "3 s power" is the mean of the
        // last three samples (ignoring any older than 4 s, e.g. after a dropout).
        if let p = s.power {
            powerSamples.append((now, p))
            powerSamples.removeAll { now.timeIntervalSince($0.time) > 4 }
            if powerSamples.count > 3 { powerSamples.removeFirst(powerSamples.count - 3) }
            power3s = powerSamples.map(\.watts).reduce(0, +) / Double(powerSamples.count)
        }
    }

    /// MyWhoosh sends no "elevation gained", so add it up here: each new stretch of
    /// distance ridden uphill adds distance × gradient. Distance, not time, so a burst
    /// of delayed messages after a network hiccup still counts correctly. Gradients
    /// under 0.3% are ignored: flat roads wobble by ±0.2% and would add up falsely.
    /// Starts again at 0 when the ride timer or distance goes back (a new ride).
    private func accumulateClimb(_ msg: RideStats) {
        if let e = msg.elapsed {
            if let last = lastElapsed, e < last { climbedM = 0; lastClimbKm = nil }
            lastElapsed = e
        }
        guard let km = km(msg.distance) else { return }
        defer { lastClimbKm = km }
        guard let prev = lastClimbKm else { return }
        let delta = km - prev
        if delta < 0 { climbedM = 0; return }                    // new ride
        guard delta < 1, let g = msg.gradient, g > 0.3 else { return }  // skip jumps and descents
        climbedM += delta * 1000 * g / 100
    }

    func tick() {
        let isStale = lastUpdate.map { Date().timeIntervalSince($0) > 3 } ?? true
        if isStale != stale { stale = isStale }
    }

    // MARK: derived values

    /// MyWhoosh may send metres or km. Values over 400 can only be metres for a
    /// trainer ride; once seen, stick with metres for the session.
    func km(_ raw: Double?) -> Double? {
        guard let raw else { return nil }
        if raw > 400 { distanceInMetres = true }
        return (distanceInMetres ?? false) ? raw / 1000 : raw
    }

    var distanceKm: Double? { km(stats.distance) }

    var distanceLeftKm: Double? {
        if let left = km(stats.distanceLeft) { return max(0, left) }
        if let total = km(stats.routeLength), let done = distanceKm, total > done { return total - done }
        if targetKm > 0, let done = distanceKm { return max(0, targetKm - done) }
        return nil
    }

    /// Zone from 3 s power, so the colour doesn't flicker on every pedal-stroke spike.
    var powerZone: Zone? { (power3s ?? stats.power).flatMap { Zones.power($0, ftp: ftp) } }
    var hrZone: Zone? { stats.heartRate.flatMap { Zones.heartRate($0, maxHR: maxHR) } }
}

// MARK: - Views

private let tileFill = Color(white: 0.16).opacity(0.94)

private func fmt(_ v: Double?, _ decimals: Int = 0) -> String {
    guard let v else { return "--" }
    return String(format: "%.\(decimals)f", v)
}

private func clock(_ secs: Double?) -> String {
    guard let secs, secs >= 0 else { return "0:00" }
    let t = Int(secs)
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60)
                     : String(format: "%d:%02d", t / 60, t % 60)
}

private extension Zone {
    var color: Color { Color(red: rgb.0, green: rgb.1, blue: rgb.2) }
}

struct Tile<Value: View>: View {
    let s: Double
    let width: Double
    let caption: String
    var captionColor: Color = .white.opacity(0.75)
    var accent: Color?
    @ViewBuilder let value: () -> Value

    var body: some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            Text(caption)
                .font(.system(size: 13 * s, weight: .semibold))
                .foregroundColor(captionColor)
                .lineLimit(1)
            value()
        }
        .padding(.horizontal, 12 * s)
        .padding(.vertical, 7 * s)
        .frame(width: width * s, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8 * s).fill(tileFill))
        .overlay(alignment: .leading) {
            if let accent {
                RoundedRectangle(cornerRadius: 2 * s).fill(accent).frame(width: 4 * s).padding(.vertical, 7 * s)
            }
        }
    }
}

struct BigValue: View {
    let s: Double
    let text: String
    var symbol: String?
    var unit: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6 * s) {
            Text(text)
                .font(.system(size: 34 * s, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let symbol {
                Image(systemName: symbol).font(.system(size: 21 * s, weight: .semibold)).foregroundColor(.white)
            }
            if let unit {
                Text(unit).font(.system(size: 16 * s, weight: .medium)).foregroundColor(.white.opacity(0.85))
            }
        }
    }
}

struct HUDView: View {
    @ObservedObject var m: HUDModel

    var body: some View {
        let s = m.scale
        let st = m.stats
        let pz = m.powerZone
        let hz = m.hrZone

        // A tile only appears once MyWhoosh actually sends its value, so a ride without
        // a heart-rate strap (or before the first message) shows no empty tiles.
        VStack(alignment: .leading, spacing: 4 * s) {
            HStack(spacing: 6 * s) {
                if m.distanceKm != nil {
                    Tile(s: s, width: 150, caption: m.distanceLeftKm.map { String(format: "%.1f km left", $0) } ?? "Distance") {
                        BigValue(s: s, text: fmt(m.distanceKm, 1), unit: "km")
                    }
                }
                if m.hrSeen {
                    Tile(s: s, width: 150,
                         caption: hz.map { "\($0.name) (\($0.range))" } ?? st.hrZone.map { "Zone \($0)" } ?? (m.maxHR > 0 ? "Heart rate" : "HR · set max HR"),
                         captionColor: hz?.color ?? .white.opacity(0.75), accent: hz?.color) {
                        BigValue(s: s, text: fmt(st.heartRate), symbol: "heart")
                    }
                }
                if st.power != nil {
                    Tile(s: s, width: 212,
                         caption: pz.map { "\($0.name) (\($0.range))" } ?? st.powerZone.map { "Zone \($0)" } ?? (m.ftp > 0 ? "Power" : "Power · set FTP"),
                         captionColor: pz?.color ?? .white.opacity(0.75), accent: pz?.color) {
                        HStack(alignment: .lastTextBaseline, spacing: 12 * s) {
                            BigValue(s: s, text: fmt(st.power), symbol: "bolt.fill")
                            VStack(alignment: .leading, spacing: 0) {
                                Text("3s")
                                    .font(.system(size: 11 * s, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.6))
                                Text(fmt(m.power3s))
                                    .font(.system(size: 22 * s, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundColor(.white.opacity(0.9))
                            }
                        }
                    }
                }
                if st.cadence != nil {
                    Tile(s: s, width: 130, caption: "Cadence") {
                        BigValue(s: s, text: fmt(st.cadence), symbol: "arrow.triangle.2.circlepath")
                    }
                }
                if let g = st.gradient {
                    Tile(s: s, width: 130, caption: "Gradient") {
                        BigValue(s: s, text: String(format: "%+.1f", g), unit: "%")
                    }
                    Tile(s: s, width: 130, caption: "Climbed") {
                        BigValue(s: s, text: fmt(m.climbedM), symbol: "arrow.up.right", unit: "m")
                    }
                }
                if let gear = st.gear {
                    Tile(s: s, width: 110, caption: "Gear") {
                        BigValue(s: s, text: gear)
                    }
                }
                if st.speed != nil {
                    Tile(s: s, width: 130, caption: clock(st.elapsed)) {
                        BigValue(s: s, text: fmt(st.speed, 1), unit: "KPH")
                    }
                }
            }
            if !m.connected {
                HStack(spacing: 8 * s) {
                    Circle().fill(Color.orange).frame(width: 8 * s, height: 8 * s)
                    Text(m.statusText)
                        .font(.system(size: 12 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.9))
                        .lineLimit(1)
                    Button(m.showHelp ? "Hide steps" : "How to connect") { m.showHelp.toggle() }
                        .buttonStyle(PillButton(s: s))
                }
                .padding(.leading, 4 * s)
                if m.showHelp { ConnectSteps(m: m, s: s) }
            }
        }
        .padding(8 * s)
        .background(RoundedRectangle(cornerRadius: 14 * s).fill(Color.black.opacity(m.connected ? 0.35 : 0.6)))
        .opacity(m.connected && !m.stale ? 1 : 0.9)
        .fixedSize()
    }
}

struct PillButton: ButtonStyle {
    let s: Double
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12 * s, weight: .semibold))
            .foregroundColor(prominent ? .black : .white)
            .padding(.horizontal, 10 * s).padding(.vertical, 3 * s)
            .background(Capsule().fill(prominent ? Color.white : Color.white.opacity(configuration.isPressed ? 0.35 : 0.2)))
    }
}

/// The steps for pointing MyWhoosh's Link connection at this Mac, shown under the bar
/// while it isn't connected. Step 3 turns into a button once the address is known.
struct ConnectSteps: View {
    @ObservedObject var m: HUDModel
    let s: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8 * s) {
            Text("Connect WhooshHUD to MyWhoosh")
                .font(.system(size: 15 * s, weight: .bold))
                .foregroundColor(.white)
            step(1, "Open the MyWhoosh Link app on your phone once, signed in to the same account, then close it.",
                 "MyWhoosh asks its servers where Link is, and they remember the phone's address.")
            step(2, "Start a ride in MyWhoosh on this Mac.",
                 "MyWhoosh then keeps trying to reach Link at that address.")
            HStack(alignment: .top, spacing: 10 * s) {
                number(3)
                VStack(alignment: .leading, spacing: 4 * s) {
                    if let ip = m.linkIP {
                        Text(m.routed ? "\(ip) is routed to this Mac. MyWhoosh retries every few seconds."
                                      : "MyWhoosh is calling Link at \(ip). Route it to this Mac:")
                            .font(.system(size: 13 * s, weight: .medium)).foregroundColor(.white)
                        Button(m.routed ? "Route again…" : "Route \(ip) to this Mac…") { m.onRoute?() }
                            .buttonStyle(PillButton(s: s, prominent: !m.routed))
                        Text("Asks for your Mac's password. It adds the address to this Mac only, and a restart removes it.")
                            .font(.system(size: 11 * s)).foregroundColor(.white.opacity(0.65))
                    } else {
                        Text("Waiting to see which address MyWhoosh calls…")
                            .font(.system(size: 13 * s, weight: .medium)).foregroundColor(.white)
                        Text("A button to route it to this Mac appears here once it does.")
                            .font(.system(size: 11 * s)).foregroundColor(.white.opacity(0.65))
                    }
                }
            }
            step(4, "If macOS asks whether WhooshHUD may accept incoming connections, choose Allow.",
                 "The bar fills in within a few seconds. After a restart of the Mac, repeat step 3.")
        }
        .padding(12 * s)
        .frame(width: 520 * s, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10 * s).fill(Color(white: 0.12).opacity(0.95)))
    }

    private func number(_ n: Int) -> some View {
        Text("\(n)")
            .font(.system(size: 12 * s, weight: .bold)).foregroundColor(.black)
            .frame(width: 20 * s, height: 20 * s)
            .background(Circle().fill(Color.white))
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10 * s) {
            number(n)
            VStack(alignment: .leading, spacing: 2 * s) {
                Text(title).font(.system(size: 13 * s, weight: .medium)).foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.system(size: 11 * s)).foregroundColor(.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Floating panel

final class HUDPanel: NSPanel {
    init(model: HUDModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 90),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        // Show on every Space, including full-screen Netflix/Chrome/Safari.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true

        let host = NSHostingView(rootView: HUDView(m: model))
        host.sizingOptions = [.intrinsicContentSize, .minSize, .maxSize]
        contentView = host

        if !setFrameUsingName("WhooshHUD") { resetPosition() }
        setFrameAutosaveName("WhooshHUD")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Shown on right-click (or Control-click) anywhere on the bar, so the
    /// settings are reachable even when the menu-bar icon is hidden by the notch.
    var contextMenu: NSMenu?

    override func sendEvent(_ event: NSEvent) {
        let wantsMenu = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        if wantsMenu, let menu = contextMenu, let view = contentView {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
            return
        }
        super.sendEvent(event)
    }

    func resetPosition() {
        guard let screen = NSScreen.main else { return }
        let size = contentView?.fittingSize ?? frame.size
        let vf = screen.visibleFrame
        setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 8))
    }
}
