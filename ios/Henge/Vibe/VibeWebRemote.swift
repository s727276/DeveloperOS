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
/// picture, the Mac screen text and options as buttons, a few keys and a text box. Every visit
/// needs the PIN from Settings. The listener binds only to this iPhone's Wi-Fi address, never to
/// the open internet. Mac sound and Mac VoiceOver speech do not stream to the page.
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
        let headers: [String: String]
        let body: String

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
            if all.count > 200_000 || isComplete || error != nil {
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
        let start = headerEnd.upperBound
        guard data.count - start >= length else { return nil }
        let bodyData = data.subdata(in: start..<(start + length))
        let body = String(data: bodyData, encoding: .utf8) ?? ""
        var path = target
        if let query = target.firstIndex(of: "?") { path = String(target[..<query]) }
        return Request(method: method, path: path, headers: headers, body: body)
    }

    private func respond(_ connection: NWConnection, status: Int, contentType: String, body: Data, extra: [String] = []) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 204: reason = "No Content"
        case 303: reason = "See Other"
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

        // Every visit without the PIN cookie is refused.
        guard authed else {
            if request.path == "/" || request.path == "/index.html" {
                respond(connection, status: 200, contentType: "text/html; charset=utf-8", body: Data(Self.loginHTML(wrong: false).utf8))
            } else {
                respond(connection, status: 401, contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"pin\"}".utf8))
            }
            return
        }

        noteActivity()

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
                self?.respond(connection, status: 200, contentType: "application/json", body: Data("{\"ok\":true}".utf8))
            }
        case ("POST", "/key"):
            let name = request.form["key"] ?? ""
            Task { [weak self] in
                await MainActor.run { VibeSession.shared.webRemoteKey(name) }
                self?.respond(connection, status: 200, contentType: "application/json", body: Data("{\"ok\":true}".utf8))
            }
        case ("POST", "/type"):
            let text = request.form["text"] ?? ""
            Task { [weak self] in
                await MainActor.run { VibeSession.shared.webRemoteType(text) }
                self?.respond(connection, status: 200, contentType: "application/json", body: Data("{\"ok\":true}".utf8))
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
    h2{font-size:18px;margin:16px 0 4px}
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
    .box{display:flex;gap:8px;align-items:center;margin:8px 0}
    </style></head>
    <body><main>
    <h1>Developer OS remote</h1>
    <p id="status" class="status" role="status" aria-live="polite">Connecting to the iPhone.</p>
    <p class="note">Mac sound and Mac VoiceOver speech do not play on this page. They play on the iPhone. This page shows the live Mac screen, its text and its options. Use iPad VoiceOver to read the buttons. Tap the picture to click at that place, or tap a button to click that item.</p>
    <h2>Mac screen</h2>
    <a id="screenWrap" href="#" role="button" aria-label="Live Mac screen. Tap or double tap to click at the place you touch."><img id="screen" alt="Live Mac screen" src="/frame.jpg"></a>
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
    <h2>Screen text and options</h2>
    <div id="items" role="group" aria-label="Screen text and options"></div>
    <p class="note">This page is on your local Wi-Fi only. The PIN is kept in a cookie on this iPad.</p>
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
    </script></body></html>
    """#
}
