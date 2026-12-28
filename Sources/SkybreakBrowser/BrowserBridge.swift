// From Benson by Kenvero (MIT), see THIRD_PARTY.md. Changed for Skybreak.
import AppKit
import Foundation

/// The app's end of the browser extension: a local socket only this user can open, which the host program connects to.
/// Each browser profile with the extension is one connection.
public final class BrowserBridge: @unchecked Sendable {
    public static let shared = BrowserBridge()

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var socketPath = ""
    private var connections: [Int: BrowserConnection] = [:]
    /// The profile whose window was in front last, by browser.
    private var lastInFront: [pid_t: Int] = [:]
    private var nextID = 1
    private var changed: (@Sendable () -> Void)?

    public init() {}

    /// Called on any thread when a browser connects or goes away.
    public func onChange(_ action: @escaping @Sendable () -> Void) { lock.withLock { changed = action } }

    public func start(socketPath path: String = BridgeSocket.defaultPath()) throws {
        try lock.withLock {
            guard listenFD < 0 else { return }
            let fd = try BridgeSocket.listen(at: path)
            listenFD = fd
            socketPath = path
            let accepter = Thread { [weak self] in self?.acceptLoop(fd) }
            accepter.name = "skybreak-browser-bridge"
            accepter.start()
        }
    }

    public func stop() {
        let (fd, path, open) = lock.withLock {
            defer { listenFD = -1; connections.removeAll() }
            return (listenFD, socketPath, Array(connections.values))
        }
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
            unlink(path)
        }
        for connection in open { connection.close() }
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            admit(client)
        }
    }

    /// Only the same user may connect. Which browser it is comes from the system, not from the host's own word.
    private func admit(_ fd: Int32) {
        guard BridgeSocket.peerUID(fd) == getuid() else {
            close(fd)
            return
        }
        BridgeSocket.setNoSigPipe(fd)
        let browserPID = BridgeSocket.peerPID(fd).flatMap(BridgeSocket.parentPID) ?? 0
        let connection = lock.withLock { () -> BrowserConnection in
            let made = BrowserConnection(id: nextID, fd: fd, browserPID: browserPID)
            nextID += 1
            connections[made.id] = made
            return made
        }
        connection.start { [weak self] connection in
            guard let self else { return }
            let tell = self.lock.withLock { () -> (@Sendable () -> Void)? in
                if connection.isClosed { self.connections.removeValue(forKey: connection.id) }
                return self.changed
            }
            tell?()
        }
    }

    /// Connections whose extension has answered.
    public func ready() -> [BrowserConnection] {
        lock.withLock { connections.values.filter(\.isReady) }.sorted { $0.id < $1.id }
    }

    /// The names of the browsers that are connected, each once.
    public func browserNames() -> [String] {
        ready().map(\.displayName).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The page in front in the browser `pid`. With several profiles open, the one whose window was used last.
    public func page(browserPID pid: pid_t) async -> ExtensionPageBrowser? {
        let mine = ready().filter { $0.browserPID == pid }
        guard mine.count > 1 else { return mine.first.map(ExtensionPageBrowser.init) }
        // All at once, and the first one that says "in front" is enough. One that hangs doesn't hold up the rest.
        let states = AsyncStream<(BrowserConnection, WireState?)> { out in
            for connection in mine {
                Task {
                    let state = try? await connection.request(.state, BridgeParams(), as: WireState.self, timeout: 0.5)
                    out.yield((connection, state))
                }
            }
        }
        var answered: [BrowserConnection] = [], heard = 0
        for await (connection, state) in states {
            heard += 1
            if let state {
                if state.window.focused {
                    lock.withLock { lastInFront[pid] = connection.id }
                    return ExtensionPageBrowser(connection)
                }
                answered.append(connection)
            }
            if heard == mine.count { break }
        }
        // Another app is in front. Then it is the profile that was used last.
        let last = lock.withLock { lastInFront[pid] }
        return (answered.first { $0.id == last } ?? answered.min { $0.id < $1.id }).map(ExtensionPageBrowser.init)
    }

    /// Extensions still running an older version load the files the app has put in place.
    public func reloadOutdated(current version: String) {
        for connection in ready() where connection.extensionVersion != version { connection.reloadOnce() }
    }
}

/// One browser profile: requests out, answers back by number.
public final class BrowserConnection: @unchecked Sendable {
    typealias Raw = Swift.Result<Data, BrowserBridgeError>

    public let id: Int
    public let browserPID: pid_t
    private let fd: Int32
    private let writeLock = NSLock()
    private let lock = NSLock()
    private var waiting: [Int: @Sendable (Raw) -> Void] = [:]
    private var nextRequest = 1
    private var closed = false
    private var hello: HelloResult?
    private var askedToReload = false
    private var changed: (@Sendable (BrowserConnection) -> Void)?

    init(id: Int, fd: Int32, browserPID: pid_t) {
        self.id = id
        self.fd = fd
        self.browserPID = browserPID
    }

    public var isClosed: Bool { lock.withLock { closed } }
    public var isReady: Bool { lock.withLock { !closed && hello != nil } }
    public var extensionVersion: String { lock.withLock { hello?.extension.version } ?? "" }
    public var displayName: String {
        (browserPID > 0 ? NSRunningApplication(processIdentifier: browserPID)?.localizedName : nil) ?? lock.withLock { hello?.browser.name } ?? "Browser"
    }

    /// In front of the other apps.
    func comesForward() { if browserPID > 0 { NSRunningApplication(processIdentifier: browserPID)?.activate() } }

    func start(_ onChange: @escaping @Sendable (BrowserConnection) -> Void) {
        lock.withLock { changed = onChange }
        let reader = Thread { [self] in readLoop() }
        reader.name = "skybreak-browser-connection"
        reader.start()
    }

    func close() {
        let left = lock.withLock { () -> [@Sendable (Raw) -> Void] in
            guard !closed else { return [] }
            closed = true
            defer { waiting.removeAll() }
            return Array(waiting.values)
        }
        shutdown(fd, SHUT_RDWR)
        for answer in left { answer(.failure(BrowserBridgeError(.lostConnection, "The browser went away before it answered."))) }
    }

    private func readLoop() {
        while !isClosed, let frame = try? FramedIO.readFrame(fd: fd, maxBytes: NativeMessageFraming.maxFromBrowser) { route(frame) }
        close()
        // Nothing may still be writing when the number is given back to the system.
        writeLock.withLock { _ = Darwin.close(fd) }
        lock.withLock { changed }?(self)
    }

    private func route(_ frame: Data) {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(BridgeHeader.self, from: frame) else { return }
        if header.event == "host" {
            guard let host = try? decoder.decode(BridgeEvent<HostHello>.self, from: frame),
                  BrowserBridgeProtocol.isAllowedOrigin(host.data.origin) else { return close() }
            sayHello()
            return
        }
        guard let id = header.id, header.ok != nil else { return }
        lock.withLock { waiting.removeValue(forKey: id) }?(.success(frame))
    }

    private func sayHello() {
        var params = BridgeParams()
        params.app = "Skybreak"
        params.appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        params.protocol = BrowserBridgeProtocol.version
        send(.hello, params, timeout: 10) { [weak self] raw in
            guard let self else { return }
            guard let hello = try? Self.decode(raw, as: HelloResult.self), hello.protocol == BrowserBridgeProtocol.version else { return self.close() }
            let tell = self.lock.withLock { () -> (@Sendable (BrowserConnection) -> Void)? in
                self.hello = hello
                return self.changed
            }
            tell?(self)
        }
    }

    func reloadOnce() {
        guard lock.withLock({ defer { askedToReload = true }; return !askedToReload }) else { return }
        send(.reload, BridgeParams(), timeout: 2) { _ in }
    }

    private func send(_ method: BridgeMethod, _ params: BridgeParams, timeout: TimeInterval, answer: @escaping @Sendable (Raw) -> Void) {
        let number = lock.withLock { () -> Int? in
            guard !closed else { return nil }
            defer { nextRequest += 1 }
            waiting[nextRequest] = answer
            return nextRequest
        }
        guard let number else { return answer(.failure(BrowserBridgeError(.notConnected, "The browser is not connected."))) }
        guard let data = try? JSONEncoder().encode(BridgeRequest(id: number, method: method.rawValue, params: params)),
              data.count <= NativeMessageFraming.maxToBrowser else {
            return finish(number, .failure(BrowserBridgeError(.badRequest, "The request is too large.")))
        }
        let wrote = writeLock.withLock {
            !isClosed && (try? FramedIO.writeFrame(fd: fd, data, maxBytes: NativeMessageFraming.maxToBrowser)) != nil
        }
        guard wrote else {
            finish(number, .failure(BrowserBridgeError(.notConnected, "The browser is not connected.")))
            return close()
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(number, .failure(BrowserBridgeError(.timeout, "The browser did not answer in time.")))
        }
    }

    private func finish(_ number: Int, _ result: Raw) { lock.withLock { waiting.removeValue(forKey: number) }?(result) }

    static func decode<Result: Decodable>(_ raw: Raw, as type: Result.Type) throws -> Result {
        let data = try raw.get()
        guard let answer = try? JSONDecoder().decode(BridgeResponse<Result>.self, from: data) else {
            throw BrowserBridgeError(.invalidResponse, "The browser's answer could not be read.")
        }
        if answer.ok, let result = answer.result { return result }
        throw BrowserBridgeError(answer.error.flatMap { BridgeErrorCode(rawValue: $0.code) } ?? .unknown, answer.error?.message ?? "")
    }

    func request<Result: Decodable & Sendable>(_ method: BridgeMethod, _ params: BridgeParams, as type: Result.Type, timeout: TimeInterval) async throws -> Result {
        let raw: Raw = await withCheckedContinuation { continuation in
            send(method, params, timeout: timeout) { continuation.resume(returning: $0) }
        }
        do { return try Self.decode(raw, as: type) } catch let error as BrowserBridgeError where error.code == .canceled {
            await Self.stopLock.withLock { Self.stop }?()
            throw error
        }
    }

    private static let stopLock = NSLock()
    nonisolated(unsafe) private static var stop: (@Sendable () async -> Void)?
    /// "Cancel" on the bar Chrome shows while it is steered. It means Stop, whatever was going on, so the app hears it before anything else goes on.
    public static func onCancel(_ stop: @escaping @Sendable () async -> Void) { stopLock.withLock { Self.stop = stop } }
}
