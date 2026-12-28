import AppKit

/// Leave the current main-queue job before entering AppKit's termination loop.
/// Otherwise a .terminateLater delegate can block its own MainActor cleanup.
public func terminateAfterRelaunch() {
    RunLoop.main.perform {
        MainActor.assumeIsolated { NSApp.terminate(nil) }
    }
}

/// Let LaunchServices finish opening the successor before waiting for the old
/// process. The old copy may be awaiting that callback before it can quit.
@MainActor
public final class RelaunchGate: NSObject, NSApplicationDelegate {
    private let previous: NSRunningApplication
    private let makeDelegate: @MainActor () -> any NSApplicationDelegate
    private var installedDelegate: (any NSApplicationDelegate)?
    /// The old copy hangs. True waits on, false quits this one.
    private let keepWaiting: @MainActor () async -> Bool

    public init(previous: NSRunningApplication, keepWaiting: @escaping @MainActor () async -> Bool, makeDelegate: @escaping @MainActor () -> any NSApplicationDelegate) {
        self.previous = previous
        self.keepWaiting = keepWaiting
        self.makeDelegate = makeDelegate
    }

    private var previousExited: Bool {
        if previous.isTerminated { return true }
        // Background-only apps do not always publish a termination notification.
        return kill(previous.processIdentifier, 0) == -1 && errno == ESRCH
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            while !previousExited {
                let deadline = ContinuousClock.now + .seconds(5)
                while !previousExited && ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if !previousExited, !(await confirmWait()) {
                    terminateAfterRelaunch()
                    return
                }
            }
            // These resources include the database, input monitor and exclusive hotkeys.
            let delegate = makeDelegate()
            installedDelegate = delegate
            NSApp.delegate = delegate
            delegate.applicationDidFinishLaunching?(notification)
        }
    }

    private func confirmWait() async -> Bool {
        guard !previousExited else { return true }
        let goesOn = await keepWaiting()
        return previousExited || goesOn
    }
}
