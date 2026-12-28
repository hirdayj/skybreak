import Darwin
import Foundation

/// A provider can spawn a helper that inherits its pipes. Even after the parent exits, EOF may never arrive.
/// Drain the last bytes, then fail closed instead of accepting a partial reply or leaving a worker behind.
enum ProviderPipe {
    static func drain(_ pipe: Pipe, from process: Process, receive: (Data) -> Void) -> Bool {
        let handle = pipe.fileHandleForReading
        defer { try? handle.close() }
        let fd = handle.fileDescriptor
        var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var bytes = [UInt8](repeating: 0, count: 65_536)
        var end: DispatchTime?
        while true {
            if let end {
                if DispatchTime.now() >= end { return false }
            } else if !process.isRunning {
                end = .now() + .milliseconds(500)
            }
            let ready = poll(&item, 1, 100)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { return false }
            // POLLHUP can arrive together with the last bytes. Only a zero-byte read is EOF.
            let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if count == 0 { return true }
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0 else { return false }
            receive(Data(bytes.prefix(count)))
        }
    }

    /// The provider may exit with a helper still holding stdin open and nobody reading it.
    static func write(_ data: Data, to pipe: Pipe, process: Process) -> Bool {
        let handle = pipe.fileHandleForWriting
        defer { try? handle.close() }
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { return false }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            guard let start = bytes.baseAddress else { return bytes.isEmpty }
            var sent = 0
            var item = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            while sent < bytes.count {
                guard process.isRunning else { return false }
                let n = Darwin.write(fd, start.advanced(by: sent), bytes.count - sent)
                if n > 0 { sent += n; continue }
                if n < 0 && errno == EINTR { continue }
                guard n < 0, errno == EAGAIN else { return false }
                if poll(&item, 1, 100) < 0 && errno != EINTR { return false }
            }
            return true
        }
    }

    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) {
            if pid > 0 && process.isRunning { _ = Darwin.kill(pid, SIGKILL) }
        }
    }
}
