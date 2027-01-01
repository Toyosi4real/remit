import Foundation
import RemitCore
import Testing
@testable import remit

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// A server on a port of its own that answers with what it understood of the request. It runs until the tests end.
private func echoServer() throws -> Server {
    signal(SIGPIPE, SIG_IGN)
    let server = try Server(host: "127.0.0.1", port: 0)
    Thread.detachNewThread {
        server.run { r in
            let query = r.query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
            return HTTPResponse(status: 200, contentType: "text/plain", body: Data("\(r.method) \(r.path) [\(query)] \(r.headers["x-name"] ?? "-") \(r.body.count):\(String(decoding: r.body.prefix(20), as: UTF8.self))".utf8))
        }
    }
    return server
}

/// Sends the parts one after another over one connection and returns everything that came back.
private func exchange(_ server: Server, _ parts: [String]) throws -> String {
    let fd = socket(AF_INET, streamType, 0)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = in_port_t(server.port).bigEndian
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
    let connected = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    try #require(connected == 0)
    for (i, part) in parts.enumerated() {
        if i > 0 { usleep(30_000) }
        let bytes = Array(part.utf8)
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
            if n <= 0 { break }
            sent += n
        }
    }
    shutdown(fd, Int32(SHUT_WR))
    var out = [UInt8](), chunk = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = recv(fd, &chunk, chunk.count, 0)
        if n <= 0 { break }
        out.append(contentsOf: chunk[0..<n])
    }
    return String(decoding: out, as: UTF8.self)
}

@Suite struct ServerTests {
    @Test func readsARequestHoweverItArrives() throws {
        let server = try echoServer()
        let whole = try exchange(server, ["POST /api/a%20b?q=x+y&d=1%2F2&flag HTTP/1.1\r\nHost: localhost\r\nX-Name:  Ana \r\nContent-Length: 5\r\n\r\nhello"])
        #expect(whole.hasPrefix("HTTP/1.1 200 OK\r\n") && whole.hasSuffix("\r\n\r\nPOST /api/a b [d=1/2&flag=&q=x y] Ana 5:hello"))
        #expect(whole.contains("X-Content-Type-Options: nosniff\r\n") && whole.contains("Connection: close\r\n"))
        // Cut in the middle of a header, of the blank line and of the body.
        let split = try exchange(server, ["POST /x HT", "TP/1.1\r\ncontent-LENGTH: 5\r\n\r", "\nhe", "llo"])
        #expect(split.hasSuffix("POST /x [] - 5:hello"))
    }

    @Test func answersHeadWithTheLengthAndNoBody() throws {
        let server = try echoServer()
        let answer = try exchange(server, ["HEAD /x HTTP/1.1\r\n\r\n"])
        #expect(answer.contains("Content-Length: 15\r\n") && answer.hasSuffix("\r\n\r\n"))
    }

    @Test func refusesWhatItCannotRead() throws {
        let server = try echoServer()
        let status = { (request: String) in try String(exchange(server, [request]).dropFirst(9).prefix(3)) }
        #expect(try status("nonsense\r\n\r\n") == "400")
        #expect(try status("GET /x HTTP/1.1\r\nno colon here\r\n\r\n") == "400")
        #expect(try status("GET /%zz HTTP/1.1\r\n\r\n") == "400")
        #expect(try status("POST /x HTTP/1.1\r\nContent-Length: -4\r\n\r\n") == "400")
        #expect(try status("POST /x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n") == "411")
        #expect(try status("POST /x HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n") == "413")
        #expect(try status("GET /x HTTP/1.1\r\nX-Name: " + String(repeating: "a", count: 17_000)) == "431")
    }

    @Test func aBodyThatIsTooLargeStillGetsAnAnswer() throws {
        let server = try echoServer()
        let size = Server.maxBody + 500_000
        let answer = try exchange(server, ["POST /x HTTP/1.1\r\nContent-Length: \(size)\r\n\r\n", String(repeating: "a", count: size)])
        #expect(answer.hasPrefix("HTTP/1.1 413 ") && answer.contains("larger than 4 MB"))
    }

    @Test func aClientThatAsksFirstIsToldToGoOn() throws {
        let server = try echoServer()
        let answer = try exchange(server, ["POST /x HTTP/1.1\r\nContent-Length: 5\r\nExpect: 100-continue\r\n\r\n", "hello"])
        #expect(answer.hasPrefix("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\n") && answer.hasSuffix("5:hello"))
        // One that is going to be refused is refused instead.
        #expect(try exchange(server, ["POST /x HTTP/1.1\r\nContent-Length: 99999999\r\nExpect: 100-continue\r\n\r\n"]).hasPrefix("HTTP/1.1 413 "))
    }

    @Test func aTakenPortIsReportedAsTaken() throws {
        let server = try echoServer()
        #expect { _ = try Server(host: "127.0.0.1", port: server.port) } throws: { "\($0)".contains("port \(server.port) is already in use") }
        #expect { _ = try Server(host: "example.com", port: 0) } throws: { "\($0)".contains("not an IPv4 address") }
    }
}
