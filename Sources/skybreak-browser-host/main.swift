import SkybreakBrowser
import Darwin
import Foundation

// Skybreak's native messaging host. The browser starts it when the Skybreak extension connects, passing the
// extension's origin as the first argument; it relays messages to the Skybreak app (NativeHostRelay).

signal(SIGPIPE, SIG_IGN)

let origin = CommandLine.arguments.dropFirst().first { $0.hasPrefix("chrome-extension://") } ?? ""
guard BrowserBridgeProtocol.isAllowedOrigin(origin) else {
    let caller = origin.isEmpty ? "a caller that is not the Skybreak extension" : origin
    FileHandle.standardError.write(Data("skybreak-browser-host: not starting for \(caller)\n".utf8))
    exit(2)
}

let relay = NativeHostRelay(configuration: NativeHostRelay.Configuration(origin: origin))
exit(relay.run())
