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
            self.running = false
            self.address = nil
            self.inUse = false
            self.statusLine = line
            self.idleTimer?.invalidate()
            self.idleTimer = nil
            if wasInUse {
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
                VibeSession.shared.webRemoteNote("The web remote is being used.")
            }
            if self.idleTimer == nil {
                self.idleTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    if Date().timeIntervalSince(self.lastUsed) > 10 {
                        self.idleTimer?.invalidate()
                        self.idleTimer = nil
                        if self.inUse {
                            self.inUse = false
                            VibeSession.shared.webRemoteNote("The web remote stopped.")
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
            Task { [weak self] in
                if let index {
                    await VibeSession.shared.webRemoteClick(index: index)
                } else if let x, let y {
                    await VibeSession.shared.webRemoteClick(x: x, y: y)
                }
                self?.json(connection, ["ok": true])
            }
        case ("POST", "/key"):
            let name = request.form["key"] ?? ""
            Task { [weak self] in
                await MainActor.run { VibeSession.shared.webRemoteKey(name) }
                self?.json(connection, ["ok": true])
            }
        case ("POST", "/type"):
            let text = request.form["text"] ?? ""
            Task { [weak self] in
                await MainActor.run { VibeSession.shared.webRemoteType(text) }
                self?.json(connection, ["ok": true])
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
    h2{font-size:18px;margin:20px 0 4px}
    h3{font-size:16px;margin:12px 0 4px}
    p{margin:8px 0}
    .status{color:#ff8a94;font-weight:700}
    .note{color:#9fb0cc;font-size:15px;line-height:1.4}
    #screenWrap{display:block;background:#000;border:1px solid rgba(255,255,255,.3);border-radius:14px;overflow:hidden}
    #screen{display:block;width:100%;height:auto;min-height:140px;background:#000;touch-action:manipulation}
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
    </style></head>
    <body><main>
    <h1>Developer OS remote</h1>
    <p id="status" class="status" role="status" aria-live="polite">Connecting to the iPhone.</p>
    <p class="note">Mac sound and Mac VoiceOver speech can now play on this page. Tap Play to hear the Mac on the iPad, and Stop to end it. Sound also plays on the iPhone. This page shows the live Mac screen, its text and its options. Use iPad VoiceOver to read the buttons. Tap the picture to click at that place, or tap a button to click that item.</p>

    <h2>Mac sound on this iPad</h2>
    <p id="audioState" role="status" aria-live="polite">Mac sound is stopped.</p>
    <div class="row" role="group" aria-label="Mac sound controls">
    <button type="button" id="audioPlay" class="primary" aria-label="Play Mac sound on this iPad">Play Mac sound</button>
    <button type="button" id="audioStop" aria-label="Stop Mac sound on this iPad">Stop</button>
    </div>
    <p class="note">With iPad VoiceOver, swipe to Play Mac sound and double tap. Keep this page open. Swipe to Stop and double tap to end it. Mac sound and Mac VoiceOver speech both play here. iPad VoiceOver may talk over the Mac sound; lower or pause iPad VoiceOver speech with the rotor if needed.</p>

    <h2>Mac screen</h2>
    <a id="screenWrap" href="#" role="button" aria-label="Live Mac screen. Tap or double tap to click at the place you touch."><img id="screen" alt="Live Mac screen" src="/frame.jpg"></a>
    <h2>Screen text and options</h2>
    <div id="items" role="group" aria-label="Screen text and options"></div>
    <h2>Keys</h2>
    <div class="row" role="group" aria-label="Mac keys">
    <button type="button" data-key="esc" aria-label="Escape">Esc</button>
    <button type="button" data-key="tab" aria-label="Tab">Tab</button>
    <button type="button" data-key="return" aria-label="Return">Return</button>
    <button type="button" data-key="delete" aria-label="Delete">Delete</button>
    <button type="button" data-key="left" aria-label="Left arrow">←</button>
    <button type="button" data-key="up" aria-label="Up arrow">↑</button>
    <button type="button" data-key="down" aria-label="Down arrow">↓</button>
    <button type="button" data-key="right" aria-label="Right arrow">→</button>
    </div>
    <h2>Type into the Mac</h2>
    <div class="box"><input id="typeBox" type="text" inputmode="text" autocomplete="off" autocapitalize="off" autocorrect="off" aria-label="Text to type into the Mac"><button type="button" id="typeBtn" class="primary" aria-label="Type text into the Mac">Type</button></div>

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
    var img=document.getElementById('screen');
    var wrap=document.getElementById('screenWrap');
    var itemsEl=document.getElementById('items');
    var typeBox=document.getElementById('typeBox');
    var lastSig='';
    function say(t){statusEl.textContent=t;}
    function post(path,body){
      return fetch(path,{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:body})
        .then(function(r){if(r.status===401){location.href='/';return null;}return r.json().catch(function(){return null;});})
        .catch(function(){say('The iPhone did not answer. Check that both devices are on the same Wi-Fi.');return null;});
    }
    function clickAt(ev){
      var rect=img.getBoundingClientRect();
      var x=(ev.clientX-rect.left)/rect.width;
      var y=(ev.clientY-rect.top)/rect.height;
      if(!(x>0&&x<1&&y>0&&y<1)){x=0.5;y=0.5;}
      post('/click','x='+x.toFixed(4)+'&y='+y.toFixed(4)).then(function(){say('Clicked at '+Math.round(x*100)+' percent across and '+Math.round(y*100)+' percent down.');});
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
        b.addEventListener('click',function(){post('/click','index='+it.i).then(function(){say('Clicked '+it.label+'.');});});
        itemsEl.appendChild(b);
      });
    }
    function refresh(){
      fetch('/state.json',{cache:'no-store'})
        .then(function(r){if(r.status===401){location.href='/';return null;}return r.json();})
        .then(function(s){
          if(!s){return;}
          say(s.line+(s.voiceOverOn?' Mac VoiceOver is on.':''));
          var sig=JSON.stringify(s.items);
          if(sig!==lastSig){lastSig=sig;buildItems(s.items);}
        })
        .catch(function(){say('The iPhone did not answer. Check that both devices are on the same Wi-Fi.');});
    }
    setInterval(refresh,1200);
    refresh();
    setInterval(function(){if(!document.hidden){img.src='/frame.jpg?t='+Date.now();}},300);
    document.querySelectorAll('[data-key]').forEach(function(b){
      b.addEventListener('click',function(){var k=b.getAttribute('data-key');post('/key','key='+encodeURIComponent(k)).then(function(){say('Sent '+k+' to the Mac.');});});
    });
    document.getElementById('typeBtn').addEventListener('click',function(){
      var t=typeBox.value;if(!t){return;}
      post('/type','text='+encodeURIComponent(t)).then(function(r){if(r){typeBox.value='';say('Typed into the Mac.');}});
    });
    typeBox.addEventListener('keydown',function(ev){if(ev.key==='Enter'){document.getElementById('typeBtn').click();}});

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
        .then(function(r){if(r.status===401){location.href='/';return null;}if(!r.ok){throw new Error('missing');}return r.arrayBuffer();})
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
        .then(function(r){if(r.status===401){location.href='/';return null;}return r.json();})
        .then(function(v){
          if(!v){return;}
          handleOut(v.out||[]);
          handleBack(v.back||[]);
          vaultTicks++;
          if(vaultTicks%3===0){reportVault();}
        })
        .catch(function(){});
    }
    refreshVaultView();
    reportVault();
    vaultTick();
    setInterval(vaultTick,1200);
    </script></body></html>
    """#
}
