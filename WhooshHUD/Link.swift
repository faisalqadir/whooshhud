import Foundation
import Network

/// Appends everything MyWhoosh sends (and what we send back) to
/// ~/Library/Logs/WhooshHUD/raw.log, so the real message format can be read
/// after a ride.
final class RawLog {
    var enabled: Bool
    let url: URL
    private let q = DispatchQueue(label: "rawlog")
    private var handle: FileHandle?
    private var writesSinceSizeCheck = 0
    private static let maxBytes: UInt64 = 20_000_000

    init(enabled: Bool) {
        self.enabled = enabled
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/WhooshHUD", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("raw.log")
    }

    func note(_ line: String) {
        guard enabled else { return }
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                                formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        write("\(stamp) \(line)\n")
    }

    private func write(_ s: String) {
        q.async {
            if self.handle == nil {
                if !FileManager.default.fileExists(atPath: self.url.path) {
                    FileManager.default.createFile(atPath: self.url.path, contents: nil)
                }
                self.handle = try? FileHandle(forWritingTo: self.url)
                self.writesSinceSizeCheck = 500    // check the size on the first write
            }
            // Start over once the log passes 20 MB (checked every 500 lines, not just at launch).
            if self.writesSinceSizeCheck >= 500, let h = self.handle {
                if ((try? h.seekToEnd()) ?? 0) > Self.maxBytes { try? h.truncate(atOffset: 0) }
                self.writesSinceSizeCheck = 0
            }
            self.writesSinceSizeCheck += 1
            if let d = s.data(using: .utf8) { try? self.handle?.write(contentsOf: d) }
        }
    }
}

/// Pretends to be the "MyWhoosh Link" companion app: listens on TCP 21587,
/// which MyWhoosh connects to, and reads its JSON messages.
final class LinkServer {
    /// MyWhoosh always uses 21587; `--port N` exists only for testing a second copy.
    static let port: UInt16 = {
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--port"), i + 1 < a.count, let p = UInt16(a[i + 1]) { return p }
        return 21587
    }()

    /// Called on the main queue with each decoded JSON message.
    var onMessage: ((Any) -> Void)?
    /// Called on the main queue: (connected, description).
    var onStatus: ((Bool, String) -> Void)?

    let log: RawLog
    private let q = DispatchQueue(label: "link")
    private var listener: NWListener?
    private var conn: NWConnection?
    private var buffer = [UInt8]()
    /// Set once a framed message has arrived on this connection. From then on the stream
    /// is known to be framed, so a stray '{' in binary data is never taken as plain JSON.
    private var framed = false

    init(log: RawLog) { self.log = log }

    func start() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!)
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.log.note("listening on port \(Self.port)")
                    self.status(false, "Waiting for MyWhoosh on port \(Self.port)")
                case .failed(let err):
                    self.log.note("listener failed: \(err)")
                    self.status(false, "Port \(Self.port) unavailable (\(err)). Is BikeControl or MyWhoosh Link running?")
                    l.cancel()
                    self.q.asyncAfter(deadline: .now() + 5) { self.start() }
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: q)
            listener = l
        } catch {
            log.note("listener error: \(error)")
            status(false, "Could not open port \(Self.port): \(error)")
            q.asyncAfter(deadline: .now() + 5) { [weak self] in self?.start() }
        }
    }

    private func accept(_ c: NWConnection) {
        conn?.cancel()
        conn = c
        buffer.removeAll()
        framed = false
        let peer = "\(c.endpoint)"
        log.note("client connected: \(peer)")
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .ready:
                self.status(true, "Connected to MyWhoosh (\(peer))")
            case .failed, .cancelled:
                if self.conn === c {
                    self.conn = nil
                    self.log.note("client disconnected: \(peer)")
                    self.status(false, "MyWhoosh disconnected. Waiting on port \(Self.port)")
                }
            default:
                break
            }
        }
        c.start(queue: q)
        receive(on: c)
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, done, err in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(contentsOf: data)
                self.drain()
            }
            if done || err != nil {
                c.cancel()
                return
            }
            self.receive(on: c)
        }
    }

    /// MyWhoosh frames every message as [1-byte type][UInt32 little-endian length][payload].
    /// Type 4 carries JSON (WriteLiveStats once a second, RequestConnectedDevices, ...);
    /// type 8 carries ~10 KB binary rider data several times a second, which is skipped.
    /// A plain JSON stream (as test tools send) is also accepted.
    private func drain() {
        while let first = buffer.first {
            if !framed, first == 0x7B || first == 0x20 || first == 0x0A || first == 0x0D || first == 0x09 {
                guard drainPlainJSON() else { return }
                continue
            }
            guard buffer.count >= 5 else { return }
            let type = buffer[0]
            let length = Int(buffer[1]) | Int(buffer[2]) << 8 | Int(buffer[3]) << 16 | Int(buffer[4]) << 24
            guard type > 0, type < 32, length > 0, length <= 8_000_000 else {
                buffer.removeFirst()                      // lost sync: slide forward a byte
                continue
            }
            guard buffer.count >= 5 + length else { return }   // wait for the rest of the frame
            let payload = Array(buffer[5..<(5 + length)])
            buffer.removeFirst(5 + length)
            framed = true
            handleFrame(type: type, payload: payload)
        }
    }

    private func handleFrame(type: UInt8, payload: [UInt8]) {
        guard payload.first == 0x7B else {
            binaryFrames += 1
            return
        }
        var end = payload.count
        while end > 0, [0x00, 0x0A, 0x0D, 0x20, 0x09].contains(payload[end - 1]) { end -= 1 }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(payload[0..<end])) else {
            if type == 4 { log.note("!!! type 4 frame of \(payload.count) bytes is not valid JSON") }
            else { binaryFrames += 1 }
            return
        }
        deliver(obj)
    }

    /// Brace-matches one JSON object at the start of the buffer.
    /// Returns false when more data is needed.
    private func drainPlainJSON() -> Bool {
        if buffer[0] != 0x7B { buffer.removeFirst(); return true }   // whitespace between objects
        var depth = 0, inString = false, escaped = false
        for i in 0..<buffer.count {
            let b = buffer[i]
            if inString {
                if escaped { escaped = false }
                else if b == 0x5C { escaped = true }
                else if b == 0x22 { inString = false }
                continue
            }
            if b == 0x22 { inString = true }
            else if b == 0x7B { depth += 1 }
            else if b == 0x7D {
                depth -= 1
                if depth == 0 {
                    let slice = Data(buffer[0...i])
                    buffer.removeFirst(i + 1)
                    if let obj = try? JSONSerialization.jsonObject(with: slice) { deliver(obj) }
                    else { log.note("!!! could not decode JSON object") }
                    return true
                }
            }
        }
        if buffer.count > 1_000_000 { buffer.removeAll() }
        return false
    }

    private var binaryFrames = 0
    private var lastSummary = Date()

    private func deliver(_ obj: Any) {
        logMessage(obj)
        DispatchQueue.main.async { self.onMessage?(obj) }
    }

    /// Keeps raw.log small: one compact line per live-stats message, everything
    /// unusual in full, the routine device poll and binary frames only as counts.
    private func logMessage(_ obj: Any) {
        guard log.enabled, let d = obj as? [String: Any] else { return }
        let type = d["connectAppSendMessageType"] as? String ?? (d["MessageType"] as? String ?? "?")
        if Date().timeIntervalSince(lastSummary) > 60 {
            log.note("(\(binaryFrames) binary frames in the last minute)")
            binaryFrames = 0
            lastSummary = Date()
        }
        if type == "RequestConnectedDevices" { return }
        func compact(_ v: Any) -> String {
            guard JSONSerialization.isValidJSONObject(v),
                  let data = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]) else { return "\(v)" }
            return String(decoding: data, as: UTF8.self)
        }
        if type == "WriteLiveStats", let w = d["fConnectAppWrite"] as? [String: Any] {
            var line: [String: Any] = [:]
            line["live"] = w["fLiveStats"]
            line["grade"] = w["fWriteGrade"]
            log.note("<<< WriteLiveStats \(compact(line))")
        } else {
            // Never write MyWhoosh's session identifier to disk.
            var safe = d
            for key in d.keys where key.lowercased().contains("auth") || key.lowercased().contains("token") {
                safe[key] = "<redacted>"
            }
            log.note("<<< \(type) \(compact(safe))")
        }
    }

    var isConnected: Bool { q.sync { conn != nil } }

    private func status(_ connected: Bool, _ text: String) {
        DispatchQueue.main.async { self.onStatus?(connected, text) }
    }
}
