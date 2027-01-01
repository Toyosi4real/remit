import Foundation
import RemitCore

#if canImport(Glibc)
import Glibc
let streamType = Int32(SOCK_STREAM.rawValue)
#else
import Darwin
let streamType = SOCK_STREAM
#endif

struct ServerError: Error, CustomStringConvertible { var description: String }

/// A small HTTP/1.1 server on plain sockets: one request per connection, a thread per connection, bounded.
/// It exists so the whole product is one binary with no third-party code.
final class Server: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) -> HTTPResponse

    private let fd: Int32
    /// The port it listens on, which the system picks when asked for port 0.
    let port: Int
    private let slots = DispatchSemaphore(value: 64)
    static let maxHeader = 16 * 1024
    static let maxBody = 4 * 1024 * 1024
    /// Seconds to finish sending the headers, and the whole request. The socket timeout alone restarts with every byte,
    /// so a client sending one byte at a time could hold a place forever and 64 of them would shut everyone out.
    static let headerSeconds = 15.0, requestSeconds = 60.0

    /// Takes the address at once. Connections wait in line until `run`.
    init(host: String, port: Int) throws {
        let fd = socket(AF_INET, streamType, 0)
        guard fd >= 0 else { throw ServerError(description: "cannot create a socket") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        guard inet_pton(AF_INET, host == "localhost" ? "127.0.0.1" : host, &addr.sin_addr) == 1 else {
            close(fd)
            throw ServerError(description: "“\(host)” is not an IPv4 address")
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            let reason = errno == EADDRINUSE ? "port \(port) is already in use" : String(cString: strerror(errno))
            close(fd)
            throw ServerError(description: "cannot listen on \(host):\(port): \(reason)")
        }
        guard listen(fd, 128) == 0 else {
            close(fd)
            throw ServerError(description: "cannot listen on \(host):\(port)")
        }
        var given = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let known = withUnsafeMutablePointer(to: &given) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        self.fd = fd
        self.port = known == 0 ? Int(in_port_t(bigEndian: given.sin_port)) : port
    }

    func run(_ handler: @escaping Handler) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                if errno == EBADF || errno == EINVAL { return }
                // Out of file descriptors or memory: the connection is still waiting, so asking again at once would only
                // burn a processor until one of the others finishes.
                usleep(50_000)
                continue
            }
            slots.wait()
            Thread.detachNewThread { [self] in
                defer { close(client); slots.signal() }
                serve(client, handler)
            }
        }
    }

    func stop() {
        shutdown(fd, Int32(SHUT_RDWR))
        close(fd)
    }

    private func serve(_ client: Int32, _ handler: Handler) {
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let started = DispatchTime.now().uptimeNanoseconds
        let elapsed = { Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000 }
        var buffer = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        var headerEnd: Int?
        while headerEnd == nil {
            let n = recv(client, &chunk, chunk.count, 0)
            if n <= 0 { return }
            if elapsed() > Server.headerSeconds { return send(client, plain(408, "the request took too long to arrive")) }
            buffer.append(contentsOf: chunk[0..<n])
            headerEnd = Server.find([13, 10, 13, 10], in: buffer)
            if headerEnd == nil, buffer.count > Server.maxHeader { return refuse(client, plain(431, "request headers are too large")) }
        }
        guard let end = headerEnd, let head = String(bytes: buffer[0..<end], encoding: .utf8) else {
            return send(client, plain(400, "bad request"))
        }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { return send(client, plain(400, "bad request")) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return send(client, plain(400, "bad request")) }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return refuse(client, plain(411, "send a Content-Length")) }
        var length = 0
        if let raw = headers["content-length"] {
            guard let n = Int(raw), n >= 0 else { return send(client, plain(400, "bad Content-Length")) }
            guard n <= Server.maxBody else { return refuse(client, plain(413, "the request is larger than 4 MB")) }
            length = n
        }
        var body = Array(buffer[(end + 4)...])
        // curl asks before sending a large body, and waits a second for an answer that used never to come.
        if body.count < length, headers["expect"]?.lowercased() == "100-continue" { write(client, Array("HTTP/1.1 100 Continue\r\n\r\n".utf8)) }
        while body.count < length {
            let n = recv(client, &chunk, min(chunk.count, length - body.count), 0)
            if n <= 0 { return }
            if elapsed() > Server.requestSeconds { return send(client, plain(408, "the request took too long to arrive")) }
            body.append(contentsOf: chunk[0..<n])
        }
        if body.count > length { body.removeLast(body.count - length) }

        let target = String(start[1])
        let pieces = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let path = String(pieces[0]).removingPercentEncoding, path.hasPrefix("/") else {
            return send(client, plain(400, "bad request"))
        }
        var query: [String: String] = [:]
        if pieces.count == 2 {
            for pair in pieces[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let decode = { (s: Substring) in s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(s) }
                query[decode(kv[0])] = kv.count == 2 ? decode(kv[1]) : ""
            }
        }
        var response = handler(HTTPRequest(method: String(start[0]).uppercased(), path: path, query: query, headers: headers, body: Data(body), peer: peer(client)))
        if start[0] == "HEAD" { response.headers["Content-Length"] = String(response.body.count); response.body = Data() }
        send(client, response)
    }

    /// The address at the other end of a connection, or nothing when it has already gone.
    private func peer(_ client: Int32) -> String {
        var from = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let known = withUnsafeMutablePointer(to: &from) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(client, $0, &length) }
        }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard known == 0, inet_ntop(AF_INET, &from.sin_addr, &text, socklen_t(INET_ADDRSTRLEN)) != nil else { return "" }
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Answers before the whole request has arrived. Closing with bytes still unread makes the system reset the connection,
    /// and the client sees a failure in place of the answer, so what is on its way is read and dropped first, within reason.
    private func refuse(_ client: Int32, _ response: HTTPResponse) {
        send(client, response)
        shutdown(client, Int32(SHUT_WR))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let started = DispatchTime.now().uptimeNanoseconds
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var dropped = 0
        while dropped < 64 * 1024 * 1024, DispatchTime.now().uptimeNanoseconds - started < 10_000_000_000 {
            let n = recv(client, &chunk, chunk.count, 0)
            if n <= 0 { return }
            dropped += n
        }
    }

    private func plain(_ status: Int, _ message: String) -> HTTPResponse {
        HTTPResponse(status: status, contentType: "text/plain; charset=utf-8", body: Data((message + "\n").utf8))
    }

    private static func find(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard hay.count >= needle.count else { return nil }
        for i in 0...(hay.count - needle.count) where hay[i] == needle[0] && Array(hay[i..<i + needle.count]) == needle { return i }
        return nil
    }

    private static let reasons = [200: "OK", 201: "Created", 304: "Not Modified", 400: "Bad Request", 401: "Unauthorized",
                                  403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 408: "Request Timeout", 409: "Conflict", 411: "Length Required",
                                  413: "Content Too Large", 429: "Too Many Requests", 431: "Request Header Fields Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]

    private func send(_ client: Int32, _ response: HTTPResponse) {
        var head = "HTTP/1.1 \(response.status) \(Server.reasons[response.status] ?? "OK")\r\n"
        var headers = response.headers
        headers["Content-Type"] = response.contentType
        if headers["Content-Length"] == nil { headers["Content-Length"] = String(response.body.count) }
        headers["Connection"] = "close"
        headers["X-Content-Type-Options"] = "nosniff"
        headers["X-Frame-Options"] = "DENY"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: ""))\r\n"
        }
        var bytes = Array((head + "\r\n").utf8)
        bytes.append(contentsOf: response.body)
        write(client, bytes)
    }

    private func write(_ client: Int32, _ bytes: [UInt8]) {
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { Foundation.send(client, $0.baseAddress, $0.count, 0) }
            if n <= 0 { return }
            sent += n
        }
    }
}
