import Foundation

public struct Request: Codable {
    public var client: String
    public var args: [String]
    /// Asks for `times` in the reply. For measuring.
    public var times: Bool?
    /// From a script: nobody is asked for anything.
    public var headless: Bool?
    public init(client: String, args: [String], headless: Bool? = nil) { self.client = client; self.args = args; self.headless = headless }
}

public struct SocketError: Error, CustomStringConvertible {
    public var description: String
    init(_ what: String) { description = what + (errno == 0 ? "" : ": " + String(cString: strerror(errno))) }
}

/// The engine's directory: ours, a real directory, and closed to every other user (R2).
public func engineDirectory() throws -> String {
    let path = ProcessInfo.processInfo.environment["QUICKHAND_DIR"] ?? NSHomeDirectory() + "/Library/Application Support/quickhand"
    errno = 0
    if mkdir(path, 0o700) != 0 && errno != EEXIST { throw SocketError("cannot make \(path)") }
    errno = 0
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
        throw SocketError("\(path) has to be a directory of this user with mode 0700")
    }
    return path
}

/// One end of a connection: a line of JSON each way.
public final class Connection {
    private let fd: Int32
    private var buffer = Data()
    private static let longest = 1 << 20

    init(fd: Int32) {
        self.fd = fd
        // Process wide, because SO_NOSIGPIPE cannot be set on a socket whose peer has already gone.
        signal(SIGPIPE, SIG_IGN)
    }

    deinit { close(fd) }

    /// Nil when no engine listens.
    public static func open(_ directory: String) throws -> Connection? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("socket") }
        let connection = Connection(fd: fd)
        let result = try withAddress(directory) { connect(fd, $0, $1) }
        guard result == 0 else { return nil }
        guard connection.sameUser else { throw SocketError("the engine belongs to another user") }
        return connection
    }

    var sameUser: Bool {
        var uid = uid_t(), gid = gid_t()
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    public func ask(_ request: Request) throws -> Reply {
        try send(request)
        guard let line = try line() else { throw SocketError("the engine closed the connection") }
        return try JSONDecoder().decode(Reply.self, from: line)
    }

    func send(_ message: some Encodable) throws {
        var data = try JSONEncoder().encode(message)
        data.append(0x0A)
        try data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = write(fd, bytes.baseAddress! + sent, bytes.count - sent)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw SocketError("write") }
                sent += n
            }
        }
    }

    /// Nil at the end of the connection.
    func line() throws -> Data? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<end])
                buffer = Data(buffer[(end + 1)...])
                return line
            }
            guard buffer.count < Self.longest else { throw SocketError("message too long") }
            let n = read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return nil }
            buffer.append(contentsOf: chunk[..<n])
        }
    }
}

private func withAddress<R>(_ directory: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) throws -> R {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array((directory + "/engine.sock").utf8)
    guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { errno = 0; throw SocketError("the socket path is too long") }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

/// Listens until a client asks it to stop. Connections wait in parallel, answers are given one at a time.
public func serve(_ directory: String, answer: @escaping (Request) -> Reply) throws {
    errno = 0
    // The lock and not the socket file says whether an engine runs, because the file outlives a crash.
    let lock = open(directory + "/engine.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw SocketError("an engine is already running") }
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    guard listener >= 0 else { throw SocketError("socket") }
    let path = directory + "/engine.sock"
    unlink(path)
    umask(0o077)
    guard try withAddress(directory, { bind(listener, $0, $1) }) == 0, listen(listener, SOMAXCONN) == 0 else { throw SocketError("cannot listen") }

    let one = NSLock()
    while true {
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else {
            if errno == EINTR || errno == ECONNABORTED { continue }
            throw SocketError("accept")
        }
        let connection = Connection(fd: fd)
        guard connection.sameUser else { continue }
        Thread.detachNewThread {
            while let line = try? connection.line() {
                guard let request = try? JSONDecoder().decode(Request.self, from: line) else {
                    try? connection.send(Reply(ok: false, text: "bad_request not a request"))
                    return
                }
                if request.args == ["stop"] {
                    unlink(path)
                    try? connection.send(Reply(ok: true, text: "stopped"))
                    exit(0)
                }
                let reply = one.withLock { autoreleasepool { answer(request) } }
                guard (try? connection.send(reply)) != nil else { return }
            }
        }
    }
}
