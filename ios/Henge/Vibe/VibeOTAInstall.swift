import Foundation
import UIKit
import Darwin
import Security

/// Semi-local OTA install: serves the signed IPA on 127.0.0.1 and opens itms-services with a
/// trusted HTTPS manifest from api.palera.in (the method Feather and ForgeSign use). The IPA
/// bytes stay on this iPhone. iOS downloads the IPA and finishes the install itself.
final class VibeOTAInstall: NSObject, ObservableObject {
    static let shared = VibeOTAInstall()

    @Published private(set) var status = ""
    @Published private(set) var isInstalling = false

    private let lock = NSLock()
    private var listener: Int32 = -1
    private var ipaPath: String?
    private var token = ""
    private var port: UInt16 = 0
    private var running = false
    private var delivered = false
    private var ranges: [Range<UInt64>] = []
    private var onDelivered: (() -> Void)?

    func install(ipa: URL, bundleID: String, version: String, title: String) async throws {
        guard !isInstalling else {
            throw NSError(domain: "VibeOTAInstall", code: 1, userInfo: [NSLocalizedDescriptionKey: "An install is already running."])
        }
        guard FileManager.default.fileExists(atPath: ipa.path) else {
            throw NSError(domain: "VibeOTAInstall", code: 2, userInfo: [NSLocalizedDescriptionKey: "The signed IPA file is missing."])
        }
        stopServer()
        guard let bound = startServer(ipa: ipa) else {
            throw NSError(domain: "VibeOTAInstall", code: 3, userInfo: [NSLocalizedDescriptionKey: "The local install server did not start."])
        }
        let localIPA = "http://127.0.0.1:\(bound)/\(token)/app.ipa"
        var comps = URLComponents(string: "https://api.palera.in/genPlist")!
        comps.queryItems = [
            URLQueryItem(name: "bundleid", value: bundleID),
            URLQueryItem(name: "name", value: title),
            URLQueryItem(name: "version", value: version),
            URLQueryItem(name: "fetchurl", value: localIPA)
        ]
        let manifest = comps.url?.absoluteString ?? ""
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = manifest.addingPercentEncoding(withAllowedCharacters: allowed) ?? manifest
        guard let itms = URL(string: "itms-services://?action=download-manifest&url=\(encoded)") else {
            stopServer()
            throw NSError(domain: "VibeOTAInstall", code: 4, userInfo: [NSLocalizedDescriptionKey: "The install link could not be made."])
        }
        isInstalling = true
        status = "Waiting for the iPhone to ask for the app."
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                onDelivered = { DispatchQueue.main.async { [weak self] in self?.finishDelivered() } }
                lock.unlock()
                pending = cont
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 180_000_000_000)
                    self?.timeout()
                }
                DispatchQueue.main.async {
                    UIApplication.shared.open(itms, options: [:], completionHandler: nil)
                }
            }
        } catch {
            isInstalling = false
            status = error.localizedDescription
            stopServer()
            throw error
        }
    }

    private var pending: CheckedContinuation<Void, Error>?

    private func timeout() {
        guard let cont = pending else { return }
        pending = nil
        stopServer()
        isInstalling = false
        let error = NSError(domain: "VibeOTAInstall", code: 5,
                            userInfo: [NSLocalizedDescriptionKey: "The iPhone did not ask for the app in time. Make sure the phone is unlocked, then try again."])
        status = error.localizedDescription
        cont.resume(throwing: error)
    }

    private func finishDelivered() {
        guard let cont = pending else { return }
        pending = nil
        stopServer()
        isInstalling = false
        status = "The iPhone downloaded the app. Finish the install on the Home Screen."
        cont.resume()
    }

    private func startServer(ipa: URL) -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var noSig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSig, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            return nil
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard getsockname(fd, withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 }
        }, &len) == 0 else {
            close(fd)
            return nil
        }
        let newPort = UInt16(actual.sin_port.bigEndian)
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let newToken = bytes.map { String(format: "%02x", $0) }.joined()
        lock.lock()
        listener = fd
        ipaPath = ipa.path
        token = newToken
        port = newPort
        running = true
        delivered = false
        ranges = []
        onDelivered = nil
        lock.unlock()
        let t = Thread { [weak self] in self?.acceptLoop(fd) }
        t.name = "vibe-ota-install"
        t.start()
        return newPort
    }

    private func stopServer() {
        lock.lock()
        running = false
        let fd = listener
        listener = -1
        onDelivered = nil
        lock.unlock()
        if fd >= 0 { close(fd) }
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            lock.lock()
            let alive = running && listener == fd
            lock.unlock()
            guard alive else { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 400)
            guard ready > 0, pfd.revents & Int16(POLLIN) != 0 else { continue }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            let flags = fcntl(client, F_GETFL, 0)
            if flags >= 0 { _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK) }
            var noSig: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSig, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 20, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handle(client)
            }
        }
    }

    private func handle(_ fd: Int32) {
        defer { close(fd) }
        var buffer = Data()
        var raw = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(15)
        while buffer.count < 32 * 1024, Date() < deadline {
            let n = recv(fd, &raw, raw.count, 0)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return }
            buffer.append(contentsOf: raw[0..<n])
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil { break }
        }
        guard let split = buffer.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: buffer.subdata(in: 0..<split.lowerBound), encoding: .utf8) else { return }
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first else { return }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0]).uppercased()
        guard method == "GET" || method == "HEAD" else {
            respond(fd, status: "405 Method Not Allowed", type: "text/plain", body: Data("method not allowed".utf8), head: false)
            return
        }
        lock.lock()
        let currentToken = token
        let path = ipaPath
        lock.unlock()
        let target = String(parts[1]).split(separator: "?").first.map(String.init) ?? ""
        guard target == "/\(currentToken)/app.ipa", let path else {
            respond(fd, status: "404 Not Found", type: "text/plain", body: Data("not found".utf8), head: false)
            return
        }
        var rangeHeader: String?
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces).lowercased() == "range" {
                rangeHeader = String(kv[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        sendFile(fd, path: path, rangeHeader: rangeHeader, head: method == "HEAD")
    }

    private func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        var sent = 0
        var ok = true
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { ok = false; return }
                sent += n
            }
        }
        return ok
    }

    private func respond(_ fd: Int32, status: String, type: String, body: Data, head: Bool, extra: String = "") {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n\(extra)Connection: close\r\n\r\n"
        var data = Data(header.utf8)
        if !head { data.append(body) }
        _ = sendAll(fd, data)
    }

    private func sendFile(_ fd: Int32, path: String, rangeHeader: String?, head: Bool) {
        guard let handle = FileHandle(forReadingAtPath: path),
              let size = try? handle.seekToEnd() else {
            respond(fd, status: "404 Not Found", type: "text/plain", body: Data(), head: head)
            return
        }
        defer { try? handle.close() }
        var offset: UInt64 = 0
        var length: UInt64 = size
        var resolved = false
        if let rangeHeader, rangeHeader.lowercased().hasPrefix("bytes=") {
            let spec = rangeHeader.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            if spec.count == 2, let start = UInt64(spec[0]), size > 0, start < size {
                let end = spec[1].isEmpty ? size - 1 : min(UInt64(spec[1]) ?? (size - 1), size - 1)
                if end >= start {
                    offset = start
                    length = end - start + 1
                    resolved = true
                }
            }
        }
        let status = resolved ? "206 Partial Content" : "200 OK"
        var extra = "Accept-Ranges: bytes\r\n"
        if resolved { extra += "Content-Range: bytes \(offset)-\(offset + length - 1)/\(size)\r\n" }
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(length)\r\n\(extra)Connection: close\r\n\r\n"
        guard sendAll(fd, Data(header.utf8)) else { return }
        if head { return }
        guard (try? handle.seek(toOffset: offset)) != nil else { return }
        var sent: UInt64 = 0
        while sent < length {
            lock.lock()
            let alive = running && !delivered
            lock.unlock()
            if !alive { break }
            let want = Int(min(UInt64(1024 * 1024), length - sent))
            guard let chunk = try? handle.read(upToCount: want), !chunk.isEmpty else { break }
            if !sendAll(fd, chunk) { break }
            let start = offset + sent
            sent += UInt64(chunk.count)
            record(range: start..<(start + UInt64(chunk.count)), total: size)
        }
    }

    private func record(range: Range<UInt64>, total: UInt64) {
        lock.lock()
        guard running, total > 0, !delivered else { lock.unlock(); return }
        ranges.append(range)
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<UInt64>] = []
        for r in ranges {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        ranges = merged
        let complete = merged.count == 1 && merged[0].lowerBound == 0 && merged[0].upperBound >= total
        if complete { delivered = true }
        let callback = complete ? onDelivered : nil
        if complete { onDelivered = nil }
        lock.unlock()
        callback?()
    }
}
