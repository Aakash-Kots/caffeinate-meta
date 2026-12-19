import Darwin
import Foundation

public enum SocketError: Error, CustomStringConvertible {
    case pathTooLong(String)
    case system(String, Int32)
    case malformedResponse

    public var description: String {
        switch self {
        case .pathTooLong(let path): "socket path is too long: \(path)"
        case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
        case .malformedResponse: "the service sent a response we couldn't read"
        }
    }
}

enum UnixSocket {
    static func address(for path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw SocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    static func setTimeout(_ fd: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size)
    }

    /// Reads until a newline or EOF, up to `limit` bytes.
    static func readLine(_ fd: Int32, limit: Int = 1 << 20) -> Data {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n <= 0 { break }
            data.append(contentsOf: chunk.prefix(n))
            if chunk.prefix(n).contains(UInt8(ascii: "\n")) { break }
        }
        if let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
            data = data.prefix(upTo: newline)
        }
        return data
    }

    static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n <= 0 { return }
                offset += n
            }
        }
    }
}

/// Serves one JSON request per connection on a Unix domain socket.
/// Connections are handled one at a time on a background thread.
public final class SocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Request) -> Response

    public let path: String
    private let handler: Handler
    private var listener: Int32 = -1

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    public func start() throws {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }

        var address = try UnixSocket.address(for: path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("bind", code)
        }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("listen", code)
        }
        listener = fd

        let thread = Thread { [self] in acceptLoop(fd) }
        thread.name = "caffeinate-meta.socket"
        thread.start()
    }

    public func stop() {
        if listener >= 0 {
            close(listener)
            listener = -1
        }
        unlink(path)
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            serve(client)
            close(client)
        }
    }

    private func serve(_ client: Int32) {
        UnixSocket.setTimeout(client, seconds: 2)
        let line = UnixSocket.readLine(client)
        let response: Response
        if let request = try? WireFormat.decoder().decode(Request.self, from: line) {
            response = handler(request)
        } else {
            response = .failure("expected one line of JSON like {\"command\":\"status\"}")
        }
        guard var data = try? WireFormat.encoder().encode(response) else { return }
        data.append(UInt8(ascii: "\n"))
        UnixSocket.writeAll(client, data)
    }
}

public enum SocketClient {
    public static func send(_ request: Request, to path: String, timeoutSeconds: Int = 2) throws -> Response {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        defer { close(fd) }
        UnixSocket.setTimeout(fd, seconds: timeoutSeconds)

        var address = try UnixSocket.address(for: path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw SocketError.system("connect", errno) }

        var data = try WireFormat.encoder().encode(request)
        data.append(UInt8(ascii: "\n"))
        UnixSocket.writeAll(fd, data)
        shutdown(fd, SHUT_WR)

        let reply = UnixSocket.readLine(fd)
        guard let response = try? WireFormat.decoder().decode(Response.self, from: reply) else {
            throw SocketError.malformedResponse
        }
        return response
    }
}
