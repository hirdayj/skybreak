import Foundation
import AppKit
import CoreGraphics
import ApplicationServices
import CloudglideCore

public enum AccessibleDesktopError: Error, LocalizedError, Sendable {
    case uncertainOutcome(String)

    public var errorDescription: String? {
        switch self {
        case .uncertainOutcome(let message):
            return message
        }
    }
}

/// Shortcuts, looking for words on the page, and what `HandCommand` does, in the app in front (English and Spanish).
/// Uses only the focused window's Accessibility tree (no screenshots, no LLM, no per-app recipes).
/// Returns `nil` only before emitting input when an instruction is not direct, ambiguous, risky, or not matched.
/// Once a desktop input has been emitted, unverifiable outcomes throw `AccessibleDesktopError` instead of returning `nil`.
public enum AccessibleDesktop {

    @MainActor
    public static func performIfRecognized(
        _ text: String,
        input: MacOSInputController
    ) async throws -> String? {
        try Task.checkCancellation()

        guard AXIsProcessTrusted() else { return nil }
        guard let request = DesktopRequest.parse(text) else { return nil }
        guard let app = captureFrontmostApp() else { return nil }

        // Never operate on Cloudglide itself or on credential/security prompts.
        if app.pid == ProcessInfo.processInfo.processIdentifier { return nil }
        if let ownBundle = Bundle.main.bundleIdentifier, !ownBundle.isEmpty, app.bundleID == ownBundle {
            return nil
        }

        let safety = SafetyPolicy()
        if DesktopRequest.isRestrictedSecurityApp(appName: app.appName, bundleID: app.bundleID) {
            return nil
        }

        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                switch request {
                case .shortcut(let kind):
                    return try await performShortcut(
                        kind: kind,
                        app: app,
                        safety: safety,
                        input: input
                    )

                case .findInPage(let query):
                    return try await performFindInPage(
                        query: query,
                        app: app,
                        safety: safety,
                        input: input
                    )

                // Everything else goes to the page or to a model.
                case .point, .click, .typeText, .scroll: return nil
                }
            } catch is CancellationError {
                await input.releaseAllHeldInputs()
                throw CancellationError()
            } catch let error as AccessibleDesktopError {
                await input.releaseAllHeldInputs()
                if Task.isCancelled {
                    throw CancellationError()
                }
                throw error
            } catch {
                await input.releaseAllHeldInputs()
                if Task.isCancelled {
                    throw CancellationError()
                }
                return nil
            }
        } onCancel: {
            Task {
                await input.releaseAllHeldInputs()
            }
        }
    }

    // MARK: - Scrolling

    @MainActor
    private static func performScroll(
        direction: DesktopRequest.ScrollDirection,
        amount: Int,
        app: FocusedAppInfo,
        safety: SafetyPolicy,
        input: MacOSInputController,
        onMove: @escaping @MainActor @Sendable (Point2D, String) -> Void
    ) async throws -> String? {
        let displays = ScreenCaptureService.enumerateDisplays()
        guard !displays.isEmpty else { return nil }

        let (totalDX, totalDY): (Double, Double) = {
            let mag = Double(amount)
            switch direction {
            case .down: return (0, -mag)
            case .up: return (0, mag)
            case .right: return (-mag, 0)
            case .left: return (mag, 0)
            }
        }()

        let probeAction = DesktopAction(
            kind: .scroll,
            deltaX: totalDX,
            deltaY: totalDY,
            reason: "Scroll \(direction.rawValue)"
        )
        let assessment = safety.assess(action: probeAction, targetApp: app.appName, bundleID: app.bundleID)
        if assessment.tier == .forbidden || assessment.tier == .consequential {
            return nil
        }

        let scrollContext = try await runOffMain {
            try await AXInspector.findScrollContext(app: app, displays: displays)
        }
        try Task.checkCancellation()

        guard let scrollTarget = scrollContext else { return nil }

        let statusLabel: String
        switch direction {
        case .down: statusLabel = "Scrolling down"
        case .up: statusLabel = "Scrolling up"
        case .left: statusLabel = "Scrolling left"
        case .right: statusLabel = "Scrolling right"
        }
        onMove(scrollTarget.point, statusLabel)

        guard let ctx = makeSyntheticContext(for: scrollTarget.point, app: app, displays: displays) else {
            return nil
        }

        // Dispatch scroll in 3 smooth cancellable steps using marked CGEvents.
        let scrollUncertain = AccessibleDesktopError.uncertainOutcome(
            "Sent scroll input, but could not confirm the view moved."
        )
        let steps = 3
        let stepDX = totalDX / Double(steps)
        let stepDY = totalDY / Double(steps)
        var emittedInput = false

        for step in 0..<steps {
            try Task.checkCancellation()
            guard let front = captureFrontmostApp(), front.pid == app.pid else {
                if emittedInput {
                    throw scrollUncertain
                }
                return nil
            }
            let stepAction = DesktopAction(
                kind: .scroll,
                x: step == 0 ? ctx.pixelPoint.x : nil,
                y: step == 0 ? ctx.pixelPoint.y : nil,
                deltaX: stepDX,
                deltaY: stepDY,
                reason: "Scroll \(direction.rawValue)"
            )
            emittedInput = true
            let outcome: ActionOutcome
            do {
                outcome = try await input.execute(action: stepAction, frame: ctx.frame, mapper: ctx.mapper)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw scrollUncertain
            }
            guard outcome.succeeded else {
                throw scrollUncertain
            }
            if step + 1 < steps {
                try await Task.sleep(for: .milliseconds(22))
            }
        }

        for delayMs in [UInt64(90), 140, 200] {
            try await Task.sleep(for: .milliseconds(delayMs))
            try Task.checkCancellation()

            guard let afterApp = captureFrontmostApp(), afterApp.pid == app.pid else {
                throw scrollUncertain
            }

            let verification: AXScrollVerification
            do {
                verification = try await runOffMain {
                    AXInspector.verifyScroll(before: scrollTarget, direction: direction, app: app)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw scrollUncertain
            }
            try Task.checkCancellation()

            switch verification {
            case .moved:
                switch direction {
                case .down: return "Scrolled down."
                case .up: return "Scrolled up."
                case .left: return "Scrolled left."
                case .right: return "Scrolled right."
                }
            case .alreadyAtBoundary:
                switch direction {
                case .down: return "Already at the bottom."
                case .up: return "Already at the top."
                case .left: return "Already at the left edge."
                case .right: return "Already at the right edge."
                }
            case .unverified:
                continue
            }
        }

        throw scrollUncertain
    }

    // MARK: - Everyday Shortcuts

    @MainActor
    private static func performShortcut(
        kind: DesktopRequest.ShortcutKind,
        app: FocusedAppInfo,
        safety: SafetyPolicy,
        input: MacOSInputController
    ) async throws -> String? {
        let displays = ScreenCaptureService.enumerateDisplays()
        guard !displays.isEmpty else { return nil }

        if kind == .zoomIn || kind == .zoomOut {
            let zoomDelta: Double = (kind == .zoomIn) ? 180 : -180
            let zoomDescription = (kind == .zoomIn) ? "Zoom in (scroll)" : "Zoom out (scroll)"
            let zoomAction = DesktopAction(
                kind: .scroll,
                deltaX: 0,
                deltaY: zoomDelta,
                modifiers: ["cmd"],
                reason: zoomDescription
            )
            let zoomAssessment = safety.assess(action: zoomAction, targetApp: app.appName, bundleID: app.bundleID)
            if zoomAssessment.tier == .forbidden || zoomAssessment.tier == .consequential {
                return nil
            }
            let targetPoint = CGEvent(source: nil).map { Point2D(x: $0.location.x, y: $0.location.y) } ?? displays[0].cgBounds.center
            guard let ctx = makeSyntheticContext(for: targetPoint, app: app, displays: displays) else {
                return nil
            }
            guard let currentApp = captureFrontmostApp(), currentApp.pid == app.pid else {
                return nil
            }
            let outcome = try await input.execute(action: zoomAction, frame: ctx.frame, mapper: ctx.mapper)
            try Task.checkCancellation()
            guard outcome.succeeded else { return nil }
            return kind == .zoomIn ? "Zoomed in." : "Zoomed out."
        }

        let (key, modifiers, description): (String, [String], String) = {
            switch kind {
            case .copy: return ("c", ["cmd"], "Copy selection")
            case .selectAll: return ("a", ["cmd"], "Select all")
            case .nextTab: return ("tab", ["ctrl"], "Next tab")
            case .previousTab: return ("tab", ["ctrl", "shift"], "Previous tab")
            case .newTab: return ("t", ["cmd"], "New tab")
            case .newWindow: return ("n", ["cmd"], "New window")
            case .closeTab: return ("w", ["cmd"], "Close tab")
            case .reload: return ("r", ["cmd"], "Reload page")
            case .addressBar: return ("l", ["cmd"], "Focus address bar")
            case .goBack: return ("[", ["cmd"], "Go back")
            case .goForward: return ("]", ["cmd"], "Go forward")
            case .save: return ("s", ["cmd"], "Save")
            case .zoomIn: return ("=", ["cmd"], "Zoom in")
            case .zoomOut: return ("-", ["cmd"], "Zoom out")
            case .tabKey: return ("tab", [], "Tab")
            case .shiftTabKey: return ("tab", ["shift"], "Shift+Tab")
            case .escape: return ("escape", [], "Escape")
            case .undo: return ("z", ["cmd"], "Undo")
            case .redo: return ("z", ["cmd", "shift"], "Redo")
            case .find: return ("f", ["cmd"], "Find")
            }
        }()

        let action = DesktopAction(kind: .pressKey, key: key, modifiers: modifiers, reason: description)
        let assessment = safety.assess(action: action, targetApp: app.appName, bundleID: app.bundleID)
        if assessment.tier == .forbidden || assessment.tier == .consequential {
            return nil
        }

        // Extra safety for mutating or credential-sensitive shortcuts.
        let isTerminal = DesktopRequest.isTerminalApp(appName: app.appName, bundleID: app.bundleID)
        if (kind == .undo || kind == .redo || kind == .tabKey || kind == .shiftTabKey || kind == .closeTab || kind == .save) && isTerminal {
            return nil
        }
        if (kind == .undo || kind == .redo || kind == .closeTab || kind == .save) && safety.consequentialBundleIDs.contains(app.bundleID) {
            return nil
        }

        let prePasteboardCount = NSPasteboard.general.changeCount
        let preSnapshot = try await runOffMain {
            AXInspector.captureShortcutSnapshot(app: app)
        }
        try Task.checkCancellation()

        // Never copy from, select inside, or mutate credential fields or embedded terminals.
        if preSnapshot.focusedIsCredential && (kind == .copy || kind == .selectAll || kind == .undo || kind == .redo || kind == .tabKey || kind == .shiftTabKey) {
            return nil
        }
        if preSnapshot.focusedIsTerminal && (kind == .undo || kind == .redo || kind == .tabKey || kind == .shiftTabKey) {
            return nil
        }
        if preSnapshot.isPermissionDialog {
            return nil
        }

        guard let ctx = makeSyntheticContext(for: displays[0].cgBounds.center, app: app, displays: displays) else {
            return nil
        }

        guard let currentApp = captureFrontmostApp(), currentApp.pid == app.pid else {
            return nil
        }

        let shortcutUncertain = AccessibleDesktopError.uncertainOutcome(
            "Sent \"\(description)\", but could not confirm the outcome."
        )
        let outcome: ActionOutcome
        do {
            outcome = try await input.execute(action: action, frame: ctx.frame, mapper: ctx.mapper)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw shortcutUncertain
        }
        try Task.checkCancellation()
        guard outcome.succeeded else {
            throw shortcutUncertain
        }

        let initialSettleMs: UInt64 = (kind == .nextTab || kind == .previousTab || kind == .find) ? 110 : 80
        for delayMs in [initialSettleMs, 140, 200] {
            try await Task.sleep(for: .milliseconds(delayMs))
            try Task.checkCancellation()

            let postPasteboardCount = NSPasteboard.general.changeCount
            let postSnapshot: AXShortcutSnapshot
            do {
                postSnapshot = try await runOffMain {
                    AXInspector.captureShortcutSnapshot(app: app)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw shortcutUncertain
            }
            try Task.checkCancellation()

            if let reply = verifyShortcutOutcome(
                kind: kind,
                prePasteboardCount: prePasteboardCount,
                postPasteboardCount: postPasteboardCount,
                preSnapshot: preSnapshot,
                postSnapshot: postSnapshot
            ) {
                return reply
            }
        }

        throw shortcutUncertain
    }

    private static func verifyShortcutOutcome(
        kind: DesktopRequest.ShortcutKind,
        prePasteboardCount: Int,
        postPasteboardCount: Int,
        preSnapshot: AXShortcutSnapshot,
        postSnapshot: AXShortcutSnapshot
    ) -> String? {
        switch kind {
        case .copy:
            guard postPasteboardCount != prePasteboardCount else { return nil }
            return "Copied to clipboard."

        case .selectAll:
            let selectionChanged = postSnapshot.selectionRangeLength > 0 &&
                (postSnapshot.selectionRangeLength != preSnapshot.selectionRangeLength ||
                 postSnapshot.selectionRangeLocation != preSnapshot.selectionRangeLocation ||
                 postSnapshot.selectedTextNonEmpty)
            let itemsChanged = postSnapshot.selectedChildCount > 0 && postSnapshot.selectedChildCount != preSnapshot.selectedChildCount
            guard selectionChanged || itemsChanged else { return nil }
            return "Selected all."

        case .nextTab:
            guard postSnapshot.windowTitle != preSnapshot.windowTitle ||
                    postSnapshot.selectedTabSignature != preSnapshot.selectedTabSignature ||
                    postSnapshot.focusedSignature != preSnapshot.focusedSignature else {
                return nil
            }
            return "Switched to next tab."

        case .previousTab:
            guard postSnapshot.windowTitle != preSnapshot.windowTitle ||
                    postSnapshot.selectedTabSignature != preSnapshot.selectedTabSignature ||
                    postSnapshot.focusedSignature != preSnapshot.focusedSignature else {
                return nil
            }
            return "Switched to previous tab."

        case .tabKey:
            guard postSnapshot.focusedSignature != preSnapshot.focusedSignature ||
                    postSnapshot.focusedFrame != preSnapshot.focusedFrame ||
                    postSnapshot.selectionRangeLocation != preSnapshot.selectionRangeLocation ||
                    postSnapshot.focusedValueLength != preSnapshot.focusedValueLength else {
                return nil
            }
            return "Pressed Tab."

        case .shiftTabKey:
            guard postSnapshot.focusedSignature != preSnapshot.focusedSignature ||
                    postSnapshot.focusedFrame != preSnapshot.focusedFrame ||
                    postSnapshot.selectionRangeLocation != preSnapshot.selectionRangeLocation else {
                return nil
            }
            return "Moved to previous field."

        case .escape:
            guard postSnapshot.windowTitle != preSnapshot.windowTitle ||
                    postSnapshot.windowCount != preSnapshot.windowCount ||
                    postSnapshot.sheetCount != preSnapshot.sheetCount ||
                    postSnapshot.focusedSignature != preSnapshot.focusedSignature ||
                    postSnapshot.frontmostPID != preSnapshot.frontmostPID else {
                return nil
            }
            return "Pressed Escape."

        case .find:
            guard postSnapshot.focusedSignature != preSnapshot.focusedSignature ||
                    postSnapshot.windowChildCount != preSnapshot.windowChildCount ||
                    postSnapshot.focusedRole == "AXSearchField" ||
                    postSnapshot.focusedRole == "AXTextField" else {
                return nil
            }
            return "Opened Find."

        case .newTab:
            guard postSnapshot.windowTitle != preSnapshot.windowTitle ||
                    postSnapshot.selectedTabSignature != preSnapshot.selectedTabSignature ||
                    postSnapshot.focusedSignature != preSnapshot.focusedSignature ||
                    postSnapshot.windowChildCount != preSnapshot.windowChildCount else {
                return nil
            }
            return "Opened new tab."

        case .newWindow:
            guard postSnapshot.windowCount > preSnapshot.windowCount || postSnapshot.windowTitle != preSnapshot.windowTitle else { return nil }
            return "Opened a new window."

        case .closeTab:
            guard postSnapshot.windowTitle != preSnapshot.windowTitle ||
                    postSnapshot.selectedTabSignature != preSnapshot.selectedTabSignature ||
                    postSnapshot.windowCount != preSnapshot.windowCount ||
                    postSnapshot.focusedSignature != preSnapshot.focusedSignature else {
                return nil
            }
            return "Closed tab."

        case .reload:
            return "Reloaded."

        case .addressBar:
            guard postSnapshot.focusedSignature != preSnapshot.focusedSignature ||
                    postSnapshot.focusedRole == "AXTextField" ||
                    postSnapshot.focusedRole == "AXComboBox" ||
                    postSnapshot.focusedRole == "AXSearchField" else {
                return nil
            }
            return "Focused address bar."

        case .goBack:
            guard postSnapshot.windowTitle != preSnapshot.windowTitle ||
                    postSnapshot.focusedSignature != preSnapshot.focusedSignature ||
                    postSnapshot.windowChildCount != preSnapshot.windowChildCount else {
                return nil
            }
            return "Went back."

        case .goForward:
            guard postSnapshot.windowTitle != preSnapshot.windowTitle ||
                    postSnapshot.focusedSignature != preSnapshot.focusedSignature ||
                    postSnapshot.windowChildCount != preSnapshot.windowChildCount else {
                return nil
            }
            return "Went forward."

        case .save:
            return "Saved."

        case .zoomIn:
            return "Zoomed in."

        case .zoomOut:
            return "Zoomed out."

        case .undo:
            guard postSnapshot.focusedValue != preSnapshot.focusedValue ||
                    postSnapshot.selectionRangeLocation != preSnapshot.selectionRangeLocation ||
                    postSnapshot.selectionRangeLength != preSnapshot.selectionRangeLength ||
                    postSnapshot.windowTitle != preSnapshot.windowTitle else {
                return nil
            }
            return "Undid last change."

        case .redo:
            guard postSnapshot.focusedValue != preSnapshot.focusedValue ||
                    postSnapshot.selectionRangeLocation != preSnapshot.selectionRangeLocation ||
                    postSnapshot.selectionRangeLength != preSnapshot.selectionRangeLength ||
                    postSnapshot.windowTitle != preSnapshot.windowTitle else {
                return nil
            }
            return "Redid change."
        }
    }

    // MARK: - Native Find in Page (Cmd+F + verbatim typeText + AX verification)

    @MainActor
    private static func performFindInPage(
        query: String,
        app: FocusedAppInfo,
        safety: SafetyPolicy,
        input: MacOSInputController
    ) async throws -> String? {
        let displays = ScreenCaptureService.enumerateDisplays()
        guard !displays.isEmpty else { return nil }
        if DesktopRequest.isTerminalApp(appName: app.appName, bundleID: app.bundleID) {
            return nil
        }

        let findAction = DesktopAction(kind: .pressKey, key: "f", modifiers: ["cmd"], reason: "Find on page")
        let assessment = safety.assess(action: findAction, targetApp: app.appName, bundleID: app.bundleID)
        if assessment.tier == .forbidden || assessment.tier == .consequential {
            return nil
        }

        let preSnapshot = try await runOffMain {
            AXInspector.captureShortcutSnapshot(app: app)
        }
        try Task.checkCancellation()
        if preSnapshot.isPermissionDialog || preSnapshot.focusedIsCredential || preSnapshot.focusedIsTerminal {
            return nil
        }

        guard let ctx = makeSyntheticContext(for: displays[0].cgBounds.center, app: app, displays: displays) else {
            return nil
        }
        guard let currentApp = captureFrontmostApp(), currentApp.pid == app.pid else {
            return nil
        }

        let findOutcome = try await input.execute(action: findAction, frame: ctx.frame, mapper: ctx.mapper)
        try Task.checkCancellation()
        guard findOutcome.succeeded else { return nil }

        // Brief settle so the native Find bar opens and takes focus cleanly.
        try await Task.sleep(for: .milliseconds(95))
        try Task.checkCancellation()

        guard let afterFindApp = captureFrontmostApp(), afterFindApp.pid == app.pid else {
            throw AccessibleDesktopError.uncertainOutcome("Opened Find, but the active window changed.")
        }

        let typeAction = DesktopAction(kind: .typeText, text: query, reason: "Find \"\(query)\"")
        let typeOutcome = try await input.execute(action: typeAction, frame: ctx.frame, mapper: ctx.mapper)
        try Task.checkCancellation()
        guard typeOutcome.succeeded else {
            throw AccessibleDesktopError.uncertainOutcome("Opened Find, but could not type \"\(query)\".")
        }

        for delayMs in [UInt64(85), UInt64(150)] {
            try await Task.sleep(for: .milliseconds(delayMs))
            try Task.checkCancellation()
            let postSnapshot = try await runOffMain {
                AXInspector.captureShortcutSnapshot(app: app)
            }
            let valueMatches = postSnapshot.focusedValue.localizedCaseInsensitiveContains(query)
                || DesktopRequest.fold(postSnapshot.focusedValue).contains(DesktopRequest.fold(query))
            let focusChanged = postSnapshot.focusedSignature != preSnapshot.focusedSignature
                || postSnapshot.windowChildCount != preSnapshot.windowChildCount
                || postSnapshot.focusedRole == "AXSearchField"
                || postSnapshot.focusedRole == "AXTextField"
            if valueMatches || focusChanged {
                return "Found \"\(query)\" on page."
            }
        }
        throw AccessibleDesktopError.uncertainOutcome("Searched for \"\(query)\", but could not verify the find bar.")
    }

    // MARK: - Helpers

    @MainActor
    private static func captureFrontmostApp() -> FocusedAppInfo? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        guard pid > 0 else { return nil }
        return FocusedAppInfo(
            pid: pid,
            appName: app.localizedName ?? "Desktop",
            bundleID: app.bundleIdentifier ?? ""
        )
    }

    private struct SyntheticInputContext: Sendable {
        let frame: ScreenFrame
        let mapper: CoordinateMapper
        let pixelPoint: Point2D
    }

    private static func makeSyntheticContext(
        for cgPoint: Point2D,
        app: FocusedAppInfo,
        displays: [DisplayDescriptor]
    ) -> SyntheticInputContext? {
        guard !displays.isEmpty else { return nil }
        let primaryHeight = displays.first(where: \.isPrimary)?.cgBounds.height ?? displays[0].cgBounds.height
        let display = displays.first(where: {
            cgPoint.x >= $0.cgBounds.minX && cgPoint.x < $0.cgBounds.maxX &&
            cgPoint.y >= $0.cgBounds.minY && cgPoint.y < $0.cgBounds.maxY
        }) ?? displays.first(where: {
            cgPoint.x >= $0.cgBounds.minX && cgPoint.x <= $0.cgBounds.maxX &&
            cgPoint.y >= $0.cgBounds.minY && cgPoint.y <= $0.cgBounds.maxY
        }) ?? displays.first(where: \.isPrimary) ?? displays[0]

        guard display.cgBounds.width > 0, display.cgBounds.height > 0 else { return nil }

        // 10x virtual pixel space preserves sub-point accuracy through CoordinateMapper without any capture.
        let imageWidth = max(1, Int((display.cgBounds.width * 10.0).rounded()))
        let imageHeight = max(1, Int((display.cgBounds.height * 10.0).rounded()))

        let normX = (cgPoint.x - display.cgBounds.minX) / display.cgBounds.width
        let normY = (cgPoint.y - display.cgBounds.minY) / display.cgBounds.height
        let px = min(max(normX * Double(imageWidth), 0.0), Double(imageWidth - 1))
        let py = min(max(normY * Double(imageHeight), 0.0), Double(imageHeight - 1))

        let frame = ScreenFrame(
            sequence: 0,
            monotonicMs: MonotonicClock.nowMs(),
            display: display,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            jpegData: Data(),
            perceptualHash: 0,
            frontmostApp: app.appName,
            frontmostBundleID: app.bundleID
        )
        return SyntheticInputContext(
            frame: frame,
            mapper: CoordinateMapper(primaryDisplayHeight: primaryHeight),
            pixelPoint: Point2D(x: px, y: py)
        )
    }

    /// Runs blocking AX IPC work on a detached worker task while forwarding cancellation.
    private static func runOffMain<T: Sendable>(
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let worker = Task.detached(priority: .userInitiated) {
            try await work()
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}

// MARK: - Internal Sendable Models

private struct FocusedAppInfo: Sendable, Equatable {
    let pid: pid_t
    let appName: String
    let bundleID: String
}

/// Thread-safe Sendable wrapper for immutable CFTypeRef AXUIElement handles.
private struct AXElementBox: @unchecked Sendable {
    let raw: AXUIElement
}

private struct AXScrollTarget: Sendable {
    let point: Point2D
    let verticalBar: AXElementBox?
    let horizontalBar: AXElementBox?
    let preVerticalValue: Double?
    let preHorizontalValue: Double?
    let sampledChildren: [(AXElementBox, Point2D)]
}

private enum AXScrollVerification: Sendable {
    case moved
    case alreadyAtBoundary
    case unverified
}

private struct AXShortcutSnapshot: Sendable {
    let frontmostPID: pid_t
    let windowTitle: String
    let windowCount: Int
    let sheetCount: Int
    let windowChildCount: Int
    let focusedSignature: String
    let focusedRole: String
    let focusedFrame: Rect2D?
    let focusedValue: String
    let focusedValueLength: Int
    let selectionRangeLocation: Int
    let selectionRangeLength: Int
    let selectedTextNonEmpty: Bool
    let selectedChildCount: Int
    let selectedTabSignature: String
    let focusedIsCredential: Bool
    let focusedIsTerminal: Bool
    let isPermissionDialog: Bool
}

// MARK: - Accessibility Tree Inspector (Off-Main)

private enum AXInspector {
    private static let axMessagingTimeoutSeconds: Float = 0.25
    private static let sheetsAttribute = "AXSheets"

    // MARK: - Scroll Context & Verification

    static func findScrollContext(app: FocusedAppInfo, displays: [DisplayDescriptor]) async throws -> AXScrollTarget? {
        let axApp = createAppElement(pid: app.pid)
        guard let rootWindow = focusedOrMainWindow(of: axApp) else { return nil }
        let activeRoot = activeSheet(of: rootWindow) ?? rootWindow
        guard let winFrame = copyFrame(activeRoot),
              let fallbackPoint = visiblePointOnScreen(for: winFrame, windowFrame: winFrame, displays: displays) else {
            return nil
        }

        // BFS for the largest visible AXScrollArea or AXWebArea inside the focused window.
        let deadlineMs = MonotonicClock.nowMs() + 260.0
        var queue: [(AXUIElement, Int)] = [(activeRoot, 0)]
        var head = 0
        var visited = 0
        var bestScrollEl: AXUIElement?
        var bestArea = 0.0
        var bestPoint = fallbackPoint

        while head < queue.count && visited < 220 {
            if visited % 8 == 0 {
                try Task.checkCancellation()
                if MonotonicClock.nowMs() >= deadlineMs { break }
            }
            if visited > 0 && visited % 40 == 0 {
                await Task.yield()
            }

            let (el, depth) = queue[head]
            head += 1
            visited += 1

            let role = copyString(el, kAXRoleAttribute) ?? ""
            if role == "AXScrollArea" || role == "AXWebArea" {
                if let frame = copyFrame(el),
                   let pt = visiblePointOnScreen(for: frame, windowFrame: winFrame, displays: displays) {
                    let area = frame.width * frame.height
                    if area > bestArea {
                        bestArea = area
                        bestScrollEl = el
                        bestPoint = pt
                    }
                }
            }

            guard depth < 8 else { continue }
            for child in copyPreferredChildren(of: el, limit: 40) {
                if queue.count >= 400 { break }
                queue.append((child, depth + 1))
            }
        }

        // Hit-test the scroll point to make sure we scroll the focused app and not an overlapping window.
        let systemWide = AXUIElementCreateSystemWide()
        var hitRef: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWide, Float(bestPoint.x), Float(bestPoint.y), &hitRef) == .success,
           let hitEl = hitRef {
            var hitPID: pid_t = 0
            if AXUIElementGetPid(hitEl, &hitPID) == .success, hitPID != app.pid {
                return nil
            }
        }

        let scrollContainer = bestScrollEl ?? activeRoot
        let vBar = copyElement(scrollContainer, kAXVerticalScrollBarAttribute)
        let hBar = copyElement(scrollContainer, kAXHorizontalScrollBarAttribute)
        let preV = vBar.flatMap { copyDouble($0, kAXValueAttribute) }
        let preH = hBar.flatMap { copyDouble($0, kAXValueAttribute) }
        let sampled = sampleVisibleChildPositions(in: scrollContainer, limit: 4)

        return AXScrollTarget(
            point: bestPoint,
            verticalBar: vBar.map { AXElementBox(raw: $0) },
            horizontalBar: hBar.map { AXElementBox(raw: $0) },
            preVerticalValue: preV,
            preHorizontalValue: preH,
            sampledChildren: sampled
        )
    }

    static func verifyScroll(
        before: AXScrollTarget,
        direction: DesktopRequest.ScrollDirection,
        app: FocusedAppInfo
    ) -> AXScrollVerification {
        let isVertical = (direction == .up || direction == .down)

        if isVertical, let bar = before.verticalBar, let pre = before.preVerticalValue,
           let post = copyDouble(bar.raw, kAXValueAttribute) {
            if abs(post - pre) >= 0.001 {
                return .moved
            }
            if direction == .up && pre <= 0.001 { return .alreadyAtBoundary }
            if direction == .down && pre >= 0.999 { return .alreadyAtBoundary }
        }

        if !isVertical, let bar = before.horizontalBar, let pre = before.preHorizontalValue,
           let post = copyDouble(bar.raw, kAXValueAttribute) {
            if abs(post - pre) >= 0.001 {
                return .moved
            }
            if direction == .left && pre <= 0.001 { return .alreadyAtBoundary }
            if direction == .right && pre >= 0.999 { return .alreadyAtBoundary }
        }

        for (childBox, prePos) in before.sampledChildren {
            if let postFrame = copyFrame(childBox.raw) {
                let delta = isVertical ? abs(postFrame.y - prePos.y) : abs(postFrame.x - prePos.x)
                if delta >= 2.0 {
                    return .moved
                }
            }
        }

        return .unverified
    }

    // MARK: - Shortcut Snapshot

    static func captureShortcutSnapshot(app: FocusedAppInfo) -> AXShortcutSnapshot {
        let currentPID = frontmostPIDViaSystemWide() ?? app.pid
        let axApp = createAppElement(pid: app.pid)
        let rootWindow = focusedOrMainWindow(of: axApp)
        let activeRoot = rootWindow.flatMap { activeSheet(of: $0) } ?? rootWindow
        let windowTitle = rootWindow.flatMap { copyString($0, kAXTitleAttribute) } ?? ""
        let windowRole = activeRoot.flatMap { copyString($0, kAXRoleAttribute) } ?? ""
        let windowSubrole = activeRoot.flatMap { copyString($0, kAXSubroleAttribute) } ?? ""
        let windowCount = copyElementArray(axApp, kAXWindowsAttribute).count
        let sheetCount = rootWindow.map { copyElementArray($0, sheetsAttribute).count } ?? 0
        let windowChildCount = rootWindow.map { copyElementArray($0, kAXChildrenAttribute).count } ?? 0

        let focused = copyElement(axApp, kAXFocusedUIElementAttribute)
        let focusedRole = focused.flatMap { copyString($0, kAXRoleAttribute) } ?? ""
        let focusedSubrole = focused.flatMap { copyString($0, kAXSubroleAttribute) } ?? ""
        let focusedFrame = focused.flatMap { copyFrame($0) }
        let focusedVal = focused.flatMap { copyString($0, kAXValueAttribute) } ?? ""
        let focusedSig = focusedElementSignature(in: axApp)

        let range = focused.flatMap { copySelectedRange($0) }
        let selectedText = focused.flatMap { copyString($0, kAXSelectedTextAttribute) } ?? ""
        let selectedChildCount = focused.map {
            max(copyElementArray($0, kAXSelectedChildrenAttribute).count, copyElementArray($0, kAXSelectedRowsAttribute).count)
        } ?? 0

        let selectedTabSig = rootWindow.flatMap { findSelectedTabSignature(in: $0) } ?? ""
        let labels = focused.map { collectContextLabels(of: $0, ancestorDepth: 5) } ?? []
        let isCred = focused != nil && DesktopRequest.isCredentialField(
            role: focusedRole,
            subrole: focusedSubrole,
            labels: labels,
            value: focusedVal
        )
        let isTerm = DesktopRequest.isEmbeddedTerminalContext(labels: labels)
        let dialogTexts = activeRoot.map { collectQuickStaticTexts(from: $0, limit: 10) } ?? []
        let isPerm = DesktopRequest.isPermissionDialogContext(
            windowRole: windowRole,
            windowSubrole: windowSubrole,
            contextTexts: [windowTitle] + dialogTexts
        )

        return AXShortcutSnapshot(
            frontmostPID: currentPID,
            windowTitle: windowTitle,
            windowCount: windowCount,
            sheetCount: sheetCount,
            windowChildCount: windowChildCount,
            focusedSignature: focusedSig,
            focusedRole: focusedRole,
            focusedFrame: focusedFrame,
            focusedValue: String(focusedVal.prefix(512)),
            focusedValueLength: focusedVal.count,
            selectionRangeLocation: range?.location ?? -1,
            selectionRangeLength: range?.length ?? 0,
            selectedTextNonEmpty: !selectedText.isEmpty,
            selectedChildCount: selectedChildCount,
            selectedTabSignature: selectedTabSig,
            focusedIsCredential: isCred,
            focusedIsTerminal: isTerm,
            isPermissionDialog: isPerm
        )
    }

    // MARK: - AX Primitive Helpers

    private static func createAppElement(pid: pid_t) -> AXUIElement {
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, axMessagingTimeoutSeconds)
        return el
    }

    private static func focusedOrMainWindow(of axApp: AXUIElement) -> AXUIElement? {
        copyElement(axApp, kAXFocusedWindowAttribute) ?? copyElement(axApp, kAXMainWindowAttribute)
    }

    private static func activeSheet(of window: AXUIElement) -> AXUIElement? {
        if let sheet = copyElementArray(window, sheetsAttribute).first {
            return sheet
        }
        for child in copyElementArray(window, kAXChildrenAttribute).prefix(12) {
            let role = copyString(child, kAXRoleAttribute) ?? ""
            if role == "AXSheet" {
                return child
            }
        }
        return nil
    }

    private static func visiblePointOnScreen(
        for rect: Rect2D,
        windowFrame: Rect2D?,
        displays: [DisplayDescriptor]
    ) -> Point2D? {
        guard rect.width >= 4, rect.height >= 4,
              rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite else {
            return nil
        }

        var visible = rect
        if let win = windowFrame, win.width > 0, win.height > 0 {
            let minX = max(visible.minX, win.minX)
            let minY = max(visible.minY, win.minY)
            let maxX = min(visible.maxX, win.maxX)
            let maxY = min(visible.maxY, win.maxY)
            guard maxX - minX >= 4, maxY - minY >= 4 else { return nil }
            visible = Rect2D(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }

        for display in displays {
            let b = display.cgBounds
            let minX = max(visible.minX, b.minX)
            let minY = max(visible.minY, b.minY)
            let maxX = min(visible.maxX, b.maxX)
            let maxY = min(visible.maxY, b.maxY)
            if maxX - minX >= 4 && maxY - minY >= 4 {
                return Point2D(x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
            }
        }
        return nil
    }

    private static func collectContextLabels(of element: AXUIElement, ancestorDepth: Int) -> [String] {
        var labels: [String] = []
        var current: AXUIElement? = element
        for _ in 0...ancestorDepth {
            guard let el = current else { break }
            for attr in [kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, "AXPlaceholderValue", "AXIdentifier"] {
                if let s = copyString(el, attr), !s.isEmpty {
                    labels.append(s)
                }
            }
            if let titleElText = copyTitleUIElementText(el), !titleElText.isEmpty {
                labels.append(titleElText)
            }
            if let domClasses = copyStringArray(el, "AXDOMClassList"), !domClasses.isEmpty {
                labels.append(domClasses.joined(separator: " "))
            }
            let role = copyString(el, kAXRoleAttribute) ?? ""
            if role == "AXWindow" || role == "AXApplication" { break }
            current = copyElement(el, kAXParentAttribute)
        }
        return labels
    }

    private static func collectQuickStaticTexts(from root: AXUIElement, limit: Int) -> [String] {
        var texts: [String] = []
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0
        var visited = 0
        while head < queue.count && visited < 70 && texts.count < limit {
            let (el, depth) = queue[head]
            head += 1
            visited += 1
            let role = copyString(el, kAXRoleAttribute) ?? ""
            if role == "AXStaticText" {
                let val = copyShortStringValue(el)
                let title = copyString(el, kAXTitleAttribute) ?? ""
                let text = !val.isEmpty ? val : title
                if !text.isEmpty && text.count <= 240 {
                    texts.append(text)
                }
            }
            guard depth < 5 else { continue }
            for child in copyPreferredChildren(of: el, limit: 16) {
                queue.append((child, depth + 1))
            }
        }
        return texts
    }

    private static func sampleVisibleChildPositions(in container: AXUIElement, limit: Int) -> [(AXElementBox, Point2D)] {
        var samples: [(AXElementBox, Point2D)] = []
        var queue: [(AXUIElement, Int)] = [(container, 0)]
        var head = 0
        var visited = 0
        while head < queue.count && visited < 40 && samples.count < limit {
            let (el, depth) = queue[head]
            head += 1
            visited += 1
            if depth > 0 {
                let role = copyString(el, kAXRoleAttribute) ?? ""
                if role != "AXScrollBar" && role != "AXValueIndicator", let frame = copyFrame(el) {
                    samples.append((AXElementBox(raw: el), Point2D(x: frame.x, y: frame.y)))
                }
            }
            guard depth < 3 else { continue }
            for child in copyPreferredChildren(of: el, limit: 10) {
                queue.append((child, depth + 1))
            }
        }
        return samples
    }

    private static func findSelectedTabSignature(in window: AXUIElement) -> String? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var head = 0
        var visited = 0
        while head < queue.count && visited < 90 {
            let (el, depth) = queue[head]
            head += 1
            visited += 1
            let role = copyString(el, kAXRoleAttribute) ?? ""
            if role == "AXTabGroup" {
                for tab in copyElementArray(el, kAXTabsAttribute).prefix(32) {
                    let selected = copyBool(tab, kAXSelectedAttribute) == true || copyInt(tab, kAXValueAttribute) == 1
                    if selected {
                        let title = copyString(tab, kAXTitleAttribute) ?? copyString(tab, kAXDescriptionAttribute) ?? ""
                        let frame = copyFrame(tab)
                        return "\(title)|\(Int(frame?.x ?? 0))|\(Int(frame?.y ?? 0))"
                    }
                }
            }
            guard depth < 5 else { continue }
            for child in copyPreferredChildren(of: el, limit: 20) {
                queue.append((child, depth + 1))
            }
        }
        return nil
    }

    private static func focusedElementSignature(in axApp: AXUIElement) -> String {
        guard let focused = copyElement(axApp, kAXFocusedUIElementAttribute) else { return "none" }
        let role = copyString(focused, kAXRoleAttribute) ?? ""
        let title = copyString(focused, kAXTitleAttribute) ?? copyString(focused, kAXDescriptionAttribute) ?? ""
        let frame = copyFrame(focused)
        let fx = Int((frame?.x ?? -1).rounded())
        let fy = Int((frame?.y ?? -1).rounded())
        let fw = Int((frame?.width ?? -1).rounded())
        let fh = Int((frame?.height ?? -1).rounded())
        return "\(role)|\(title.prefix(40))|\(fx),\(fy),\(fw),\(fh)"
    }

    private static func frontmostPIDViaSystemWide() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        guard let appEl = copyElement(system, kAXFocusedApplicationAttribute) else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(appEl, &pid) == .success ? pid : nil
    }

    private static func copyPreferredChildren(of element: AXUIElement, limit: Int) -> [AXUIElement] {
        let visible = copyElementArray(element, kAXVisibleChildrenAttribute)
        if !visible.isEmpty {
            return Array(visible.prefix(limit))
        }
        return Array(copyElementArray(element, kAXChildrenAttribute).prefix(limit))
    }

    private static func copyElement(_ element: AXUIElement, _ attr: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let ref,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return nil
        }
        return (ref as! AXUIElement)
    }

    private static func copyElementArray(_ element: AXUIElement, _ attr: String) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let arr = ref as? [AXUIElement] else {
            return []
        }
        return arr
    }

    private static func copyString(_ element: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let str = ref as? String else {
            return nil
        }
        return str.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func copyStringArray(_ element: AXUIElement, _ attr: String) -> [String]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let arr = ref as? [String] else {
            return nil
        }
        return arr
    }

    private static func copyShortStringValue(_ element: AXUIElement) -> String {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &ref) == .success,
              let ref else {
            return ""
        }
        if let str = ref as? String {
            return String(str.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        }
        if let num = ref as? NSNumber {
            return num.stringValue
        }
        return ""
    }

    private static func copyTitleUIElementText(_ element: AXUIElement) -> String? {
        guard let titleEl = copyElement(element, kAXTitleUIElementAttribute) else { return nil }
        let val = copyShortStringValue(titleEl)
        if !val.isEmpty { return val }
        return copyString(titleEl, kAXTitleAttribute)
    }

    private static func copyBool(_ element: AXUIElement, _ attr: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let num = ref as? NSNumber else {
            return nil
        }
        return num.boolValue
    }

    private static func copyInt(_ element: AXUIElement, _ attr: String) -> Int? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let num = ref as? NSNumber else {
            return nil
        }
        return num.intValue
    }

    private static func copyDouble(_ element: AXUIElement, _ attr: String) -> Double? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let num = ref as? NSNumber else {
            return nil
        }
        return num.doubleValue
    }

    private static func copySelectedRange(_ element: AXUIElement) -> CFRange? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &ref) == .success,
              let ref,
              CFGetTypeID(ref) == AXValueGetTypeID() else {
            return nil
        }
        let axVal = ref as! AXValue
        guard AXValueGetType(axVal) == .cfRange else { return nil }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(axVal, .cfRange, &range) else { return nil }
        return range
    }

    private static func copyFrame(_ element: AXUIElement) -> Rect2D? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        let posVal = posRef as! AXValue
        let sizeVal = sizeRef as! AXValue
        guard AXValueGetType(posVal) == .cgPoint, AXValueGetType(sizeVal) == .cgSize else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posVal, .cgPoint, &pt), AXValueGetValue(sizeVal, .cgSize, &sz) else {
            return nil
        }
        guard sz.width > 0, sz.height > 0 else { return nil }
        return Rect2D(x: Double(pt.x), y: Double(pt.y), width: Double(sz.width), height: Double(sz.height))
    }

}

private extension Rect2D {
    var center: Point2D {
        Point2D(x: x + width * 0.5, y: y + height * 0.5)
    }
}

// MARK: - Small commands by hand

extension AccessibleDesktop {
    /// A click where the pointer was, a number of pages, or a key combination, in the app in front. Nil when nothing was done:
    /// then a model has a look, and asks where asking is due. `known`: what a connected browser says is there.
    @MainActor
    public static func perform(_ command: HandCommand, at pointed: PointedAt?, known: String? = nil, input: MacOSInputController) async throws -> String? {
        guard AXIsProcessTrusted(), !command.needsCare, AccessibilityService.sensitiveCaptureReason() == nil, let app = captureFrontmostApp(),
              app.pid != ProcessInfo.processInfo.processIdentifier, !DesktopRequest.isRestrictedSecurityApp(appName: app.appName, bundleID: app.bundleID) else { return nil }
        let safety = SafetyPolicy()
        switch command {
        case .scrollPages(let way, let count):
            return try await performScroll(direction: way, amount: count * HandCommand.pageHeight, app: app, safety: safety, input: input, onMove: { _, _ in })

        case .keys(let key, let modifiers):
            let action = DesktopAction(kind: .pressKey, key: key, modifiers: modifiers, reason: command.label)
            // In mail and chat apps a shortcut can send. In a terminal it can do anything.
            guard safety.assess(action: action, targetApp: app.appName, bundleID: app.bundleID).tier == .reversible,
                  !safety.consequentialBundleIDs.contains(app.bundleID), !DesktopRequest.isTerminalApp(appName: app.appName, bundleID: app.bundleID) else { return nil }
            let before = try await runOffMain { AXInspector.captureShortcutSnapshot(app: app) }
            guard !before.focusedIsCredential, !before.focusedIsTerminal, !before.isPermissionDialog else { return nil }
            let displays = ScreenCaptureService.enumerateDisplays()
            guard let display = displays.first, let ctx = makeSyntheticContext(for: display.cgBounds.center, app: app, displays: displays),
                  captureFrontmostApp()?.pid == app.pid else { return nil }
            try Task.checkCancellation()
            return try await input.execute(action: action, frame: ctx.frame, mapper: ctx.mapper).succeeded ? command.label : nil

        case .clickHere(let button):
            guard let pointed else { return nil }
            let point = CGPoint(x: pointed.x, y: pointed.y)
            // Nil on password fields, in password apps, and where nothing can say what is there.
            guard let under = AccessibilityService.elementSummaryAt(cgPoint: point) else { return nil }
            let names = [under, known ?? ""].filter { !$0.isEmpty }
            let action: (Point2D) -> DesktopAction = { at in
                DesktopAction(kind: button == .doubleClick ? .doubleClick : button == .rightClick ? .rightClick : .click, x: at.x, y: at.y,
                              reason: ([command.label] + names).joined(separator: " "))
            }
            let displays = ScreenCaptureService.enumerateDisplays()
            guard let ctx = makeSyntheticContext(for: Point2D(x: pointed.x, y: pointed.y), app: app, displays: displays) else { return nil }
            let step = action(ctx.pixelPoint)
            let tier = safety.assess(action: step, targetApp: app.appName, bundleID: app.bundleID).tier
            guard tier != .forbidden else { return nil }
            // A menu does nothing yet. A click does.
            if button != .rightClick {
                guard tier != .consequential, under != "AXButton" || known?.isEmpty == false,
                      DesktopRequest.riskyClickReason(userText: command.label, controlLabels: names, windowTitle: "", dialogTexts: [], windowRole: "", windowSubrole: "") == nil else { return nil }
            }
            guard captureFrontmostApp()?.pid == app.pid else { return nil }
            try Task.checkCancellation()
            return try await input.execute(action: step, frame: ctx.frame, mapper: ctx.mapper).succeeded ? command.label : nil
        }
    }
}
