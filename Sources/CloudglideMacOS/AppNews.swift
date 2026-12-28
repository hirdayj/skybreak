import ApplicationServices
import CloudglideCore
import Foundation

/// Hears it from an app when something in it changed. So a step that worked is known at once, and nothing waits a fixed time.
final class AppNews: @unchecked Sendable {
    private static let names = [
        kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification, kAXSheetCreatedNotification,
        kAXUIElementDestroyedNotification, kAXValueChangedNotification, kAXTitleChangedNotification, kAXMenuOpenedNotification, kAXMenuClosedNotification, kAXCreatedNotification,
        kAXSelectedChildrenChangedNotification, kAXSelectedRowsChangedNotification, kAXSelectedCellsChangedNotification, kAXRowCountChangedNotification, kAXSelectedTextChangedNotification,
        kAXRowExpandedNotification, kAXRowCollapsedNotification, kAXLayoutChangedNotification,
    ]

    private let lock = NSLock()
    private var observers: [pid_t: AXObserver] = [:]
    private var heard: [pid_t: (count: Int, at: Double)] = [:]
    private var loop: CFRunLoop?
    private let ready = DispatchSemaphore(value: 0)

    init() {
        let thread = Thread { [weak self] in
            // A run loop without anything in it ends at once.
            var context = CFRunLoopSourceContext()
            let keep = CFRunLoopSourceCreate(nil, 0, &context)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), keep, .defaultMode)
            self?.lock.withLock { self?.loop = CFRunLoopGetCurrent() }
            self?.ready.signal()
            CFRunLoopRun()
        }
        thread.name = "skybreak.app-news"
        thread.start()
        _ = ready.wait(timeout: .now() + 1)
    }

    deinit {
        for observer in observers.values { CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(observer)) }
        if let loop { CFRunLoopStop(loop) }
    }

    func listen(to pid: pid_t) {
        guard lock.withLock({ observers[pid] == nil && loop != nil }) else { return }
        var made: AXObserver?
        let call: AXObserverCallback = { _, element, _, me in
            guard let me else { return }
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success else { return }
            Unmanaged<AppNews>.fromOpaque(me).takeUnretainedValue().hear(pid)
        }
        guard AXObserverCreate(pid, call, &made) == .success, let made else { return }
        let app = AppThing.app(pid).element, me = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.names { AXObserverAddNotification(made, app, name as CFString, me) }
        lock.withLock {
            observers[pid] = made
            if let loop { CFRunLoopAddSource(loop, AXObserverGetRunLoopSource(made), .defaultMode) }
        }
    }

    private func hear(_ pid: pid_t) { lock.withLock { heard[pid] = ((heard[pid]?.count ?? 0) + 1, MonotonicClock.nowMs()) } }

    func count(_ pid: pid_t) -> Int { lock.withLock { heard[pid]?.count ?? 0 } }
    func lastAt(_ pid: pid_t) -> Double { lock.withLock { heard[pid]?.at ?? 0 } }
}
