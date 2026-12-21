import CryptoKit
import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

/// One screen item for the web remote: an option or a line of text on the Mac screen, with its
/// place on the picture (0 to 1 across and down).
struct WebRemoteItem: Codable, Identifiable, Equatable {
    let id: Int
    let label: String
    let spoken: String
    let kind: String
    let x: Double
    let y: Double
}

/// What the web remote page shows as text and buttons.
struct WebRemoteState {
    let running: Bool
    let line: String
    let items: [WebRemoteItem]
    let voiceOverOn: Bool
    let armed: [String]
    let voiceOverKeyOn: Bool
    /// 1.7.0: the Agent switch, whether the agent is working, and the last answer.
    let agentOn: Bool
    let agentBusy: Bool
    let lastAnswer: String
}

/// A small web server for iPad Safari on the same Wi-Fi. It serves one page with the live Mac
/// picture, the Mac screen text and options as buttons, a few keys, a text box, live Mac sound
/// and the iPad vault. Every visit needs the PIN from Settings. The listener binds only to this
/// iPhone's Wi-Fi address, never to the open internet.
final class VibeWebRemote: ObservableObject {
    static let shared = VibeWebRemote()
    static let port: UInt16 = 8765

    @Published private(set) var running = false
    @Published private(set) var address: String?
    @Published private(set) var statusLine = "Web remote is off."
    @Published private(set) var inUse = false

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.andrew.developeros.webremote")
    private var listening = false
    private var idleTimer: Timer?
    private var lastUsed = Date.distantPast
    /// True after the page stopped reaching the iPhone, until it comes back.
    private var pageLost = false
    // Live Mac sound for one page at a time (1.3.0).
    private var audioClient: NWConnection?
    private var audioTimer: DispatchSourceTimer?

    private init() {}

    var isEnabled: Bool { VibeSettings.webRemoteOn }

    // MARK: Start and stop

    func setEnabled(_ on: Bool) {
        VibeSettings.webRemoteOn = on
        if on {
            start()
        } else {
            stop("Web remote is off.")
        }
    }

    func start() {
        guard !listening else { return }
        if VibeSettings.webPIN.count < 4 {
            VibeSettings.webPIN = String(format: "%06d", Int.random(in: 0...999999))
        }
        guard let ip = Self.wifiIPv4(), let port = NWEndpoint.Port(rawValue: Self.port) else {
            DispatchQueue.main.async {
                self.running = false
                self.address = nil
                self.statusLine = "Web remote needs Wi-Fi. Join a Wi-Fi network first."
            }
            return
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        // Bind only to this iPhone's Wi-Fi address, so nothing on the open internet can reach it.
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(ip), port: port)
        do {
            let newListener = try NWListener(using: params)
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.listening = true
                    DispatchQueue.main.async {
                        self?.running = true
                        self?.address = "http://\(ip):\(Self.port)/"
                        self?.statusLine = "Web remote is on at \(ip) port \(Self.port)."
                    }
                case .failed(let error), .waiting(let error):
                    DispatchQueue.main.async {
                        self?.running = false
                        self?.address = nil
                        self?.statusLine = "Web remote could not start: \(error.localizedDescription)"
                    }
                case .cancelled:
                    self?.listening = false
                default:
                    break
                }
            }
            listener = newListener
            newListener.start(queue: queue)
        } catch {
            DispatchQueue.main.async {
                self.running = false
                self.address = nil
                self.statusLine = "Web remote could not start: \(error.localizedDescription)"
            }
        }
    }

    func stop(_ line: String = "Web remote is off.") {
        listening = false
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in self?.closeAudioClient() }
        DispatchQueue.main.async {
            let wasInUse = self.inUse
            let wasLost = self.pageLost
            self.running = false
            self.address = nil
            self.inUse = false
            self.pageLost = false
            self.statusLine = line
            self.idleTimer?.invalidate()
            self.idleTimer = nil
            if wasLost {
                VibeSession.shared.webRemoteNote("The web remote stopped. The iPad page lost the connection to the iPhone.")
            } else if wasInUse {
                VibeSession.shared.webRemoteNote("The web remote stopped.")
            }
        }
    }

    /// The iPhone's Wi-Fi address (en0), or nil when it is not on Wi-Fi.
    static func wifiIPv4() -> String? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
        defer { freeifaddrs(addresses) }
        var fallback: String?
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let sock = entry.pointee.ifa_addr, sock.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name == "en0" || name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sock, socklen_t(sock.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                guard !ip.isEmpty else { continue }
                if name == "en0" { return ip }
                fallback = ip
            }
        }
        return fallback
    }

    // MARK: Activity line

    private func noteActivity() {
        DispatchQueue.main.async {
            self.lastUsed = Date()
            if !self.inUse {
                self.inUse = true
                if self.pageLost {
                    self.pageLost = false
                    VibeSession.shared.webRemoteNote("The iPad web page reached the iPhone again.")
                } else {
                    VibeSession.shared.webRemoteNote("The web remote is being used.")
                }
            }
            if self.idleTimer == nil {
                self.idleTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    // The page polls about once a second. Six seconds with no request means it lost the phone.
                    if Date().timeIntervalSince(self.lastUsed) > 8 {
                        self.idleTimer?.invalidate()
                        self.idleTimer = nil
                        if self.inUse {
                            self.inUse = false
                            self.pageLost = true
                            VibeSession.shared.webRemoteNote("The iPad page lost the connection to the iPhone, or the page was closed. Check that both devices are on the same Wi-Fi.")
                        }
                    }
                }
            }
        }
    }

    // MARK: Connections and HTTP

    private struct Request {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let bodyData: Data

        var body: String { String(data: bodyData, encoding: .utf8) ?? "" }

        var form: [String: String] {
            var out: [String: String] = [:]
            for pair in body.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let keyPart = kv.first else { continue }
                let key = String(keyPart).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(keyPart)
                let raw = kv.count > 1 ? String(kv[1]) : ""
                let value = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw
                out[key] = value
            }
            return out
        }

        var cookies: [String: String] {
            var out: [String: String] = [:]
            for part in (headers["cookie"] ?? "").components(separatedBy: ";") {
                let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 { out[kv[0]] = kv[1] }
            }
            return out
        }
    }

    private static func decodeQuery(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in raw.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let keyPart = kv.first else { continue }
            let key = String(keyPart).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(keyPart)
            let value = kv.count > 1 ? String(kv[1]) : ""
            out[key] = value.removingPercentEncoding ?? value
        }
        return out
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var all = buffer
            if let data { all.append(data) }
            if let request = Self.parse(all) {
                self.route(request, connection: connection)
                return
            }
            if all.count > 4_000_000 || isComplete || error != nil {
                connection.cancel()
                return
            }
            self.receive(connection, buffer: all)
        }
    }

    private static func parse(_ data: Data) -> Request? {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data.subdata(in: 0..<headerEnd.lowerBound), encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        guard length >= 0, length <= 4_000_000 else { return nil }
        let start = headerEnd.upperBound
        guard data.count - start >= length else { return nil }
        let bodyData = data.subdata(in: start..<(start + length))
        var path = target
        var query: [String: String] = [:]
        if let mark = target.firstIndex(of: "?") {
            path = String(target[..<mark])
            query = decodeQuery(String(target[target.index(after: mark)...]))
        }
        return Request(method: method, path: path, query: query, headers: headers, bodyData: bodyData)
    }

    private func respond(_ connection: NWConnection, status: Int, contentType: String, body: Data, extra: [String] = []) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 204: reason = "No Content"
        case 303: reason = "See Other"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 404: reason = "Not Found"
        default: reason = "OK"
        }
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n"
        for item in extra { head += item + "\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        connection.send(content: out, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func json(_ connection: NWConnection, _ object: [String: Any], status: Int = 200) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        respond(connection, status: status, contentType: "application/json", body: data)
    }

    private func route(_ request: Request, connection: NWConnection) {
        if request.path == "/favicon.ico" {
            respond(connection, status: 204, contentType: "image/x-icon", body: Data())
            return
        }
        let pin = VibeSettings.webPIN
        let authed = pin.count >= 4 && request.cookies["vibe_remote"] == pin

        if request.path == "/login" {
            if request.method == "POST" {
                let given = (request.form["pin"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if pin.count >= 4, given == pin {
                    let cookie = "vibe_remote=\(pin); Path=/; Max-Age=604800; HttpOnly; SameSite=Strict"
                    respond(connection, status: 303, contentType: "text/html; charset=utf-8", body: Data(), extra: ["Location: /", "Set-Cookie: \(cookie)"])
                } else {
                    respond(connection, status: 200, contentType: "text/html; charset=utf-8", body: Data(Self.loginHTML(wrong: true).utf8))
                }
            } else if authed {
                respond(connection, status: 303, contentType: "text/html; charset=utf-8", body: Data(), extra: ["Location: /"])
            } else {
                respond(connection, status: 200, contentType: "text/html; charset=utf-8", body: Data(Self.loginHTML(wrong: false).utf8))
            }
            return
        }

        // Every visit without the PIN cookie is refused, including the vault, the picture and the sound.
        guard authed else {
            if request.path == "/" || request.path == "/index.html" {
                respond(connection, status: 200, contentType: "text/html; charset=utf-8", body: Data(Self.loginHTML(wrong: false).utf8))
            } else {
                respond(connection, status: 401, contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"pin\"}".utf8))
            }
            return
        }

        noteActivity()

        if request.path == "/audio.ws" {
            let key = request.headers["sec-websocket-key"] ?? ""
            guard request.headers["upgrade"]?.lowercased() == "websocket", !key.isEmpty else {
                respond(connection, status: 400, contentType: "text/plain; charset=utf-8", body: Data("WebSocket upgrade needed.".utf8))
                return
            }
            openAudioSocket(connection, key: key)
            return
        }

        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            respond(connection, status: 200, contentType: "text/html; charset=utf-8", body: Data(Self.pageHTML.utf8))
        case ("GET", "/state.json"):
            Task { [weak self] in
                let state = await VibeSession.shared.webRemoteState()
                let object: [String: Any] = [
                    "running": state.running,
                    "line": state.line,
                    "voiceOverOn": state.voiceOverOn,
                    "returnLineBreak": VibeSettings.returnSendsLineBreak,
                    "armed": state.armed,
                    "voiceOverKey": state.voiceOverKeyOn,
                    "agentOn": state.agentOn,
                    "agentBusy": state.agentBusy,
                    "lastAnswer": state.lastAnswer,
                    "items": state.items.map { item -> [String: Any] in
                        ["i": item.id, "label": item.label, "spoken": item.spoken, "kind": item.kind]
                    }
                ]
                let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
                self?.respond(connection, status: 200, contentType: "application/json", body: data)
            }
        case ("GET", "/frame.jpg"):
            Task { [weak self] in
                if let data = await self?.frameJPEG() {
                    self?.respond(connection, status: 200, contentType: "image/jpeg", body: data)
                } else {
                    self?.respond(connection, status: 404, contentType: "text/plain; charset=utf-8", body: Data("The Mac is not showing a picture.".utf8))
                }
            }
        case ("POST", "/click"):
            let form = request.form
            let index = form["index"].flatMap { Int($0) }
            let x = form["x"].flatMap { Double($0) }
            let y = form["y"].flatMap { Double($0) }
            let right = (form["right"] ?? "") == "1"
            Task { [weak self] in
                var result: [String: Any] = ["ok": false, "error": "That click had no place on the Mac screen."]
                if let index {
                    result = await VibeSession.shared.webRemoteClick(index: index)
                } else if let x, let y {
                    result = await VibeSession.shared.webRemoteClick(x: x, y: y, right: right)
                }
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        // MARK: Agent on the page (1.7.0). Behind the same PIN check as every route above.
        case ("POST", "/agent"):
            let text = request.form["text"] ?? ""
            Task { [weak self] in
                let result = await MainActor.run { VibeSession.shared.webRemoteAgentAsk(text) }
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        case ("POST", "/stop"):
            Task { [weak self] in
                let result = await MainActor.run { VibeSession.shared.webRemoteStopAgent() }
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        case ("POST", "/key"):
            let name = request.form["key"] ?? ""
            Task { [weak self] in
                let result = await MainActor.run { VibeSession.shared.webRemoteKey(name) }
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        case ("POST", "/type"):
            let text = request.form["text"] ?? ""
            // No "return" field: the Type button follows the Settings switch. return=1 is the
            // page's separate Return button: it always presses Return in the Mac once.
            let rawReturn = request.form["return"]
            let wantReturn: Bool? = rawReturn == "1" ? true : (rawReturn == "0" ? false : nil)
            Task { [weak self] in
                let result = await MainActor.run { VibeSession.shared.webRemoteType(text, pressReturn: wantReturn) }
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        case ("POST", "/modifier"):
            let name = request.form["name"] ?? ""
            Task { [weak self] in
                let result = await MainActor.run { VibeSession.shared.webRemoteModifier(name) }
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        case ("POST", "/vo"):
            let raw = request.form["on"] ?? ""
            let want: Bool? = raw == "1" ? true : (raw == "0" ? false : nil)
            Task { [weak self] in
                let result = await MainActor.run { VibeSession.shared.webRemoteVoiceOverKey(want) }
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        case ("POST", "/touch"):
            let raw = request.form["ev"] ?? ""
            let ts = UInt32(max(0, Double(request.form["ts"] ?? "") ?? 0))
            let frame = (request.form["frame"] ?? "1") == "1"
            var events: [(id: Int32, phase: Int32, x: Int32, y: Int32)] = []
            for part in raw.split(separator: ";") {
                let n = part.split(separator: ",").compactMap { Double($0) }
                guard n.count == 4 else { continue }
                events.append((Int32(n[0]), Int32(n[1]), Int32(n[2]), Int32(n[3])))
            }
            guard !events.isEmpty || frame else {
                json(connection, ["ok": false, "error": "The trackpad sent no finger data."], status: 400)
                return
            }
            Task { [weak self] in
                let result = await MainActor.run { VibeSession.shared.webRemoteTouch(events: events, ts: ts, frame: frame) }
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        case ("POST", "/pointer"):
            let form = request.form
            let action = form["action"] ?? ""
            let dx = Double(form["dx"] ?? "") ?? 0
            let dy = Double(form["dy"] ?? "") ?? 0
            let button = Int(form["button"] ?? "") ?? 0
            Task { [weak self] in
                let result = await MainActor.run { VibeSession.shared.webRemotePointer(action: action, dx: dx, dy: dy, button: button) }
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        // MARK: iPad vault (1.3.0). Every route here is behind the PIN check above.
        case ("GET", "/vault.json"):
            Task { [weak self] in
                let object = await MainActor.run { VibeVault.shared.json() }
                self?.json(connection, object)
            }
        case ("GET", "/vault/out"):
            let job = request.query["job"] ?? ""
            let index = Int(request.query["index"] ?? "") ?? -1
            Task { [weak self] in
                let info = await MainActor.run { VibeVault.shared.outFile(job: job, index: index) }
                guard let self else { return }
                guard let info else {
                    self.json(connection, ["ok": false, "error": "missing"], status: 404)
                    return
                }
                self.sendFile(connection, url: info.url, size: info.size)
            }
        case ("POST", "/vault/done"):
            let job = request.query["job"] ?? ""
            let index = Int(request.query["index"] ?? "") ?? -1
            let size = Int64(request.query["size"] ?? "") ?? -1
            let hash = request.query["hash"] ?? ""
            Task { [weak self] in
                let ok = await MainActor.run { VibeVault.shared.completeOut(job: job, index: index, size: size, hash: hash) }
                self?.json(connection, ["ok": ok], status: ok ? 200 : 400)
            }
        case ("POST", "/vault/in"):
            let job = request.query["job"] ?? ""
            let index = Int(request.query["index"] ?? "") ?? -1
            let offset = Int64(request.query["offset"] ?? "") ?? -1
            let chunk = request.bodyData
            Task { [weak self] in
                let result = await VibeVault.shared.receiveChunk(job: job, index: index, offset: offset, data: chunk)
                self?.json(connection, result, status: (result["ok"] as? Bool) == true ? 200 : 400)
            }
        case ("POST", "/vault/fail"):
            let job = request.query["job"] ?? ""
            let index = Int(request.query["index"] ?? "") ?? -1
            let why = request.query["why"] ?? "the file is missing"
            Task { [weak self] in
                await MainActor.run { VibeVault.shared.failBack(job: job, index: index, why: why) }
                self?.json(connection, ["ok": true])
            }
        case ("POST", "/vault/report"):
            let body = request.bodyData
            Task { [weak self] in
                if let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
                    await MainActor.run { VibeVault.shared.report(json: object) }
                    self?.json(connection, ["ok": true])
                } else {
                    self?.json(connection, ["ok": false], status: 400)
                }
            }
        default:
            respond(connection, status: 404, contentType: "text/plain; charset=utf-8", body: Data("Not found".utf8))
        }
    }

    private func frameJPEG() async -> Data? {
        let size = await MainActor.run { VibeSession.shared.webFrameSize() }
        guard let size else { return nil }
        let width = size.width, height = size.height
        return await Task.detached(priority: .utility) { () -> Data? in
            guard let image = MacPreview.capture(width: width, height: height) else { return nil }
            return UIImage(cgImage: image).jpegData(compressionQuality: 0.6)
        }.value
    }

    // MARK: Sending a vault file to the page

    private func sendFile(_ connection: NWConnection, url: URL, size: Int64) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            json(connection, ["ok": false, "error": "missing"], status: 404)
            return
        }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(size)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { try? handle.close(); connection.cancel(); return }
            self.sendNext(connection, handle: handle)
        })
    }

    private func sendNext(_ connection: NWConnection, handle: FileHandle) {
        let chunk = (try? handle.read(upToCount: 262144)) ?? nil
        guard let chunk, !chunk.isEmpty else {
            try? handle.close()
            connection.cancel()
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.sendNext(connection, handle: handle)
        })
    }

    // MARK: Live Mac sound over a WebSocket (1.3.0)

    private static func webSocketAccept(_ key: String) -> String {
        let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data((key + magic).utf8))
        return Data(digest).base64EncodedString()
    }

    private func openAudioSocket(_ connection: NWConnection, key: String) {
        closeAudioClient()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(Self.webSocketAccept(key))\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        audioClient = connection
        VibeAudioTap.enable(true)
        let tap = VibeAudioTap()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.04, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self, weak connection] in
            guard let self, let connection else { return }
            if let pcm = tap.nextChunk(), !pcm.isEmpty {
                self.sendWS(connection, payload: pcm, opcode: 0x2)
            }
        }
        audioTimer = timer
        timer.resume()
        receiveSocket(connection)
    }

    /// Reads from the page so a closed tab or Stop is noticed. Frames from the page are ignored.
    private func receiveSocket(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            guard let self else { return }
            if isComplete || error != nil {
                if self.audioClient === connection { self.closeAudioClient() }
                return
            }
            self.receiveSocket(connection)
        }
    }

    private func closeAudioClient() {
        audioTimer?.cancel()
        audioTimer = nil
        if let client = audioClient {
            client.cancel()
            audioClient = nil
        }
        VibeAudioTap.enable(false)
    }

    private func sendWS(_ connection: NWConnection, payload: Data, opcode: UInt8) {
        var frame = Data()
        frame.append(0x80 | opcode)
        let n = payload.count
        if n < 126 {
            frame.append(UInt8(n))
        } else if n <= 65535 {
            frame.append(126)
            frame.append(UInt8((n >> 8) & 0xff))
            frame.append(UInt8(n & 0xff))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(n) >> UInt64(shift)) & 0xff))
            }
        }
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { _ in })
    }

    // MARK: Pages

    private static func loginHTML(wrong: Bool) -> String {
        let message = wrong ? "Wrong PIN. Try again." : "Enter the PIN from Settings on the iPhone."
        return #"""
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <title>Developer OS remote PIN</title>
        <style>
        :root{color-scheme:dark}
        body{margin:0;background:#070f1d;color:#f5f7fc;font-family:-apple-system,system-ui,sans-serif;font-size:20px}
        main{max-width:520px;margin:0 auto;padding:24px}
        h1{font-size:24px}
        p{line-height:1.4}
        label{display:block;margin:18px 0 6px;font-weight:700}
        input{font:inherit;color:#f5f7fc;background:#0c182c;border:1px solid rgba(255,255,255,.35);border-radius:14px;min-height:56px;padding:8px 14px;width:100%;box-sizing:border-box}
        button{font:inherit;font-weight:700;color:#fff;background:#a31426;border:0;border-radius:14px;min-height:56px;padding:10px 18px;margin-top:16px;width:100%}
        .msg{color:#ff8a94;font-weight:700}
        .note{color:#9fb0cc;font-size:16px}
        </style></head>
        <body><main>
        <h1>Developer OS web remote</h1>
        <p id="msg" class="msg" role="alert">\#(message)</p>
        <form method="post" action="/login">
        <label for="pin">PIN</label>
        <input id="pin" name="pin" type="text" inputmode="numeric" pattern="[0-9]*" autocomplete="off" autocapitalize="off" autocorrect="off" aria-label="Remote PIN">
        <button type="submit" aria-label="Open the Mac remote">Open the Mac remote</button>
        </form>
        <p class="note">The PIN is in Developer OS Settings on the iPhone, under Web remote. This page works only on the same Wi-Fi as the iPhone. Your iPad keeps the PIN in a cookie, so you enter it once.</p>
        </main></body></html>
        """#
    }

    static let pageHTML = #"""
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <title>Developer OS remote</title>
    <style>
    :root{color-scheme:dark}
    body{margin:0;background:#070f1d;color:#f5f7fc;font-family:-apple-system,system-ui,sans-serif;font-size:18px}
    main{max-width:1000px;margin:0 auto;padding:14px}
    h1{font-size:22px;margin:6px 0}
    h2{font-size:19px;margin:22px 0 6px}
    h3{font-size:16px;margin:12px 0 4px}
    p{margin:8px 0}
    .status{color:#ff8a94;font-weight:700}
    .lost{color:#ffcf5c;font-weight:700;min-height:0}
    .note{color:#9fb0cc;font-size:15px;line-height:1.4}
    #screenWrap{display:block;background:#000;border:1px solid rgba(255,255,255,.3);border-radius:14px;overflow:hidden;touch-action:none;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;-webkit-user-drag:none}
    #screenWrap.live{border-color:#ff5662;box-shadow:0 0 0 3px rgba(255,86,98,.45)}
    #screen{display:block;width:100%;height:auto;min-height:140px;background:#000;pointer-events:none;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;-webkit-user-drag:none}
    #screenState{font-weight:700;color:#f5f7fc}
    #agentSwitch{font-weight:700;color:#ffd479}
    button{font:inherit;font-weight:700;color:#fff;background:#142742;border:1px solid rgba(255,255,255,.3);border-radius:12px;min-height:54px;padding:10px 14px;margin:4px;cursor:pointer}
    button:active{background:#a31426}
    button.primary{background:#a31426}
    .row{display:flex;flex-wrap:wrap;gap:2px;margin:6px 0}
    #items{display:flex;flex-direction:column;gap:6px;margin-top:8px}
    #items button{width:100%;text-align:left;margin:0}
    .kind{display:block;font-size:12px;font-weight:700;color:#9fb0cc;letter-spacing:.04em;text-transform:uppercase}
    input{font:inherit;color:#f5f7fc;background:#0c182c;border:1px solid rgba(255,255,255,.35);border-radius:12px;min-height:54px;padding:8px 12px;min-width:0;flex:1}
    .box{display:flex;gap:8px;align-items:center;margin:8px 0;flex-wrap:wrap}
    #vaultFile{flex:1 1 100%}
    #vaultList{list-style:none;padding-left:0;margin:6px 0}
    #vaultList li{padding:8px 0;border-bottom:1px solid rgba(255,255,255,.15);line-height:1.5}
    #vaultList button{margin:6px 0 0 0}
    #pad{width:100%;height:56vh;min-height:300px;box-sizing:border-box;background:#0c182c;border:1px solid rgba(255,255,255,.35);border-radius:18px;touch-action:none;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;display:flex;align-items:center;justify-content:center;text-align:center;padding:14px;color:#9fb0cc;font-size:16px;line-height:1.5;overflow:hidden}
    #pad.live{border-color:#ff5662;background:#122a4a}
    #voKeyBtn{width:100%;margin:6px 0;min-height:64px;font-size:20px}
    #padState{font-weight:700;color:#f5f7fc}
    #modState{font-weight:700;color:#ffd479}
    </style></head>
    <body><main>
    <h1>Developer OS remote</h1>
    <p id="status" class="status" role="status" aria-live="assertive">Connecting to the iPhone.</p>
    <p id="lost" class="lost" role="alert"></p>
    <p class="note">This page is the full Mac remote. The live Mac screen picture is also a trackpad. Use the trackpad or the picture, the Mac VoiceOver key, the keys and function keys, the text box, the agent box and the Mac screen buttons. Mac sound and Mac VoiceOver speech play here when you tap Play Mac sound. Sound also plays on the iPhone.</p>

    <h2>Mac VoiceOver key</h2>
    <button type="button" id="voKeyBtn" aria-pressed="false" aria-label="Mac VoiceOver key, off. Double tap to turn it on.">Mac VoiceOver key, off</button>
    <p id="voState" role="status" aria-live="assertive">Mac VoiceOver key off. Trackpad gestures do not hold Control and Option.</p>
    <p class="note">When the Mac VoiceOver key is on, Control and Option stay held down in the Mac. One finger move on the trackpad or on the Mac screen picture reads, swipes left and right move between items, swipes up and down choose a setting, and a double tap activates. Turn it on and off here as often as you need; the phone's Mac VoiceOver key shows the same state.</p>

    <h2>Mac trackpad</h2>
    <div id="pad" role="application" aria-roledescription="trackpad" aria-label="Mac trackpad. One finger moves the pointer. Tap clicks. Two-finger tap right-clicks. Two-finger drag scrolls. Press and hold then move drags.">Mac trackpad.<br>One finger move: move the pointer.<br>Tap: click.<br>Two-finger tap: right click.<br>Two-finger drag: scroll.<br>Press and hold, then move: drag.<br>Double tap, then move: drag. Tap once to let go.</div>
    <p id="padState" role="status" aria-live="polite">Ready.</p>
    <p class="note">Gestures on the trackpad: one finger move moves the Mac pointer. Tap once to click. Two-finger tap is a right click. Two-finger drag scrolls. Press and hold, then move, drags. Double tap, then move, drags; tap once to let go. The Mac screen picture below works as a trackpad too: drag on the picture to move the pointer, tap the picture to click at that point, two-finger tap the picture to right-click there, and two-finger drag the picture to scroll. With the Mac VoiceOver key on, the trackpad and the picture drive Mac VoiceOver. With iPad VoiceOver off, the trackpad area and the picture receive these touches directly. With iPad VoiceOver on, Safari uses one-finger and two-finger swipes for VoiceOver itself, so use the VoiceOver pad controls below, the screen text buttons, the agent buttons and the other buttons; those work with VoiceOver on and off.</p>
    <h3>VoiceOver pad controls</h3>
    <div class="row" role="group" aria-label="VoiceOver pad controls">
    <button type="button" data-pad="left" aria-label="Move the Mac pointer left">Pointer left</button>
    <button type="button" data-pad="right" aria-label="Move the Mac pointer right">Pointer right</button>
    <button type="button" data-pad="up" aria-label="Move the Mac pointer up">Pointer up</button>
    <button type="button" data-pad="down" aria-label="Move the Mac pointer down">Pointer down</button>
    <button type="button" data-pad="click" class="primary" aria-label="Click in the Mac">Click</button>
    <button type="button" data-pad="rightclick" aria-label="Right click in the Mac">Right click</button>
    <button type="button" data-pad="scrollup" aria-label="Scroll up in the Mac">Scroll up</button>
    <button type="button" data-pad="scrolldown" aria-label="Scroll down in the Mac">Scroll down</button>
    </div>

    <h2>Typing and keys</h2>
    <p class="note">Use the iPad keyboard in the text box, then double tap Type or Return. The text goes to the Mac and the text box clears after it. Esc, Tab, Delete, the arrows and the function keys F1 to F12 are buttons below. For a shortcut, double tap a modifier key first (Command, Option, Control or Shift). It turns on and says its state, the next key, function key or typed text sends with it, then it turns off. For example, double tap Control, then double tap F2 to send Control and F2.</p>
    <p class="note" id="typeNote" role="status">Type sends your text into the Mac, then presses Return once. Return does the same. The text box clears after each.</p>
    <div class="box"><input id="typeBox" type="text" inputmode="text" autocomplete="off" autocapitalize="off" autocorrect="off" aria-label="Text to type into the Mac"><button type="button" id="typeBtn" class="primary" aria-label="Type. Types your text, then presses Return in the Mac.">Type</button><button type="button" id="returnTypeBtn" aria-label="Return. Types your text, then presses Return in the Mac.">Return</button></div>
    <h3>Modifier keys</h3>
    <div class="row" role="group" aria-label="Modifier keys">
    <button type="button" data-mod="command" data-label="Command" aria-pressed="false" aria-label="Command, off. Double tap to arm it for the next key.">Command off</button>
    <button type="button" data-mod="option" data-label="Option" aria-pressed="false" aria-label="Option, off. Double tap to arm it for the next key.">Option off</button>
    <button type="button" data-mod="control" data-label="Control" aria-pressed="false" aria-label="Control, off. Double tap to arm it for the next key.">Control off</button>
    <button type="button" data-mod="shift" data-label="Shift" aria-pressed="false" aria-label="Shift, off. Double tap to arm it for the next key.">Shift off</button>
    </div>
    <p id="modState" role="status" aria-live="assertive"></p>
    <div class="row" role="group" aria-label="Mac keys">
    <button type="button" data-key="esc" aria-label="Escape">Esc</button>
    <button type="button" data-key="tab" aria-label="Tab">Tab</button>
    <button type="button" data-key="return" aria-label="Return">Return</button>
    <button type="button" data-key="delete" aria-label="Delete (backspace)">Delete</button>
    <button type="button" data-key="forwarddelete" aria-label="Forward Delete">Fwd Delete</button>
    <button type="button" data-key="space" aria-label="Space">Space</button>
    <button type="button" data-key="left" aria-label="Left arrow">←</button>
    <button type="button" data-key="up" aria-label="Up arrow">↑</button>
    <button type="button" data-key="down" aria-label="Down arrow">↓</button>
    <button type="button" data-key="right" aria-label="Right arrow">→</button>
    </div>
    <h3>Function keys</h3>
    <div class="row" role="group" aria-label="Function keys">
    <button type="button" data-key="f1" aria-label="F1">F1</button>
    <button type="button" data-key="f2" aria-label="F2">F2</button>
    <button type="button" data-key="f3" aria-label="F3">F3</button>
    <button type="button" data-key="f4" aria-label="F4">F4</button>
    <button type="button" data-key="f5" aria-label="F5">F5</button>
    <button type="button" data-key="f6" aria-label="F6">F6</button>
    <button type="button" data-key="f7" aria-label="F7">F7</button>
    <button type="button" data-key="f8" aria-label="F8">F8</button>
    <button type="button" data-key="f9" aria-label="F9">F9</button>
    <button type="button" data-key="f10" aria-label="F10">F10</button>
    <button type="button" data-key="f11" aria-label="F11">F11</button>
    <button type="button" data-key="f12" aria-label="F12">F12</button>
    </div>

    <h2>Mac screen trackpad</h2>
    <p class="note">The live Mac screen picture below is also a trackpad. Drag on the picture to move the Mac pointer as a trackpad move. Tap the picture to click at that point. Two-finger tap the picture to right-click there. Two-finger drag the picture to scroll. With the Mac VoiceOver key on, the same touches on the picture drive Mac VoiceOver, like an iPad screen: one finger reads, swipes move, double tap activates. Press and hold the picture, then move, to drag.</p>
    <a id="screenWrap" href="#" role="button" aria-roledescription="trackpad" aria-label="Live Mac screen trackpad. The Mac screen picture is a trackpad. Drag to move the Mac pointer. Tap to click at that point. Two-finger tap to right-click there. Two-finger drag to scroll. With the Mac VoiceOver key on, one finger reads, swipes move and double tap activates."><img id="screen" alt="Live Mac screen, also a trackpad" src="/frame.jpg" draggable="false"></a>
    <p id="screenState" role="status" aria-live="polite">Ready.</p>

    <h2>Agent</h2>
    <p id="agentSwitch" role="status" class="note">Checking the Agent switch.</p>
    <p class="note">Ask the agent to do something in the Mac. With Agent on, the request goes to the same agent as the iPhone chat, and the answer appears here and in the iPhone chat. With Agent off, the agent will not touch the Mac. You control it. The Agent switch is in Settings on the iPhone.</p>
    <div class="box"><input id="agentBox" type="text" autocomplete="off" autocapitalize="sentences" aria-label="Ask the agent to do something in the Mac"><button type="button" id="agentSendBtn" class="primary" aria-label="Send. Sends your request to the agent.">Send</button></div>
    <div class="row" role="group" aria-label="Agent controls">
    <button type="button" id="agentReadBtn" aria-label="Read last answer from the agent">Read last answer</button>
    <button type="button" id="agentStopBtn" aria-label="Stop the agent's running job">Stop</button>
    </div>
    <p id="agentState" role="status" aria-live="assertive"></p>
    <p id="agentAnswer" class="note" aria-label="Last agent answer"></p>

    <h2>Screen text and options</h2>
    <div id="items" role="group" aria-label="Screen text and options"></div>

    <h2>Mac sound on this iPad</h2>
    <p id="audioState" role="status" aria-live="polite">Mac sound is stopped.</p>
    <div class="row" role="group" aria-label="Mac sound controls">
    <button type="button" id="audioPlay" class="primary" aria-label="Play Mac sound on this iPad">Play Mac sound</button>
    <button type="button" id="audioStop" aria-label="Stop Mac sound on this iPad">Stop</button>
    </div>
    <p class="note">With iPad VoiceOver, swipe to Play Mac sound and double tap. Keep this page open. Swipe to Stop and double tap to end it. Mac sound and Mac VoiceOver speech both play here. iPad VoiceOver may talk over the Mac sound; lower or pause iPad VoiceOver speech with the rotor if needed.</p>

    <h2>iPad vault</h2>
    <p class="note">The iPad vault keeps files on this iPad instead of the iPhone. Files you move from the iPhone appear here. Each file has a Download button. Safari saves downloads in Files, under Downloads.</p>
    <p id="vaultFree" role="status">Checking free space on this iPad page.</p>
    <p class="note" id="vaultMsg" role="status" aria-live="polite"></p>
    <div class="box"><input id="vaultFile" type="file" multiple aria-label="Choose files on this iPad to upload to the iPad vault"><button type="button" id="vaultUpload" class="primary" aria-label="Upload the chosen files to the iPad vault">Upload to iPad vault</button></div>
    <h3>Files in the iPad vault</h3>
    <ol id="vaultList" aria-label="Files in the iPad vault"><li>The iPad vault is empty.</li></ol>
    <p class="note">This page is on your local Wi-Fi only. The PIN is kept in a cookie on this iPad. Every vault request also needs the PIN.</p>
    </main>
    <script>
    var statusEl=document.getElementById('status');
    var lostEl=document.getElementById('lost');
    var img=document.getElementById('screen');
    var wrap=document.getElementById('screenWrap');
    var itemsEl=document.getElementById('items');
    var typeBox=document.getElementById('typeBox');
    var lastSig='';
    var padStateEl=document.getElementById('padState');
    var modStateEl=document.getElementById('modState');
    var voStateEl=document.getElementById('voState');
    var voKeyBtn=document.getElementById('voKeyBtn');
    var typeNoteEl=document.getElementById('typeNote');
    var typeBtnEl=document.getElementById('typeBtn');
    var screenStateEl=document.getElementById('screenState');
    var agentSwitchEl=document.getElementById('agentSwitch');
    var agentBox=document.getElementById('agentBox');
    var agentSendBtn=document.getElementById('agentSendBtn');
    var agentReadBtn=document.getElementById('agentReadBtn');
    var agentStopBtn=document.getElementById('agentStopBtn');
    var agentStateEl=document.getElementById('agentState');
    var agentAnswerEl=document.getElementById('agentAnswer');
    var typeLineShown=null;
    function showTypeLine(on){
      if(!on){
        typeNoteEl.textContent='Type sends your text into the Mac with no Return. Return sends your text, then presses Return once. The text box clears after each.';
        typeBtnEl.setAttribute('aria-label','Type. Types your text into the Mac with no Return.');
      } else {
        typeNoteEl.textContent='Type sends your text into the Mac, then presses Return once. Return does the same. The text box clears after each.';
        typeBtnEl.setAttribute('aria-label','Type. Types your text, then presses Return in the Mac.');
      }
    }
    function say(t){statusEl.textContent=t;}
    function padSay(t){padStateEl.textContent=t;say(t);}
    function sayMod(t){modStateEl.textContent=t;say(t);}
    var lost=false,lastReach=Date.now();
    function lostLine(){return 'The page lost the iPhone. Check that both devices are on the same Wi-Fi and the web remote is on.';}
    function networkFail(){
      if(!lost){lost=true;say(lostLine());}
      if(lostEl){lostEl.textContent=lostLine();}
    }
    function reached(){
      lastReach=Date.now();
      if(lost){
        lost=false;
        if(lostEl){lostEl.textContent='';}
        say('The page reached the iPhone again.');
      }
    }
    setInterval(function(){if(Date.now()-lastReach>4500){networkFail();}},1000);
    function post(path,body){
      return fetch(path,{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:body})
        .then(function(r){reached();if(r.status===401){location.href='/';return null;}return r.json().catch(function(){return {ok:false,error:'The iPhone sent an answer I could not read.'};});})
        .catch(function(){networkFail();return null;});
    }

    // Mac screen picture and buttons. Keyboard and iPad VoiceOver activation of the picture
    // (a click event with no touch) clicks at that point; real touches use the picture trackpad below.
    function clickAt(ev){
      var rect=img.getBoundingClientRect();
      var x=(ev.clientX-rect.left)/rect.width;
      var y=(ev.clientY-rect.top)/rect.height;
      if(!(x>0&&x<1&&y>0&&y<1)){x=0.5;y=0.5;}
      post('/click','x='+x.toFixed(4)+'&y='+y.toFixed(4)).then(function(res){
        if(res&&res.ok){scrSay('Clicked at '+Math.round(x*100)+' percent across and '+Math.round(y*100)+' percent down.');}
        else if(res){scrSay(res.error||'The click did nothing on the Mac.');}
      });
    }
    wrap.addEventListener('click',function(ev){ev.preventDefault();clickAt(ev);});
    function buildItems(list){
      itemsEl.innerHTML='';
      list.forEach(function(it){
        var b=document.createElement('button');
        b.type='button';
        b.setAttribute('aria-label',(it.kind==='option'?'Option ':'Screen text ')+it.label+'. Double tap to click it in the Mac.');
        var k=document.createElement('span');k.className='kind';k.textContent=(it.kind==='option'?'Option':'Screen text');
        var t=document.createElement('span');t.textContent=it.label;
        b.appendChild(k);b.appendChild(t);
        b.addEventListener('click',function(){
          post('/click','index='+it.i).then(function(res){
            if(res&&res.ok){say('Clicked '+it.label+'.');}
            else if(res){say(res.error||('Clicking '+it.label+' did nothing on the Mac.'));}
          });
        });
        itemsEl.appendChild(b);
      });
    }

    // Mac VoiceOver key and armed modifiers.
    var armedNow=[];
    function paintMods(){
      document.querySelectorAll('[data-mod]').forEach(function(b){
        var label=b.getAttribute('data-label');
        var on=armedNow.indexOf(label)>=0;
        b.setAttribute('aria-pressed',on?'true':'false');
        b.setAttribute('aria-label',label+(on?', on. Double tap to turn it off.':', off. Double tap to arm it for the next key.'));
        b.textContent=label+(on?' on':' off');
        if(on){b.classList.add('primary');}else{b.classList.remove('primary');}
      });
    }
    var voShown=false;
    function showVo(on,line){
      voShown=on;
      voKeyBtn.setAttribute('aria-pressed',on?'true':'false');
      voKeyBtn.setAttribute('aria-label',on?'Mac VoiceOver key, on. Double tap to turn it off.':'Mac VoiceOver key, off. Double tap to turn it on.');
      voKeyBtn.textContent=on?'Mac VoiceOver key, on':'Mac VoiceOver key, off';
      if(on){voKeyBtn.classList.add('primary');}else{voKeyBtn.classList.remove('primary');}
      if(line){voStateEl.textContent=line;}
      else{voStateEl.textContent=on?'Mac VoiceOver key on. Trackpad gestures now control Mac VoiceOver.':'Mac VoiceOver key off. Trackpad gestures do not hold Control and Option.';}
    }
    voKeyBtn.addEventListener('click',function(){
      post('/vo','').then(function(res){
        if(res&&res.ok){showVo(res.on,res.line);say(res.line);}
        else if(res){say(res.error||'The Mac VoiceOver key did not change.');}
      });
    });
    document.querySelectorAll('[data-mod]').forEach(function(b){
      var name=b.getAttribute('data-mod');
      b.addEventListener('click',function(){
        post('/modifier','name='+encodeURIComponent(name)).then(function(res){
          if(res&&res.ok){armedNow=res.armed||[];paintMods();sayMod(res.line);}
          else if(res){sayMod(res.error||'That modifier key did nothing.');}
        });
      });
    });

    // Keys and typing.
    document.querySelectorAll('[data-key]').forEach(function(b){
      b.addEventListener('click',function(){
        var k=b.getAttribute('data-key');
        post('/key','key='+encodeURIComponent(k)).then(function(res){
          if(res&&res.ok){
            if(res.armed){armedNow=res.armed;paintMods();}
            say(res.line||('Sent '+k+' to the Mac.'));
          } else if(res){say(res.error||('The '+k+' key did nothing on the Mac.'));}
        });
      });
    });
    function typeSend(withReturn){
      var t=typeBox.value;
      if(!t){say('Type some text in the text box first.');return;}
      // Type sends no return field, so it follows the phone's Return key sends line breaks switch.
      // Return sends return=1, so it always types the text and presses Return in the Mac.
      post('/type','text='+encodeURIComponent(t)+(withReturn?'&return=1':'')).then(function(res){
        if(res&&res.ok){typeBox.value='';armedNow=[];paintMods();say(res.line||'Typed into the Mac.');}
        else if(res){say(res.error||'The text did not reach the Mac.');}
      });
    }
    document.getElementById('typeBtn').addEventListener('click',function(){typeSend(false);});
    document.getElementById('returnTypeBtn').addEventListener('click',function(){typeSend(true);});
    typeBox.addEventListener('keydown',function(ev){if(ev.key==='Enter'){document.getElementById('typeBtn').click();}});

    // Mac trackpad: raw fingers go to the Mac's own Magic Trackpad device. The Mac moves the
    // pointer, scrolls with two fingers, and takes Mac VoiceOver gestures.
    var pad=document.getElementById('pad');
    var SENSOR_W=8134,SENSOR_H=5206;
    var padFingers={},padLast={},padFree=[1,2,3,4,5];
    var padStart=0,padTravel=0,padMost=0,padHolding=false,padDragArmed=false,padLastTapEnd=0,padHoldTimer=null;
    var padBatch=[],padFrame=false,padTs=0,padSending=false,padErrorShown=false,padFlushTimer=null;
    function padSensor(clientX,clientY){
      var rect=pad.getBoundingClientRect();
      var w=Math.max(rect.width,1),h=Math.max(rect.height,1);
      var scale=Math.min(SENSOR_W/w,SENSOR_H/h);
      var x=(clientX-rect.left-w/2)*scale+SENSOR_W/2;
      var y=(clientY-rect.top-h/2)*scale+SENSOR_H/2;
      return [Math.round(Math.max(0,Math.min(SENSOR_W,x))),Math.round(Math.max(0,Math.min(SENSOR_H,y)))];
    }
    function padQueue(id,phase,x,y,frame){
      padBatch.push(id+','+phase+','+x+','+y);
      if(frame){padFrame=true;}
      padTs=Math.round(performance.now());
      if(!padFlushTimer){padFlushTimer=setTimeout(padFlush,28);}
    }
    function padFailed(msg){
      if(!padErrorShown){padErrorShown=true;padSay(msg);}
    }
    function padFlush(){
      padFlushTimer=null;
      if(padSending){padFlushTimer=setTimeout(padFlush,16);return;}
      if(!padBatch.length&&!padFrame){return;}
      var evs=padBatch.join(';');padBatch=[];var frame=padFrame?1:0;padFrame=false;
      var body='ev='+encodeURIComponent(evs)+'&ts='+padTs+'&frame='+frame;
      padSending=true;
      fetch('/touch',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:body})
        .then(function(r){reached();if(r.status===401){location.href='/';return null;}return r.json();})
        .then(function(res){
          padSending=false;
          if(res&&res.ok===false){padFailed(res.error||'The trackpad gesture did not reach the Mac.');}
          else if(res){padErrorShown=false;}
          if(padBatch.length||padFrame){padFlushTimer=setTimeout(padFlush,12);}
        })
        .catch(function(){padSending=false;networkFail();});
    }
    function padCancelHold(){if(padHoldTimer){clearTimeout(padHoldTimer);padHoldTimer=null;}}
    function padArmHold(){
      padCancelHold();
      padHoldTimer=setTimeout(function(){
        padHoldTimer=null;
        if(Object.keys(padFingers).length===1&&padTravel<8){
          padHolding=true;
          post('/pointer','action=down&button=0');
          padSay('Dragging. Move one finger, then lift to let go.');
        }
      },420);
    }
    function padButtonUp(){
      if(padHolding){padHolding=false;post('/pointer','action=up&button=0');}
      if(padDragArmed){padDragArmed=false;post('/pointer','action=up&button=0');}
    }
    pad.addEventListener('touchstart',function(ev){
      ev.preventDefault();
      var any=Object.keys(padFingers).length===0;
      if(any){padStart=performance.now();padTravel=0;padMost=0;}
      for(var i=0;i<ev.changedTouches.length;i++){
        var t=ev.changedTouches[i];
        if(padFingers[t.identifier]!==undefined||!padFree.length){continue;}
        var id=padFree.shift();padFingers[t.identifier]=id;
        padLast[t.identifier]=[t.clientX,t.clientY];
        var p=padSensor(t.clientX,t.clientY);
        padQueue(id,0,p[0],p[1],false);
      }
      var count=Object.keys(padFingers).length;
      padMost=Math.max(padMost,count);
      pad.classList.add('live');
      if(count>=2){
        padCancelHold();
        padButtonUp();
      } else if(count===1){
        padArmHold();
      }
    },{passive:false});
    pad.addEventListener('touchmove',function(ev){
      ev.preventDefault();
      for(var i=0;i<ev.changedTouches.length;i++){
        var t=ev.changedTouches[i];var id=padFingers[t.identifier];
        if(id===undefined){continue;}
        var prev=padLast[t.identifier];
        if(prev){padTravel+=Math.abs(t.clientX-prev[0])+Math.abs(t.clientY-prev[1]);}
        padLast[t.identifier]=[t.clientX,t.clientY];
        var p=padSensor(t.clientX,t.clientY);
        padQueue(id,1,p[0],p[1],true);
      }
      if(padTravel>=8&&!padHolding){padCancelHold();}
    },{passive:false});
    function padEnd(ev){
      ev.preventDefault();
      var lifted=[];
      for(var i=0;i<ev.changedTouches.length;i++){
        var t=ev.changedTouches[i];var id=padFingers[t.identifier];
        if(id===undefined){continue;}
        lifted.push(id);
        padQueue(id,2,0,0,false);
        delete padFingers[t.identifier];delete padLast[t.identifier];
        if(padFree.indexOf(id)<0){padFree.push(id);padFree.sort(function(a,b){return a-b;});}
      }
      if(!lifted.length){return;}
      if(Object.keys(padFingers).length>0){return;}
      pad.classList.remove('live');
      padCancelHold();
      var now=performance.now();
      var quick=(now-padStart)<300;
      var still=padTravel<8;
      var wasHolding=padHolding,wasArmed=padDragArmed;
      if(wasHolding){padHolding=false;post('/pointer','action=up&button=0');}
      else if(wasArmed&&quick&&still){padDragArmed=false;post('/pointer','action=up&button=0');padLastTapEnd=0;padSay('Stopped dragging.');}
      else if(quick&&still){
        if(padMost===1){
          if(padLastTapEnd&&(now-padLastTapEnd)<350){
            padDragArmed=true;
            post('/pointer','action=down&button=0');
            padSay('Dragging. Move one finger, then tap once to let go.');
            padLastTapEnd=0;
          } else {
            post('/pointer','action=click&button=0').then(function(res){
              if(res&&res.ok){padSay('Clicked.');}
              else if(res){padFailed(res.error||'The click did nothing on the Mac.');}
            });
            padLastTapEnd=now;
          }
        } else if(padMost===2){
          post('/pointer','action=rightclick&button=0').then(function(res){
            if(res&&res.ok){padSay('Right-clicked.');}
            else if(res){padFailed(res.error||'The right click did nothing on the Mac.');}
          });
          padLastTapEnd=0;
        } else {padLastTapEnd=0;}
      } else {
        padLastTapEnd=0;
      }
      padMost=0;padTravel=0;
    }
    pad.addEventListener('touchend',padEnd,{passive:false});
    pad.addEventListener('touchcancel',padEnd,{passive:false});

    // Mac screen picture trackpad (1.7.0). With the Mac VoiceOver key off, a drag on the picture
    // moves the Mac pointer, a tap clicks at that point, a two-finger tap right-clicks there,
    // a two-finger drag scrolls and press-and-hold then move drags. With the Mac VoiceOver key on,
    // raw fingers go to the Mac's Magic Trackpad device like the big trackpad, so the picture
    // works like an iPad screen: one finger reads, swipes move, double tap activates.
    var scrFingers={},scrLast={},scrFree=[1,2,3,4,5];
    var scrMost=0,scrTravel=0,scrStart=0,scrHolding=false,scrRaw=false,scrStartPt=null;
    var scrHoldTimer=null,scrMoveAcc=[0,0],scrMoveTimer=null,scrScrollAcc=[0,0],scrScrollTimer=null;
    var scrErrorShown=false;
    function scrSay(t){if(screenStateEl){screenStateEl.textContent=t;}say(t);}
    function scrFailed(msg){if(!scrErrorShown){scrErrorShown=true;scrSay(msg);}}
    function scrPoint(clientX,clientY){
      var rect=img.getBoundingClientRect();
      var w=Math.max(rect.width,1),h=Math.max(rect.height,1);
      return [Math.max(0,Math.min(1,(clientX-rect.left)/w)),Math.max(0,Math.min(1,(clientY-rect.top)/h))];
    }
    function scrSensor(clientX,clientY){
      var rect=img.getBoundingClientRect();
      var w=Math.max(rect.width,1),h=Math.max(rect.height,1);
      var scale=Math.min(SENSOR_W/w,SENSOR_H/h);
      var x=(clientX-rect.left-w/2)*scale+SENSOR_W/2;
      var y=(clientY-rect.top-h/2)*scale+SENSOR_H/2;
      return [Math.round(Math.max(0,Math.min(SENSOR_W,x))),Math.round(Math.max(0,Math.min(SENSOR_H,y)))];
    }
    function scrCancelHold(){if(scrHoldTimer){clearTimeout(scrHoldTimer);scrHoldTimer=null;}}
    function scrPointerMove(dx,dy){
      scrMoveAcc[0]+=dx;scrMoveAcc[1]+=dy;
      if(!scrMoveTimer){scrMoveTimer=setTimeout(scrFlushMove,30);}
    }
    function scrFlushMove(){
      scrMoveTimer=null;
      var dx=Math.max(-190,Math.min(190,Math.round(scrMoveAcc[0])));
      var dy=Math.max(-190,Math.min(190,Math.round(scrMoveAcc[1])));
      scrMoveAcc=[0,0];
      if(dx===0&&dy===0){return;}
      post('/pointer','action=move&dx='+dx+'&dy='+dy+'&button=0').then(function(res){
        if(res&&res.ok){scrErrorShown=false;}
        else if(res){scrFailed(res.error||'The pointer move did not reach the Mac.');}
      });
    }
    function scrScroll(dx,dy){
      scrScrollAcc[0]+=dx;scrScrollAcc[1]+=dy;
      if(!scrScrollTimer){scrScrollTimer=setTimeout(scrFlushScroll,30);}
    }
    function scrFlushScroll(){
      scrScrollTimer=null;
      var dx=Math.max(-40,Math.min(40,Math.round(scrScrollAcc[0])));
      var dy=Math.max(-40,Math.min(40,Math.round(scrScrollAcc[1])));
      scrScrollAcc=[0,0];
      if(dx===0&&dy===0){return;}
      post('/pointer','action=scroll&dx='+dx+'&dy='+dy+'&button=0').then(function(res){
        if(res&&res.ok){scrErrorShown=false;}
        else if(res){scrFailed(res.error||'The scroll did not reach the Mac.');}
      });
    }
    function scrRelease(id){
      if(scrFree.indexOf(id)<0){scrFree.push(id);scrFree.sort(function(a,b){return a-b;});}
    }
    function scrEnd(ev){
      ev.preventDefault();
      if(scrRaw){
        var lifted=0;
        for(var i=0;i<ev.changedTouches.length;i++){
          var t=ev.changedTouches[i];var id=scrFingers[t.identifier];
          if(id===undefined){continue;}
          padQueue(id,2,0,0,false);
          delete scrFingers[t.identifier];delete scrLast[t.identifier];
          scrRelease(id);lifted++;
        }
        if(lifted&&Object.keys(scrFingers).length===0){scrRaw=false;wrap.classList.remove('live');}
        return;
      }
      for(var j=0;j<ev.changedTouches.length;j++){
        var u=ev.changedTouches[j];
        delete scrFingers[u.identifier];delete scrLast[u.identifier];
      }
      if(Object.keys(scrFingers).length>0){return;}
      wrap.classList.remove('live');
      scrCancelHold();
      var now=performance.now();
      var quick=(now-scrStart)<300;
      var still=scrTravel<16;
      var pt=scrStartPt||[0.5,0.5];
      if(scrHolding){
        scrHolding=false;post('/pointer','action=up&button=0');scrSay('Let go in the Mac.');
      } else if(quick&&still){
        if(scrMost===1){
          post('/click','x='+pt[0].toFixed(4)+'&y='+pt[1].toFixed(4)).then(function(res){
            if(res&&res.ok){scrSay('Clicked at '+Math.round(pt[0]*100)+' percent across and '+Math.round(pt[1]*100)+' percent down.');}
            else if(res){scrFailed(res.error||'The click did nothing on the Mac.');}
          });
        } else if(scrMost===2){
          post('/click','x='+pt[0].toFixed(4)+'&y='+pt[1].toFixed(4)+'&right=1').then(function(res){
            if(res&&res.ok){scrSay('Right-clicked at '+Math.round(pt[0]*100)+' percent across and '+Math.round(pt[1]*100)+' percent down.');}
            else if(res){scrFailed(res.error||'The right click did nothing on the Mac.');}
          });
        }
      }
      scrMost=0;scrTravel=0;scrStartPt=null;
    }
    wrap.addEventListener('touchstart',function(ev){
      ev.preventDefault();
      if(Object.keys(scrFingers).length===0&&Object.keys(scrLast).length===0){
        scrStart=performance.now();scrTravel=0;scrMost=0;scrErrorShown=false;
        scrStartPt=scrPoint(ev.changedTouches[0].clientX,ev.changedTouches[0].clientY);
        scrRaw=(voShown===true);
        scrMoveAcc=[0,0];scrScrollAcc=[0,0];
      }
      if(scrRaw){
        for(var i=0;i<ev.changedTouches.length;i++){
          var t=ev.changedTouches[i];
          if(scrFingers[t.identifier]!==undefined||!scrFree.length){continue;}
          var id=scrFree.shift();scrFingers[t.identifier]=id;scrLast[t.identifier]=[t.clientX,t.clientY];
          var p=scrSensor(t.clientX,t.clientY);
          padQueue(id,0,p[0],p[1],false);
        }
        scrMost=Math.max(scrMost,Object.keys(scrFingers).length);
        wrap.classList.add('live');
        return;
      }
      for(var j=0;j<ev.changedTouches.length;j++){
        var u=ev.changedTouches[j];
        scrFingers[u.identifier]=true;scrLast[u.identifier]=[u.clientX,u.clientY];
      }
      var count=Object.keys(scrFingers).length;
      scrMost=Math.max(scrMost,count);
      wrap.classList.add('live');
      if(count>=2){
        scrCancelHold();
        if(scrHolding){scrHolding=false;post('/pointer','action=up&button=0');}
      } else if(count===1){
        scrCancelHold();
        scrHoldTimer=setTimeout(function(){
          scrHoldTimer=null;
          if(Object.keys(scrFingers).length===1&&scrTravel<8&&!scrRaw){
            scrHolding=true;
            post('/pointer','action=down&button=0');
            scrSay('Dragging. Move one finger, then lift to let go.');
          }
        },420);
      }
    },{passive:false});
    wrap.addEventListener('touchmove',function(ev){
      ev.preventDefault();
      for(var i=0;i<ev.changedTouches.length;i++){
        var t=ev.changedTouches[i];
        if(scrRaw){
          var id=scrFingers[t.identifier];
          if(id===undefined){continue;}
          var prev=scrLast[t.identifier];
          if(prev){scrTravel+=Math.abs(t.clientX-prev[0])+Math.abs(t.clientY-prev[1]);}
          scrLast[t.identifier]=[t.clientX,t.clientY];
          var p=scrSensor(t.clientX,t.clientY);
          padQueue(id,1,p[0],p[1],true);
          continue;
        }
        if(scrFingers[t.identifier]===undefined){continue;}
        var old=scrLast[t.identifier];
        if(!old){scrLast[t.identifier]=[t.clientX,t.clientY];continue;}
        var dx=t.clientX-old[0],dy=t.clientY-old[1];
        scrLast[t.identifier]=[t.clientX,t.clientY];
        scrTravel+=Math.abs(dx)+Math.abs(dy);
        if(Object.keys(scrFingers).length>=2){scrScroll(dx*0.1,dy*0.1);}
        else{scrPointerMove(dx*1.6,dy*1.6);}
      }
      if(scrTravel>=8){scrCancelHold();}
    },{passive:false});
    wrap.addEventListener('touchend',scrEnd,{passive:false});
    wrap.addEventListener('touchcancel',scrEnd,{passive:false});

    // VoiceOver pad controls and pointer buttons (reliable with iPad VoiceOver on and off).
    function pointerAction(action,dx,dy,button,okLine){
      return post('/pointer','action='+action+'&dx='+dx+'&dy='+dy+'&button='+button).then(function(res){
        if(res&&res.ok){padSay(okLine);}
        else if(res){padFailed(res.error||'That did nothing on the Mac.');}
        return res;
      });
    }
    document.querySelectorAll('[data-pad]').forEach(function(b){
      b.addEventListener('click',function(){
        var a=b.getAttribute('data-pad');
        if(a==='left'){pointerAction('move',-60,0,0,'Moved the pointer left.');}
        else if(a==='right'){pointerAction('move',60,0,0,'Moved the pointer right.');}
        else if(a==='up'){pointerAction('move',0,-60,0,'Moved the pointer up.');}
        else if(a==='down'){pointerAction('move',0,60,0,'Moved the pointer down.');}
        else if(a==='click'){pointerAction('click',0,0,0,'Clicked in the Mac.');}
        else if(a==='rightclick'){pointerAction('rightclick',0,0,0,'Right-clicked in the Mac.');}
        else if(a==='scrollup'){pointerAction('scroll',0,3,0,'Scrolled up in the Mac.');}
        else if(a==='scrolldown'){pointerAction('scroll',0,-3,0,'Scrolled down in the Mac.');}
      });
    });

    // Agent on the page (1.7.0): the same agent path as the iPhone chat. With Agent off it says
    // so and does nothing to the Mac.
    var lastAnswerShown='',answerHeard='',agentOnShown=null,agentBusyShown=false;
    function agentSay(t){if(agentStateEl){agentStateEl.textContent=t;}say(t);}
    function showAgentSwitch(on,busy){
      agentOnShown=on;agentBusyShown=busy;
      if(!agentSwitchEl){return;}
      if(!on){agentSwitchEl.textContent='Agent off. The agent will not touch the Mac. You control it.';}
      else{agentSwitchEl.textContent=busy?'Agent on. The agent is working.':'Agent on. The agent can work on the Mac.';}
    }
    function sendAgent(){
      var t=agentBox.value;
      if(!t||!t.trim()){agentSay('Type a request for the agent first.');return;}
      post('/agent','text='+encodeURIComponent(t)).then(function(res){
        if(res&&res.ok){
          agentBox.value='';
          if(res.agentOn===false){
            showAgentSwitch(false,false);
            agentSay(res.line||'Agent off. The agent will not touch the Mac. You control it.');
          } else {
            showAgentSwitch(true,true);
            agentSay(res.line||'Sent to the agent. The answer appears here and in the iPhone chat.');
          }
        } else if(res){agentSay(res.error||'The request did not reach the agent.');}
      });
    }
    if(agentSendBtn){agentSendBtn.addEventListener('click',sendAgent);}
    if(agentBox){agentBox.addEventListener('keydown',function(ev){if(ev.key==='Enter'){sendAgent();}});}
    if(agentReadBtn){agentReadBtn.addEventListener('click',function(){
      if(lastAnswerShown){if(agentAnswerEl){agentAnswerEl.textContent='Last answer: '+lastAnswerShown;}agentSay('Last answer: '+lastAnswerShown);}
      else{agentSay('No answer from the agent yet.');}
    });}
    if(agentStopBtn){agentStopBtn.addEventListener('click',function(){
      post('/stop','').then(function(res){
        if(res&&res.ok){agentSay(res.line||(res.stopped?'Asked the agent to stop.':'The agent is not running a job.'));}
        else if(res){agentSay(res.error||'The stop did not reach the agent.');}
      });
    });}

    function refresh(){
      fetch('/state.json',{cache:'no-store'})
        .then(function(r){reached();if(r.status===401){location.href='/';return null;}return r.json();})
        .then(function(s){
          if(!s){return;}
          say(s.line+(s.voiceOverOn?' Mac VoiceOver is on.':''));
          if(typeof s.voiceOverKey==='boolean'&&s.voiceOverKey!==voShown){showVo(s.voiceOverKey,null);}
          if(typeof s.returnLineBreak==='boolean'&&s.returnLineBreak!==typeLineShown){typeLineShown=s.returnLineBreak;showTypeLine(s.returnLineBreak);}
          if(s.armed&&s.armed.join('|')!==armedNow.join('|')){armedNow=s.armed;paintMods();}
          if(typeof s.agentOn==='boolean'){
            showAgentSwitch(s.agentOn,!!s.agentBusy);
            if(typeof s.lastAnswer==='string'&&s.lastAnswer!==lastAnswerShown){
              lastAnswerShown=s.lastAnswer;
              if(agentAnswerEl){agentAnswerEl.textContent=lastAnswerShown?('Last answer: '+lastAnswerShown):'';}
            }
            if(lastAnswerShown&&lastAnswerShown!==answerHeard&&!s.agentBusy){
              answerHeard=lastAnswerShown;
              agentSay('Agent answer: '+lastAnswerShown);
            }
          }
          var sig=JSON.stringify(s.items);
          if(sig!==lastSig){lastSig=sig;buildItems(s.items);}
        })
        .catch(function(){networkFail();});
    }
    setInterval(refresh,1200);
    refresh();
    setInterval(function(){if(!document.hidden){img.src='/frame.jpg?t='+Date.now();}},300);

    // Mac sound on this iPad: real PCM from the Mac over a WebSocket, played with Web Audio.
    var audioState=document.getElementById('audioState');
    var audioCtx=null,audioWs=null,audioNext=0;
    function audioSay(t){audioState.textContent=t;}
    function stopAudio(quiet){
      if(audioWs){audioWs.onclose=null;audioWs.onmessage=null;audioWs.onerror=null;try{audioWs.close();}catch(e){}audioWs=null;}
      if(audioCtx){try{audioCtx.close();}catch(e){}audioCtx=null;}
      audioNext=0;
      if(!quiet){audioSay('Mac sound is stopped on this iPad.');}
    }
    function playAudio(){
      stopAudio(true);
      var AC=window.AudioContext||window.webkitAudioContext;
      if(!AC){audioSay('This Safari cannot play live sound. Use the iPhone to hear the Mac.');return;}
      if(location.protocol!=='http:'&&location.protocol!=='https:'){audioSay('Open the web remote by its address to hear live sound.');return;}
      try{audioCtx=new AC();}catch(e){audioSay('This Safari could not start live sound.');return;}
      if(audioCtx.state==='suspended'){audioCtx.resume().catch(function(){});}
      audioWs=new WebSocket((location.protocol==='https:'?'wss://':'ws://')+location.host+'/audio.ws');
      audioWs.binaryType='arraybuffer';
      audioWs.onopen=function(){audioSay('Mac sound is on. You should hear the Mac on this iPad. Double tap Stop to end it.');};
      audioWs.onerror=function(){audioSay('The live sound connection failed. Check that the web remote is on.');};
      audioWs.onclose=function(){if(audioCtx){audioSay('Mac sound stopped.');}};
      audioWs.onmessage=function(ev){
        if(!audioCtx||!ev.data||typeof ev.data==='string'){return;}
        if(ev.data.byteLength%2!==0){return;}
        var i16=new Int16Array(ev.data);
        if(!i16.length){return;}
        var f32=new Float32Array(i16.length);
        for(var j=0;j<i16.length;j++){f32[j]=i16[j]/32768;}
        var buf=audioCtx.createBuffer(1,f32.length,24000);
        buf.getChannelData(0).set(f32);
        var src=audioCtx.createBufferSource();
        src.buffer=buf;
        src.connect(audioCtx.destination);
        var t=audioCtx.currentTime;
        if(audioNext<t+0.03){audioNext=t+0.08;}
        try{src.start(audioNext);}catch(e){return;}
        audioNext+=buf.duration;
      };
    }
    document.getElementById('audioPlay').addEventListener('click',playAudio);
    document.getElementById('audioStop').addEventListener('click',function(){stopAudio(false);});

    // iPad vault: files live on the iPad in IndexedDB. The page lists them, downloads them
    // with a Download button each, uploads chosen files, and moves files to and from the iPhone.
    var vaultList=document.getElementById('vaultList');
    var vaultFree=document.getElementById('vaultFree');
    var vaultFileInput=document.getElementById('vaultFile');
    var vaultUploadBtn=document.getElementById('vaultUpload');
    var vaultMsg=document.getElementById('vaultMsg');
    var outRunning=false,backRunning=false,vaultTicks=0;
    function vSay(t){vaultMsg.textContent=t;}
    function fmtSize(n){
      if(n>=1073741824){return (n/1073741824).toFixed(2)+' GB';}
      if(n>=1048576){return (n/1048576).toFixed(1)+' MB';}
      if(n>=1024){return Math.round(n/1024)+' KB';}
      return n+' bytes';
    }
    function vaultHash(u8){
      var h=2166136261>>>0;
      for(var i=0;i<u8.length;i++){h=(h^u8[i])>>>0;h=Math.imul(h,16777619)>>>0;}
      return ('0000000'+h.toString(16)).slice(-8);
    }
    function openDB(){
      if(window._vdb){return window._vdb;}
      window._vdb=new Promise(function(res,rej){
        try{
          var r=indexedDB.open('developeros-vault',1);
          r.onupgradeneeded=function(){if(!r.result.objectStoreNames.contains('files')){r.result.createObjectStore('files',{keyPath:'path'});}};
          r.onsuccess=function(){res(r.result);};
          r.onerror=function(){rej(r.error);};
        }catch(e){rej(e);}
      });
      return window._vdb;
    }
    function vaultAll(){
      return openDB().then(function(d){
        return new Promise(function(res,rej){
          var out=[];var tx=d.transaction('files','readonly');var cur=tx.objectStore('files').openCursor();
          cur.onsuccess=function(){var c=cur.result;if(c){out.push(c.value);c.continue();}else{res(out);}};
          cur.onerror=function(){rej(cur.error);};
        });
      });
    }
    function vaultPut(rec){
      return openDB().then(function(d){
        return new Promise(function(res,rej){
          var tx=d.transaction('files','readwrite');tx.objectStore('files').put(rec);
          tx.oncomplete=function(){res();};tx.onerror=function(){rej(tx.error);};
        });
      });
    }
    function vaultDelete(path){
      return openDB().then(function(d){
        return new Promise(function(res,rej){
          var tx=d.transaction('files','readwrite');tx.objectStore('files').delete(path);
          tx.oncomplete=function(){res();};tx.onerror=function(){rej(tx.error);};
        });
      });
    }
    function vaultGet(path){
      return openDB().then(function(d){
        return new Promise(function(res,rej){
          var tx=d.transaction('files','readonly');var rq=tx.objectStore('files').get(path);
          rq.onsuccess=function(){res(rq.result||null);};rq.onerror=function(){rej(rq.error);};
        });
      });
    }
    function reportVault(){
      vaultAll().then(function(all){
        var files=all.map(function(f){return {path:f.path,size:f.size,hash:f.hash,kind:f.kind,name:f.name,date:f.date};});
        var est=(navigator.storage&&navigator.storage.estimate)?navigator.storage.estimate():Promise.resolve({quota:0,usage:0});
        return est.then(function(e){
          var q=e.quota||0,u=e.usage||0;
          if(q>0){vaultFree.textContent='On this iPad page: about '+fmtSize(Math.max(0,q-u))+' free for the vault.';}
          return fetch('/vault/report',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({files:files,quota:q,usage:u})});
        });
      }).catch(function(){});
    }
    function renderVault(all){
      vaultList.innerHTML='';
      var sorted=all.slice().sort(function(a,b){return a.path<b.path?-1:(a.path>b.path?1:0);});
      if(!sorted.length){
        var empty=document.createElement('li');empty.textContent='The iPad vault is empty.';vaultList.appendChild(empty);return;
      }
      sorted.forEach(function(f,idx){
        var li=document.createElement('li');
        var txt=document.createElement('span');txt.textContent=(idx+1)+'. '+f.path+', '+fmtSize(f.size)+'. ';
        var b=document.createElement('button');b.type='button';b.textContent='Download '+f.name;
        b.setAttribute('aria-label','Download '+f.name+', number '+(idx+1)+'. '+fmtSize(f.size)+'.');
        b.addEventListener('click',function(){downloadVaultFile(f.path,f.name);});
        li.appendChild(txt);li.appendChild(b);
        vaultList.appendChild(li);
      });
    }
    function downloadVaultFile(path,name){
      vaultGet(path).then(function(rec){
        if(!rec){vSay('That file is not in the iPad vault.');return;}
        var url=URL.createObjectURL(rec.blob);
        var a=document.createElement('a');a.href=url;a.download=name||rec.name||'file';a.style.display='none';
        document.body.appendChild(a);a.click();
        setTimeout(function(){URL.revokeObjectURL(url);a.remove();},120000);
        vSay('Downloading '+name+'. Safari saves it in Files, in Downloads.');
      }).catch(function(){vSay('The iPad vault could not be read.');});
    }
    function refreshVaultView(){
      vaultAll().then(function(all){
        renderVault(all);
        if(navigator.storage&&navigator.storage.estimate){
          navigator.storage.estimate().then(function(e){
            if(e&&e.quota){vaultFree.textContent='On this iPad page: about '+fmtSize(Math.max(0,e.quota-(e.usage||0)))+' free for the vault.';}
          }).catch(function(){});
        }
      }).catch(function(){vSay('This Safari cannot open the iPad vault storage.');});
    }
    if(navigator.storage&&navigator.storage.persist){navigator.storage.persist().catch(function(){});}
    vaultUploadBtn.addEventListener('click',function(){
      var files=vaultFileInput.files;
      if(!files||!files.length){vSay('Choose files on this iPad first.');return;}
      var list=[];for(var i=0;i<files.length;i++){list.push(files[i]);}
      vSay('Uploading '+list.length+' file'+(list.length===1?'':'s')+' to the iPad vault.');
      list.reduce(function(chain,file){
        return chain.then(function(){
          return file.arrayBuffer().then(function(ab){
            var u8=new Uint8Array(ab);var hash=vaultHash(u8);
            return vaultAll().then(function(all){
              var name=file.name||'file';var path='Uploads/'+name;var n=2;
              var taken={};all.forEach(function(f){taken[f.path]=true;});
              while(taken[path]){
                var dot=name.lastIndexOf('.');
                path='Uploads/'+(dot>0?name.slice(0,dot)+' ('+n+')'+name.slice(dot):name+' ('+n+')');
                n++;
              }
              return vaultPut({path:path,name:name,size:file.size,hash:hash,kind:'upload',date:Date.now(),blob:new Blob([ab],{type:file.type||'application/octet-stream'})});
            });
          });
        });
      },Promise.resolve()).then(function(){
        vaultFileInput.value='';
        refreshVaultView();reportVault();vSay('Uploaded to the iPad vault.');
      }).catch(function(){vSay('The upload did not finish.');});
    });
    function handleOut(list){
      if(outRunning||!list.length){return;}
      outRunning=true;
      var item=list[0];
      var q='job='+encodeURIComponent(item.job)+'&index='+item.index;
      fetch('/vault/out?'+q,{cache:'no-store'})
        .then(function(r){reached();if(r.status===401){location.href='/';return null;}if(!r.ok){throw new Error('missing');}return r.arrayBuffer();})
        .then(function(ab){
          if(!ab){return {ok:false};}
          var u8=new Uint8Array(ab);
          if(u8.length!==item.size){throw new Error('size');}
          if(vaultHash(u8)!==String(item.hash).toLowerCase()){throw new Error('check');}
          var name=item.path.split('/').pop()||'file';
          var kind=item.path.indexOf('Snapshots/')===0?'snapshot':(item.path.indexOf('Uploads/')===0?'upload':'shared');
          return vaultPut({path:item.path,name:name,size:item.size,hash:item.hash,kind:kind,date:Date.now(),blob:new Blob([ab],{type:'application/octet-stream'})}).then(function(){
            return fetch('/vault/done?'+q+'&size='+item.size+'&hash='+encodeURIComponent(item.hash),{method:'POST'});
          }).then(function(r){if(r.status===401){location.href='/';return null;}return r.json().catch(function(){return null;});});
        })
        .then(function(res){
          if(res&&res.ok){vSay('Stored '+item.path+' in the iPad vault and checked it.');refreshVaultView();reportVault();}
          else if(res){vSay('The iPad vault did not accept '+item.path+'.');}
          outRunning=false;
        })
        .catch(function(){vSay('The move of '+item.path+' did not finish. Keep this page open and try again.');outRunning=false;});
    }
    function handleBack(list){
      if(backRunning||!list.length){return;}
      backRunning=true;
      var item=list[0];
      var q='job='+encodeURIComponent(item.job)+'&index='+item.index+'&path='+encodeURIComponent(item.path);
      vaultGet(item.path).then(function(rec){
        if(!rec){
          return fetch('/vault/fail?'+q+'&why='+encodeURIComponent('the file is not in the iPad vault'),{method:'POST'}).then(function(){return {stop:true};});
        }
        var CH=1048576;
        function sendChunk(off){
          if(off>=rec.blob.size){return Promise.resolve({done:false});}
          var end=Math.min(off+CH,rec.blob.size);
          return rec.blob.slice(off,end).arrayBuffer().then(function(ab){
            return fetch('/vault/in?'+q+'&offset='+off,{method:'POST',headers:{'Content-Type':'application/octet-stream'},body:ab}).then(function(r){
              if(r.status===401){location.href='/';throw new Error('pin');}
              return r.json();
            }).then(function(res){
              if(!res||res.ok!==true){throw new Error((res&&res.error)||'copy');}
              if(res.done===true){return {done:true};}
              return sendChunk(end);
            });
          });
        }
        return sendChunk(0).then(function(res){
          if(res&&res.done===true){
            return vaultDelete(item.path).then(function(){
              refreshVaultView();reportVault();
              vSay('Sent '+item.path+' back to the iPhone and removed the iPad copy.');
              return {ok:true};
            });
          }
          return {ok:true};
        });
      }).then(function(res){
        if(res&&res.stop){backRunning=false;}
        else{backRunning=false;}
        refreshVaultView();
      }).catch(function(err){
        vSay('Bringing '+item.path+' back did not finish. '+(err&&err.message?err.message:''));
        backRunning=false;
      });
    }
    function vaultTick(){
      fetch('/vault.json',{cache:'no-store'})
        .then(function(r){reached();if(r.status===401){location.href='/';return null;}return r.json();})
        .then(function(v){
          if(!v){return;}
          handleOut(v.out||[]);
          handleBack(v.back||[]);
          vaultTicks++;
          if(vaultTicks%3===0){reportVault();}
        })
        .catch(function(){});
    }
    paintMods();
    refreshVaultView();
    reportVault();
    vaultTick();
    setInterval(vaultTick,1200);
    </script></body></html>
    """#
}
