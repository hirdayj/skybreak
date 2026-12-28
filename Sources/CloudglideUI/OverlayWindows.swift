import AppKit
import Combine
import SwiftUI
import QuartzCore
import CloudglideCore
import CloudglideMacOS

/// Floating borderless panel for the Sirius-inspired Liquid Glass pill & composer.
/// Activates cleanly when the composer opens so keyboard typing works 100%, returns focus to the
/// user's previous app on send or close, and handles collapsed pill dragging natively in AppKit
/// screen coordinates so movement is 120Hz smooth with zero SwiftUI gesture conflicts.
public final class FloatingIslandPanel: NSPanel {
    public var allowKeyFocus: Bool = false
    var canBeginNativeDrag: ((_ event: NSEvent) -> Bool)?
    var onNativeDragBegan: (() -> Void)?
    var onNativeDragMoved: ((_ startOrigin: NSPoint, _ startMouse: NSPoint, _ currentMouse: NSPoint) -> Void)?
    var onNativeDragEnded: (() -> Void)?

    private var pendingDragDownScreen: NSPoint?
    private var pendingDragStartOrigin: NSPoint?
    private static let dragActivationThreshold: CGFloat = 5.0

    public override var canBecomeKey: Bool { allowKeyFocus }
    public override var canBecomeMain: Bool { false }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // FloatingIslandWindowController clamps the visible pill geometry directly; bypassing
        // AppKit's default frame clamping lets the transparent top/side padding overhang the
        // menu bar and screen edges so the visible pill can reach right up to the top cleanly.
        frameRect
    }

    public override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if event.clickCount == 1, canBeginNativeDrag?(event) == true {
                pendingDragDownScreen = NSEvent.mouseLocation
                pendingDragStartOrigin = frame.origin
            } else {
                pendingDragDownScreen = nil
                pendingDragStartOrigin = nil
            }
            super.sendEvent(event)

        case .leftMouseDragged:
            if let startMouse = pendingDragDownScreen,
               let startOrigin = pendingDragStartOrigin,
               canBeginNativeDrag?(event) == true {
                let currentMouse = NSEvent.mouseLocation
                let dist = hypot(currentMouse.x - startMouse.x, currentMouse.y - startMouse.y)
                if dist < Self.dragActivationThreshold {
                    super.sendEvent(event)
                    return
                }
                pendingDragDownScreen = nil
                pendingDragStartOrigin = nil
                // Cancel any pressed SwiftUI control cleanly without firing its click action.
                if let cancelUp = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: NSPoint(x: -10_000, y: -10_000),
                    modifierFlags: [],
                    timestamp: event.timestamp,
                    windowNumber: windowNumber,
                    context: nil,
                    eventNumber: event.eventNumber,
                    clickCount: 1,
                    pressure: 0
                ) {
                    super.sendEvent(cancelUp)
                }
                runNativeDragLoop(startOrigin: startOrigin, startMouse: startMouse, initialMouse: currentMouse)
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            pendingDragDownScreen = nil
            pendingDragStartOrigin = nil
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    private func runNativeDragLoop(startOrigin: NSPoint, startMouse: NSPoint, initialMouse: NSPoint) {
        onNativeDragBegan?()
        onNativeDragMoved?(startOrigin, startMouse, initialMouse)
        while let next = NSApp.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
            until: .distantFuture,
            inMode: .eventTracking,
            dequeue: true
        ) {
            switch next.type {
            case .leftMouseDragged:
                onNativeDragMoved?(startOrigin, startMouse, NSEvent.mouseLocation)
            case .leftMouseUp:
                onNativeDragEnded?()
                return
            case .keyDown:
                if next.keyCode == 53 { // Escape restores starting origin cleanly
                    setFrameOrigin(startOrigin)
                    onNativeDragEnded?()
                    return
                }
            default:
                break
            }
        }
        onNativeDragEnded?()
    }

    // An accessory app has no Edit menu to route the standard key equivalents.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, let editor = firstResponder as? NSTextView {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a": editor.selectAll(nil)
                case "c": editor.copy(nil)
                case "v": editor.paste(nil)
                case "x": editor.cut(nil)
                case "z": editor.undoManager?.undo()
                default: return super.performKeyEquivalent(with: event)
                }
                return true
            }
            if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
                editor.undoManager?.redo()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
public final class FloatingIslandWindowController {
    public let panel: FloatingIslandPanel
    private let hostingView: NSHostingView<FloatingIslandView>
    private let backdrop: OverlayPanel
    private let vm: CloudglideViewModel
    /// Only when macOS didn't give the island the keys without this.
    private var previousApp: NSRunningApplication?
    /// Never seen. See `giveKeysBack`.
    private let lender = FloatingIslandPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private var resizeGeneration = 0
    private var wasSnappedCenterDuringDrag = false
    private var screenChanges: AnyCancellable?
    private let hand = OwnersHand()

    // Wide enough for the widest card next to the edge of the screen.
    private static let panelWidth: CGFloat = 760
    // 360 above and 360 below the pill, for the card, notes and the line to type on. It is this big all the time: a window that
    // changes its size while the island grows inside it makes the island jerk.
    private static let panelHeight: CGFloat = 760
    private static let collapsedVisualWidth: CGFloat = 146
    private static let collapsedVisualHeight: CGFloat = 40
    static let collapsedBottomPadding: CGFloat = 360
    private static var collapsedHorizontalInset: CGFloat { (panelWidth - collapsedVisualWidth) / 2 }

    private static let panelSize = NSSize(width: panelWidth, height: panelHeight)
    private static let edgePadding: CGFloat = 10
    private static let bottomMargin: CGFloat = 22
    private static let topMargin: CGFloat = 10
    private static let centerSnapThreshold: CGFloat = 18
    private static let verticalSnapThreshold: CGFloat = 14

    public init(vm: CloudglideViewModel) {
        self.vm = vm
        let rootView = FloatingIslandView(vm: vm)
        self.hostingView = FirstClick(rootView: rootView)

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let initialOrigin = Self.resolvedOrigin(
            preset: vm.islandPosition,
            screenFrame: screenFrame
        )

        self.panel = FloatingIslandPanel(
            contentRect: NSRect(origin: initialOrigin, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        backdrop = OverlayPanel(contentRect: NSRect(origin: .zero, size: IslandBackdrop.size), styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        hostingView.sizingOptions = []
        panel.contentView = hostingView

        backdrop.isOpaque = false
        backdrop.backgroundColor = .clear
        backdrop.hasShadow = false
        backdrop.level = .floating
        backdrop.collectionBehavior = panel.collectionBehavior
        backdrop.hidesOnDeactivate = false
        backdrop.ignoresMouseEvents = true
        let behind = NSHostingView(rootView: IslandBackdrop(vm: vm, island: vm.island))
        behind.sizingOptions = []
        backdrop.contentView = behind

        panel.canBeginNativeDrag = { [weak self] event in
            guard let self else { return false }
            guard self.vm.pendingConfirmation == nil else { return false }
            if !self.vm.isExpanded { return true }
            // When expanded (Welcome, Settings, Composer), allow smooth 120Hz dragging from
            // the top chrome strip without ever interfering with text selection or scrolling.
            let top = self.openCard(at: .zero).maxY
            let nearTopStrip = (top - 56...top).contains(event.locationInWindow.y)
            let hitView = self.panel.contentView?.hitTest(event.locationInWindow)
            let isTextEditor = (hitView is NSTextView) || (hitView is NSTextField)
            return nearTopStrip && !isTextEditor
        }
        panel.onNativeDragBegan = { [weak self] in
            self?.handleNativeDragBegan()
        }
        panel.onNativeDragMoved = { [weak self] startOrigin, startMouse, currentMouse in
            self?.handleNativeDragMoved(startOrigin: startOrigin, startMouse: startMouse, currentMouse: currentMouse)
        }
        panel.onNativeDragEnded = { [weak self] in
            self?.handleNativeDragEnded()
        }

        updateNearTopEdge(panelOrigin: initialOrigin, in: screenFrame)

        vm.onExpandStateChanged = { [weak self] expanded in
            self?.updatePanelPresentation(expanded: expanded)
        }
        vm.onIslandPositionPresetChanged = { [weak self] preset in
            self?.applyPositionPreset(preset, animated: true)
        }
        vm.onCenterIslandRequested = { [weak self] in
            self?.centerOnActiveScreen(animated: true)
        }
        vm.onHideIslandRequested = { [weak self] in
            self?.hide()
        }
        // A screen that comes, goes or gets another size, and a Dock that moves. macOS says it several times, so the last one counts.
        screenChanges = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.screensChanged() } }
    }

    private func screensChanged() {
        // A drag finds its own place when it ends.
        guard panel.isVisible, !vm.isDraggingIsland else { return }
        let screen = currentPanelScreenVisibleFrame()
        settle(in: screen)
        placeBackdrop(in: screen)
    }

    public var windowID: CGWindowID {
        panel.pictureID
    }

    /// How far what belongs around the island is away from it. Always zero.
    var backdropDistance: CGSize { CGSize(width: backdrop.frame.midX - panel.frame.midX, height: backdrop.frame.midY - panel.frame.midY) }

    public var backdropID: CGWindowID { backdrop.pictureID }
    /// For the pictures.
    var behind: NSWindow { backdrop }

    /// Behind the resting island, also while a panel is open or closing.
    private func placeBackdrop(in screenFrame: NSRect) {
        let pill = Self.resolvedOrigin(preset: vm.islandPosition, screenFrame: screenFrame)
        backdrop.setFrameOrigin(NSPoint(x: pill.x + (Self.panelWidth - IslandBackdrop.size.width) / 2, y: pill.y + (Self.panelHeight - IslandBackdrop.size.height) / 2))
        if panel.isVisible, backdrop.parent == nil { panel.addChildWindow(backdrop, ordered: .below) }
    }

    /// Above the spotlight's darkness, so that what it says is still readable.
    public func staysBright(_ bright: Bool) {
        panel.level = bright ? NSWindow.Level(rawValue: AnnotationOverlayController.level.rawValue + 1) : .floating
        backdrop.level = panel.level
    }

    public func show() {
        let screenFrame = activeScreenVisibleFrame()
        let origin = Self.resolvedOrigin(preset: vm.islandPosition, screenFrame: screenFrame)
        updateNearTopEdge(panelOrigin: origin, in: screenFrame)
        panel.setFrame(NSRect(origin: origin, size: Self.panelSize), display: true)
        panel.orderFrontRegardless()
        placeBackdrop(in: screenFrame)
        // Once the island is there, and before anybody can want to type.
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            ComposerField.warmUp()
        }
    }

    public func hide() {
        resizeGeneration &+= 1
        panel.removeChildWindow(backdrop)
        backdrop.orderOut(nil)
        panel.resignKey()
        panel.allowKeyFocus = false
        panel.orderOut(nil)
        if let prev = previousApp, !prev.isTerminated {
            prev.activate(options: [])
        }
        previousApp = nil
    }

    public func centerOnActiveScreen(animated: Bool = true) {
        let screenFrame = activeScreenVisibleFrame()
        let origin = Self.resolvedOrigin(preset: .topCenter, screenFrame: screenFrame)
        updateNearTopEdge(panelOrigin: origin, in: screenFrame)
        panel.setFrame(NSRect(origin: origin, size: Self.panelSize), display: true, animate: animated)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        panel.orderFrontRegardless()
        placeBackdrop(in: screenFrame)
    }

    private func applyPositionPreset(_ preset: IslandPositionPreset, animated: Bool) {
        let screenFrame = currentPanelScreenVisibleFrame()
        let origin = Self.resolvedOrigin(preset: preset, screenFrame: screenFrame)
        updateNearTopEdge(panelOrigin: origin, in: screenFrame)
        panel.setFrame(NSRect(origin: origin, size: Self.panelSize), display: true, animate: animated)
        placeBackdrop(in: screenFrame)
        if preset == .bottomCenter || preset == .topCenter {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
    }

    private func handleNativeDragBegan() {
        wasSnappedCenterDuringDrag = false
        vm.isDraggingIsland = true
        vm.isSnappedToCenter = false
    }

    private func handleNativeDragMoved(startOrigin: NSPoint, startMouse: NSPoint, currentMouse: NSPoint) {
        let screenFrame = NSScreen.screens.first(where: { NSMouseInRect(currentMouse, $0.frame, false) })?.visibleFrame
            ?? currentPanelScreenVisibleFrame()

        var rawX = startOrigin.x + (currentMouse.x - startMouse.x)
        var rawY = startOrigin.y + (currentMouse.y - startMouse.y)

        // Magnetic horizontal center snap for exact alignment
        let centerX = screenFrame.midX - Self.panelWidth / 2
        let snappedCenter = abs(rawX - centerX) <= Self.centerSnapThreshold
        if snappedCenter {
            rawX = centerX
            if !wasSnappedCenterDuringDrag {
                wasSnappedCenterDuringDrag = true
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            }
        } else {
            wasSnappedCenterDuringDrag = false
        }
        if vm.isSnappedToCenter != snappedCenter {
            vm.isSnappedToCenter = snappedCenter
        }

        if vm.isExpanded {
            // Which way it opens, and how far it stands aside, stay as they are until it is closed. Otherwise it would jump under the pointer.
            let card = openCard(at: NSPoint(x: rawX, y: rawY)), room = screenFrame.insetBy(dx: Self.edgePadding, dy: Self.edgePadding)
            panel.setFrameOrigin(NSPoint(
                x: rawX + max(0, room.minX - card.minX) - max(0, card.maxX - room.maxX),
                y: rawY + max(0, room.minY - card.minY) - max(0, card.maxY - room.maxY)))
            return
        }

        // Gentle magnetic snap to canonical bottom and top resting rails
        let bottomRailY = Self.bottomRailY(in: screenFrame)
        let topRailY = Self.topRailY(in: screenFrame)
        if abs(rawY - bottomRailY) <= Self.verticalSnapThreshold {
            rawY = bottomRailY
        } else if abs(rawY - topRailY) <= Self.verticalSnapThreshold {
            rawY = topRailY
        }

        let clamped = Self.clampedCollapsedOrigin(NSPoint(x: rawX, y: rawY), in: screenFrame)
        updateNearTopEdge(panelOrigin: clamped, in: screenFrame)
        panel.setFrameOrigin(clamped)
    }

    /// Where the open card is when the window is there.
    private func openCard(at origin: NSPoint) -> NSRect {
        let shape = IslandShape(vm), bottom = origin.y + Self.collapsedBottomPadding - 2
        return NSRect(x: origin.x + Self.panelWidth / 2 + vm.islandShift(shape) - shape.width / 2,
                      y: vm.islandOpensDown ? bottom + IslandShape.bar - shape.height : bottom, width: shape.width, height: shape.height)
    }

    private func updateNearTopEdge(panelOrigin: NSPoint, in screenFrame: NSRect) {
        // Away from the nearer edge of the screen, whatever opens there.
        let down = panelOrigin.y + Self.collapsedBottomPadding + Self.collapsedVisualHeight / 2 > screenFrame.midY
        if vm.islandOpensDown != down { vm.islandOpensDown = down }
        // Beyond 620 it makes no difference, so away from the edges a drag changes nothing here.
        let middle = panelOrigin.x + Self.panelWidth / 2
        let room = CGSize(width: min(620, middle - screenFrame.minX - Self.edgePadding), height: min(620, screenFrame.maxX - Self.edgePadding - middle))
        if vm.islandRoom != room { vm.islandRoom = room }
    }

    private func handleNativeDragEnded() {
        defer {
            wasSnappedCenterDuringDrag = false
            vm.isDraggingIsland = false
            vm.isSnappedToCenter = false
        }
        let screenFrame = currentPanelScreenVisibleFrame()
        let origin = panel.frame.origin
        let centerX = screenFrame.midX - Self.panelWidth / 2
        let bottomRailY = Self.bottomRailY(in: screenFrame)
        let topRailY = Self.topRailY(in: screenFrame)

        if vm.isExpanded {
            // Closed, it is where the owner dropped it.
            let clamped = Self.clampedCollapsedOrigin(origin, in: screenFrame)
            let bounds = Self.collapsedOriginBounds(in: screenFrame)
            let spanX = max(1, bounds.maxX - bounds.minX)
            let spanY = max(1, bounds.maxY - bounds.minY)
            let xRatio = min(1, max(0, (clamped.x - bounds.minX) / spanX))
            let yRatio = min(1, max(0, (clamped.y - bounds.minY) / spanY))
            vm.islandPosition = .custom
            UserDefaults.standard.set(IslandPositionPreset.custom.rawValue, forKey: "islandPositionPreset")
            UserDefaults.standard.set(Double(xRatio), forKey: "islandCustomXRatio")
            UserDefaults.standard.set(Double(yRatio), forKey: "islandCustomYRatio")
            return
        }

        // Esc put it back without passing the way it came.
        updateNearTopEdge(panelOrigin: origin, in: screenFrame)
        if abs(origin.x - centerX) <= 4 && abs(origin.y - bottomRailY) <= 4 {
            vm.islandPosition = .bottomCenter
            UserDefaults.standard.set(IslandPositionPreset.bottomCenter.rawValue, forKey: "islandPositionPreset")
            UserDefaults.standard.removeObject(forKey: "islandCustomXRatio")
            UserDefaults.standard.removeObject(forKey: "islandCustomYRatio")
            return
        }
        if abs(origin.x - centerX) <= 4 && abs(origin.y - topRailY) <= 4 {
            vm.islandPosition = .topCenter
            UserDefaults.standard.set(IslandPositionPreset.topCenter.rawValue, forKey: "islandPositionPreset")
            UserDefaults.standard.removeObject(forKey: "islandCustomXRatio")
            UserDefaults.standard.removeObject(forKey: "islandCustomYRatio")
            return
        }

        let bounds = Self.collapsedOriginBounds(in: screenFrame)
        let spanX = max(1, bounds.maxX - bounds.minX)
        let spanY = max(1, bounds.maxY - bounds.minY)
        let xRatio = min(1, max(0, (origin.x - bounds.minX) / spanX))
        let yRatio = min(1, max(0, (origin.y - bounds.minY) / spanY))
        vm.islandPosition = .custom
        UserDefaults.standard.set(IslandPositionPreset.custom.rawValue, forKey: "islandPositionPreset")
        UserDefaults.standard.set(Double(xRatio), forKey: "islandCustomXRatio")
        UserDefaults.standard.set(Double(yRatio), forKey: "islandCustomYRatio")
    }

    private static func bottomRailY(in screenFrame: NSRect) -> CGFloat {
        screenFrame.minY + bottomMargin - collapsedBottomPadding
    }

    private static func topRailY(in screenFrame: NSRect) -> CGFloat {
        screenFrame.maxY - topMargin - (collapsedBottomPadding + collapsedVisualHeight)
    }

    private static func collapsedOriginBounds(in screenFrame: NSRect) -> (minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat) {
        let minX = screenFrame.minX + edgePadding - collapsedHorizontalInset
        let maxX = max(minX, screenFrame.maxX - edgePadding - (panelWidth - collapsedHorizontalInset))
        let minY = screenFrame.minY + edgePadding - collapsedBottomPadding
        let maxY = max(minY, screenFrame.maxY - edgePadding - (collapsedBottomPadding + collapsedVisualHeight))
        return (minX, maxX, minY, maxY)
    }

    private static func clampedCollapsedOrigin(_ origin: NSPoint, in screenFrame: NSRect) -> NSPoint {
        let b = collapsedOriginBounds(in: screenFrame)
        return NSPoint(
            x: min(b.maxX, max(b.minX, origin.x)),
            y: min(b.maxY, max(b.minY, origin.y))
        )
    }

    private static func resolvedOrigin(
        preset: IslandPositionPreset,
        screenFrame: NSRect
    ) -> NSPoint {
        let b = collapsedOriginBounds(in: screenFrame)
        let centerX = screenFrame.midX - panelWidth / 2
        let collapsedRaw: NSPoint
        switch preset {
        case .bottomCenter:
            collapsedRaw = NSPoint(x: centerX, y: bottomRailY(in: screenFrame))
        case .bottomLeft:
            collapsedRaw = NSPoint(x: b.minX, y: bottomRailY(in: screenFrame))
        case .bottomRight:
            collapsedRaw = NSPoint(x: b.maxX, y: bottomRailY(in: screenFrame))
        case .topCenter:
            collapsedRaw = NSPoint(x: centerX, y: topRailY(in: screenFrame))
        case .custom:
            if UserDefaults.standard.object(forKey: "islandCustomXRatio") != nil,
               UserDefaults.standard.object(forKey: "islandCustomYRatio") != nil {
                let xRatio = CGFloat(UserDefaults.standard.double(forKey: "islandCustomXRatio"))
                let yRatio = CGFloat(UserDefaults.standard.double(forKey: "islandCustomYRatio"))
                collapsedRaw = NSPoint(
                    x: b.minX + (b.maxX - b.minX) * min(1, max(0, xRatio)),
                    y: b.minY + (b.maxY - b.minY) * min(1, max(0, yRatio))
                )
            } else {
                collapsedRaw = NSPoint(x: centerX, y: bottomRailY(in: screenFrame))
            }
        }
        return clampedCollapsedOrigin(collapsedRaw, in: screenFrame)
    }

    private func currentPanelScreenVisibleFrame() -> NSRect {
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.minY + Self.collapsedBottomPadding + Self.collapsedVisualHeight / 2)
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) }) {
            return screen.visibleFrame
        }
        if let screen = panel.screen {
            return screen.visibleFrame
        }
        return activeScreenVisibleFrame()
    }

    private func activeScreenVisibleFrame() -> NSRect {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return screen.visibleFrame
        }
        return NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// To its own place. Nearly always it is there already, and then nothing moves.
    private func settle(in screenFrame: NSRect) {
        let origin = Self.resolvedOrigin(preset: vm.islandPosition, screenFrame: screenFrame)
        updateNearTopEdge(panelOrigin: origin, in: screenFrame)
        // A screen rounds to its own dots.
        if abs(panel.frame.minX - origin.x) > 1 || abs(panel.frame.minY - origin.y) > 1 { panel.setFrameOrigin(origin) }
    }

    /// The keys go back to the app in front when the window that has them goes away. The island stays, so a window nobody sees
    /// takes them from it and goes away.
    private func giveKeysBack() {
        let had = panel.isKeyWindow
        panel.allowKeyFocus = false
        guard had else { return }
        lender.isOpaque = false
        lender.backgroundColor = .clear
        lender.hasShadow = false
        lender.ignoresMouseEvents = true
        lender.isReleasedWhenClosed = false
        lender.allowKeyFocus = true
        lender.setFrameOrigin(panel.frame.origin)
        lender.makeKeyAndOrderFront(nil)
        lender.orderOut(nil)
        lender.allowKeyFocus = false
    }

    private func updatePanelPresentation(expanded: Bool) {
        resizeGeneration &+= 1
        let generation = resizeGeneration
        let screenFrame = currentPanelScreenVisibleFrame()
        if expanded {
            if panel.allowKeyFocus && panel.isKeyWindow { return }
            panel.allowKeyFocus = true
            settle(in: screenFrame)
            placeBackdrop(in: screenFrame)
            // The app in front stays in front. Taking its place makes macOS redraw both in the middle of the opening.
            panel.makeKeyAndOrderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, resizeGeneration == generation, vm.isExpanded, !panel.isKeyWindow else { return }
                previousApp = NSWorkspace.shared.frontmostApplication.flatMap { $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0 }
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
            hand.waits(for: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                // On the island it is for the island. The question about the screen waits for its own buttons.
                guard let self, event.window !== panel, vm.isExpanded, !vm.needsConsent, vm.pendingConfirmation == nil else { return }
                // They went somewhere else already.
                previousApp = nil
                vm.collapseComposer()
            }
        } else {
            hand.stop()
            giveKeysBack()
            // When it is closed. It may have been dragged meanwhile.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.resizeGeneration == generation, !self.vm.isExpanded else { return }
                let screen = self.currentPanelScreenVisibleFrame()
                self.settle(in: screen)
                self.placeBackdrop(in: screen)
            }
            if panel.isVisible {
                panel.orderFrontRegardless()
            }
            if let prev = previousApp, !prev.isTerminated {
                prev.activate(options: [])
            }
            previousApp = nil
        }
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// macOS pushes a window that sticks out above the screen back down. The island's own window has the same rule.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Non-activating, click-through surface in the target display's point space.
@MainActor
public final class AnnotationOverlayController {
    private let panel: OverlayPanel
    private let canvas: AnnotationCanvasView
    private var clearTask: Task<Void, Never>?
    private var activeAnnotationIDs: [String] = []
    private let follow = DrawingFollow()
    private let hand = OwnersHand()
    /// When the drawing goes by itself.
    private var clearsAt = 0.0
    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) - 1)
    /// While the screen is dark around something.
    public var onSpotlight: @MainActor (Bool) -> Void = { _ in }

    public init() {
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        canvas = AnnotationCanvasView(frame: NSRect(origin: .zero, size: frame.size))
        panel = OverlayPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = Self.level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = canvas
        panel.orderFrontRegardless()
        canvas.ink.spotlight.onChange = { [weak self] on in
            guard let self else { return }
            onSpotlight(on)
            // Seen, and on with it.
            if on { hand.waits(for: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] _ in self?.clear(keepingWords: true) } } else { hand.stop() }
        }
    }

    isolated deinit {
        // A running display link can retain the canvas beyond its controller.
        canvas.hidePointerGuide()
    }

    public var windowID: CGWindowID { panel.pictureID }
    public var isDrawing: Bool { canvas.ink.hasDrawing }

    /// `keepingWords`: its last answer stays until it has been read.
    public func clear(keepingWords: Bool = false) {
        clearTask?.cancel()
        clearTask = nil
        follow.stop()
        activeAnnotationIDs.removeAll()
        if !keepingWords { canvas.ink.clearAnswer() }
        canvas.ink.clearDrawing()
        canvas.hidePointerGuide()
    }

    private func present(on frame: CGRect) {
        // Local ink and in-flight events belong to the previous display.
        if panel.frame != frame {
            clear()
            panel.setFrame(frame, display: false)
            canvas.frame = CGRect(origin: .zero, size: frame.size)
        }
        panel.orderFrontRegardless()
    }

    public func pulse() {
        // Slow verification may outlive the guide. In that case the system
        // pointer is the only available click location.
        if OwnCursor.isOn, canvas.target == nil {
            return
        }
        if canvas.target == nil, let location = CGEvent(source: nil)?.location {
            guidePointer(to: Point2D(x: location.x, y: location.y), movesPointer: false)
        }
        panel.orderFrontRegardless()
        canvas.pulse()
    }

    public func showAnnotations(_ annotations: [ScreenAnnotation], display: DisplayDescriptor, imageSize: (Int, Int)) {
        clearTask?.cancel()
        let mapper = CoordinateMapper(primaryDisplayHeight: CGDisplayBounds(CGMainDisplayID()).height)
        let frame = mapper.cgRectToAppKitRect(display.cgBounds)
        present(on: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height))

        let capped = Array(annotations.prefix(80))
        if capped.isEmpty {
            follow.stop()
            activeAnnotationIDs.removeAll()
            canvas.ink.clearDrawing()
            return
        }
        guard imageSize.0 > 0, imageSize.1 > 0 else { return }

        // Detect incremental streaming append (same prefix of annotation IDs on the same canvas):
        // append ONLY the newly arrived strokes instead of clearing and restarting earlier strokes!
        let incomingIDs = capped.map(\.id)
        let isIncrementalAppend = !activeAnnotationIDs.isEmpty
            && incomingIDs.count >= activeAnnotationIDs.count
            && zip(activeAnnotationIDs, incomingIDs).allSatisfy(==)

        let itemsToDraw: ArraySlice<ScreenAnnotation>
        if isIncrementalAppend {
            if incomingIDs.count == activeAnnotationIDs.count {
                return
            }
            itemsToDraw = capped[activeAnnotationIDs.count...]
        } else {
            canvas.ink.clearDrawing()
            itemsToDraw = capped[...]
        }
        activeAnnotationIDs = incomingIDs

        func localPoint(_ pixel: Point2D) -> CGPoint {
            let p = mapper.imagePixelToDisplayLocalAppKitPoint(pixel: pixel, imageWidth: imageSize.0,
                                                              imageHeight: imageSize.1, display: display)
            return CGPoint(x: p.x, y: p.y)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for item in itemsToDraw {
            let rect = item.rect.map {
                let r = mapper.imageRectToDisplayLocalAppKitRect(rect: $0, imageWidth: imageSize.0,
                                                                imageHeight: imageSize.1, display: display)
                return CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
            }
            let localPoints = item.points?.map(localPoint) ?? []
            let localStrokes = item.strokes?.map { $0.map(localPoint) } ?? []
            canvas.ink.draw(item, rect: rect, point: item.point.map(localPoint), end: item.toPoint.map(localPoint),
                            points: localPoints, strokes: localStrokes)
        }
        canvas.ink.finishDrawing()
        CATransaction.commit()
        guard canvas.ink.hasDrawing else { return }
        if !isIncrementalAppend {
            followWindow(mainHeight: CGDisplayBounds(CGMainDisplayID()).height)
            fitSpotlight(sure: itemsToDraw.filter { $0.kind != .callout && $0.kind != .freehand }.map { $0.rect != nil && $0.kind != .arrow }, mainHeight: CGDisplayBounds(CGMainDisplayID()).height)
        }
        if let rawTTL = capped.map(\.ttlSeconds).filter(\.isFinite).max(), rawTTL > 0 {
            // Balance annotation duration from NOW so long multi-stroke drawings never vanish
            // while a line is still being drawn, and stay legible after the final stroke finishes.
            let labelChars = capped.compactMap(\.label).reduce(0) { $0 + $1.count }
            let baseReadTime = 6.5 + Double(max(0, min(6, capped.count - 1))) * 1.2 + Double(labelChars) / 28.0
            let balancedTTL = min(14.0, max(baseReadTime, rawTTL))
            let lifetime = max(balancedTTL, canvas.ink.remainingDrawingDuration + 5.0)
            scheduleDrawingClear(after: lifetime)
        }
    }

    /// The words about it are being read, so it stays at least as long.
    public func keepDrawing(whileReading text: String) {
        guard isDrawing else { return }
        scheduleDrawingClear(after: max(SpatialInk.readingDuration(for: text) + 0.4, canvas.ink.drawingDuration + 4.5, clearsAt - CACurrentMediaTime()))
    }

    /// The model guessed the place from a picture. The app in front knows it better, and says so while the screen is still getting dark.
    private func fitSpotlight(sure: [Bool], mainHeight: CGFloat) {
        let guesses = canvas.ink.lights, front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        guard !guesses.isEmpty, front != getpid() else { return }
        let ids = activeAnnotationIDs, shift = canvas.ink.shift
        for (index, guess) in guesses.enumerated().prefix(3) {
            let seen = panel.convertToScreen(canvas.convert(guess, to: nil))
            let box = Rect2D(x: seen.minX, y: mainHeight - seen.maxY, width: seen.width, height: seen.height), isSure = sure.indices.contains(index) && sure[index]
            Task { [weak self] in
                let real = await Task.detached { SpotlightBox.pick(real: BoxesAtPoint.read(Point2D(x: box.x + box.width / 2, y: box.y + box.height / 2), front: front), guess: box, sure: isSure) }.value
                guard let self, let real, activeAnnotationIDs == ids, canvas.ink.shift == shift else { return }
                let place = panel.convertFromScreen(NSRect(x: real.x, y: mainHeight - real.maxY, width: real.width, height: real.height))
                canvas.ink.fit(index, to: canvas.convert(place, from: nil))
            }
        }
    }

    /// The menu bar and the Dock belong to no window, so a drawing there stays where it is.
    private func followWindow(mainHeight: CGFloat) {
        follow.stop()
        guard let target = canvas.ink.firstTarget else { return }
        let place = panel.convertPoint(toScreen: canvas.convert(CGPoint(x: target.midX, y: target.midY), to: nil))
        guard NSScreen.screens.contains(where: { $0.visibleFrame.contains(place) }) else { return }
        follow.start(at: CGPoint(x: place.x, y: mainHeight - place.y)) { [weak self] right, down in
            // Down on the screen is up in the drawing.
            self?.canvas.ink.move(by: CGSize(width: right, height: -down))
        } gone: { [weak self] in
            self?.activeAnnotationIDs.removeAll()
            self?.canvas.ink.clearDrawing()
        }
    }

    private func scheduleDrawingClear(after seconds: Double) {
        clearTask?.cancel()
        clearsAt = CACurrentMediaTime() + seconds
        clearTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds), tolerance: .milliseconds(50)) } catch { return }
            self?.follow.stop()
            self?.activeAnnotationIDs.removeAll()
            self?.canvas.ink.clearDrawing()
        }
    }

    public func guidePointer(to cgPoint: Point2D, movesPointer: Bool) {
        let displays = ScreenCaptureService.enumerateDisplays()
        guard let display = displays.first(where: {
            cgPoint.x >= $0.cgBounds.minX && cgPoint.x < $0.cgBounds.maxX &&
            cgPoint.y >= $0.cgBounds.minY && cgPoint.y < $0.cgBounds.maxY
        }) else { return }

        let mapper = CoordinateMapper(primaryDisplayHeight: CGDisplayBounds(CGMainDisplayID()).height)
        let frame = mapper.cgRectToAppKitRect(display.cgBounds)
        present(on: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height))
        let target = mapper.cgPointToAppKitPoint(cgPoint)
        canvas.guide(to: panel.convertPoint(fromScreen: CGPoint(x: target.x, y: target.y)),
                     global: cgPoint, displays: displays.map(\.cgBounds), moving: movesPointer)
    }

    public func showCursorSpeechBubble(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        if !canvas.ink.hasDrawing, canvas.target == nil,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            present(on: screen.frame)
        } else {
            panel.orderFrontRegardless()
        }
        let cardDuration = canvas.ink.write(text, fallback: canvas.target ?? panel.convertPoint(fromScreen: mouse))
        // Keep active annotations visible for at least the full reading duration of the linked answer card.
        if canvas.ink.hasDrawing {
            scheduleDrawingClear(after: max(cardDuration + 0.4, canvas.ink.drawingDuration + 4.5))
        }
    }
}

@MainActor
private final class AnnotationCanvasView: NSView {
    lazy var ink = SpatialInk(host: self)
    private(set) var target: CGPoint?
    private let sprite = AgentCursorView()
    private var systemCursorHidden = false
    /// Its own cursor: it flies from where it last was, and the owner's pointer stays in sight.
    private var isOwn = false
    private var ownPlace: Point2D?
    private var cursorDisplay = CGDirectDisplayID()
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var cursorTimeout: Task<Void, Never>?
    private var flight: Flight?
    private var follow: Follow?
    private var pressStart: CFTimeInterval?
    private var link: CADisplayLink?
    private var dismissal: Task<Void, Never>?
    private var fadeStart: CFTimeInterval?
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Pointing without moving the real pointer: the sprite flies on its own schedule.
    private struct Flight {
        let glide: PointerGlide
        let start: CFTimeInterval
    }

    /// The input controller moves the real pointer; the sprite is drawn wherever the system
    /// reports it, so what the user sees is exactly where input is delivered. Tracking continues
    /// through the press or drag that follows and settles once the pointer has rested with no
    /// button held; the rest window covers the engine's revalidation before a press.
    private struct Follow {
        static let restSeconds: CFTimeInterval = 0.8

        let destination: Point2D
        var previous: Point2D?
        var lastMotion: CFTimeInterval
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        sprite.isHidden = true
        addSubview(sprite)
        NotificationCenter.default.addObserver(self, selector: #selector(willTerminate(_:)),
                                               name: NSApplication.willTerminateNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    // An accessory app can receive success from CGDisplayHideCursor while
    // WindowServer ignores it. Use the optional connection setting once.
    private static let enableBackgroundCursor: Void = {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return }
        defer { dlclose(handle) }
        guard let get = dlsym(handle, "_CGSDefaultConnection"),
              let set = dlsym(handle, "CGSSetConnectionProperty") else { return }
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let id = unsafeBitCast(get, to: Connection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()

    private func hideSystemCursor() {
        // A sleeping or disconnected display may stop delivering animation ticks.
        cursorTimeout?.cancel()
        cursorTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.hidePointerGuide()
        }
        guard !systemCursorHidden else { return }
        _ = Self.enableBackgroundCursor
        cursorDisplay = CGMainDisplayID()
        systemCursorHidden = CGDisplayHideCursor(cursorDisplay) == .success
        guard systemCursorHidden else { return }

        // Yield even below the turn cancellation monitor's motion threshold.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                          .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .keyDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.yieldToUser(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.yieldToUser(event)
            return event
        }
    }

    private func yieldToUser(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode != 53 { return }
        if OwnersHand.isOwn(event) { return }
        hidePointerGuide()
    }

    private func showSystemCursor() {
        cursorTimeout?.cancel()
        cursorTimeout = nil
        guard systemCursorHidden else { return }
        systemCursorHidden = false
        CGDisplayShowCursor(cursorDisplay)
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    func guide(to target: CGPoint, global: Point2D, displays: [Rect2D], moving: Bool) {
        isOwn = OwnCursor.isOn && !moving
        guard isOwn || NSEvent.pressedMouseButtons == 0 else { hidePointerGuide(); return }
        if isOwn { showSystemCursor() } else { hideSystemCursor() }
        dismissal?.cancel()
        fadeStart = nil
        pressStart = nil
        flight = nil
        follow = nil
        self.target = target
        sprite.alphaValue = 1
        sprite.isHidden = false
        sprite.orient(toward: target, in: bounds)

        let mouse = CGEvent(source: nil)?.location ?? CGPoint(x: global.x, y: global.y)
        let start = isOwn ? ownPlace ?? Point2D(x: mouse.x, y: mouse.y) : Point2D(x: mouse.x, y: mouse.y)
        if isOwn { ownPlace = global }
        if moving && AXIsProcessTrusted() {
            follow = Follow(destination: global, previous: nil, lastMotion: CACurrentMediaTime())
            sprite.update(tip: tip(for: start, destination: global))
            startTicks()
        } else if PointerGlide.hasArrived(start, at: global) {
            sprite.update(tip: target)
            settle()
        } else {
            let glide = PointerGlide(start: start, target: global, displays: displays, reduceMotion: reduced)
            if glide.animates {
                flight = Flight(glide: glide, start: CACurrentMediaTime())
                startTicks()
            } else {
                sprite.update(tip: target)
                settle()
            }
        }
    }

    /// Maps a global CoreGraphics point to this canvas using the target as the shared anchor.
    private func tip(for point: Point2D, destination: Point2D) -> CGPoint {
        guard let target else { return .zero }
        return CGPoint(x: target.x + (point.x - destination.x), y: target.y - (point.y - destination.y))
    }

    private static func lean(from previous: Point2D, to point: Point2D) -> CGFloat {
        0.13 * tanh((previous.x - point.x + 0.25 * (point.y - previous.y)) / 38)
    }

    private func startTicks() {
        if link == nil {
            let link = displayLink(target: self, selector: #selector(tick))
            self.link = link
            link.add(to: .main, forMode: .common)
        }
        tick()
    }

    private func stopTicks() {
        link?.invalidate()
        link = nil
    }

    private func settle() {
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(self?.isOwn == true ? 5_000 : 1_600), tolerance: .milliseconds(20)) } catch { return }
            guard let self else { return }
            fadeStart = CACurrentMediaTime()
            startTicks()
        }
        if pressStart == nil { stopTicks() }
    }

    func pulse() {
        guard let target else { return }
        if !isOwn { hideSystemCursor() }
        // The input controller delivered the click only after the pointer arrived,
        // so the press is drawn on the target rather than wherever a frame stalled.
        flight = nil
        follow = nil
        fadeStart = nil
        sprite.alphaValue = 1
        sprite.update(tip: target)
        pressStart = reduced ? nil : CACurrentMediaTime()
        settle()
        if pressStart != nil { startTicks() }
    }

    @objc private func tick() {
        guard let target else { stopTicks(); return }
        let now = CACurrentMediaTime()
        if let fadeStart {
            let t = min(1, (now - fadeStart) / 0.22)
            let alpha = 1 - t * t * (3 - 2 * t)
            sprite.alphaValue = alpha
            if t >= 1 { hidePointerGuide() }
            return
        }
        if var follow {
            guard let location = CGEvent(source: nil)?.location else { return }
            let point = Point2D(x: location.x, y: location.y)
            if let previous = follow.previous, previous == point {
                if NSEvent.pressedMouseButtons == 0,
                   now - follow.lastMotion >= Follow.restSeconds {
                    self.follow = nil
                    sprite.update(tip: tip(for: point, destination: follow.destination))
                    settle()
                    return
                }
                sprite.update(tip: tip(for: point, destination: follow.destination))
            } else {
                let lean = follow.previous.map { Self.lean(from: $0, to: point) } ?? 0
                let tip = tip(for: point, destination: follow.destination)
                sprite.update(tip: tip, lean: lean)
                follow.lastMotion = now
            }
            follow.previous = point
            self.follow = follow
        } else if let flight {
            guard isOwn || NSEvent.pressedMouseButtons == 0 else { hidePointerGuide(); return }
            let elapsed = now - flight.start
            if flight.glide.isFinished(at: elapsed) {
                self.flight = nil
                sprite.update(tip: target)
                settle()
            } else {
                let point = flight.glide.position(at: elapsed)
                let lean = Self.lean(from: flight.glide.position(at: elapsed - 0.016), to: point)
                let tip = tip(for: point, destination: flight.glide.target)
                sprite.update(tip: tip, lean: lean)
            }
        } else if let pressStart {
            let t = min(1, (now - pressStart) / 0.24)
            let compression = sin(.pi * pow(t, 0.62)) * pow(1 - t, 1.2)
            sprite.update(tip: target, scale: 1 - 0.26 * compression)
            if t >= 1 { self.pressStart = nil; stopTicks() }
        } else {
            stopTicks()
        }
    }

    @objc private func willTerminate(_ notification: Notification) {
        hidePointerGuide()
    }

    func hidePointerGuide() {
        dismissal?.cancel()
        dismissal = nil
        stopTicks()
        target = nil
        flight = nil
        follow = nil
        pressStart = nil
        fadeStart = nil
        sprite.isHidden = true
        showSystemCursor()
    }
}

/// Only this small surface redraws during a flight. Rotation, compression
/// and edge mirroring all use the hotspot as the origin.
@MainActor
private final class AgentCursorView: NSView {
    private let fill = NSGradient(starting: NSColor(white: 0.29, alpha: 0.98),
                                  ending: NSColor(white: 0.045, alpha: 0.97))
    private var lean: CGFloat = 0
    private var scale: CGFloat = 1
    private var flipX: CGFloat = 1
    private var flipY: CGFloat = 1

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 72, height: 72))
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    func orient(toward target: CGPoint, in bounds: CGRect) {
        flipX = target.x > bounds.maxX - 24 ? -1 : 1
        flipY = target.y < bounds.minY + 26 ? -1 : 1
    }

    func update(tip: CGPoint, lean: CGFloat = 0, scale: CGFloat = 1) {
        setFrameOrigin(CGPoint(x: tip.x - bounds.midX, y: tip.y - bounds.midY))
        self.lean = lean
        self.scale = scale
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.rotate(by: lean)
        ctx.scaleBy(x: flipX * scale, y: flipY * scale)
        let arrow = NSBezierPath()
        arrow.move(to: .zero)
        arrow.line(to: CGPoint(x: 2.4, y: -19.7))
        arrow.curve(to: CGPoint(x: 4.3, y: -20.2), controlPoint1: CGPoint(x: 2.6, y: -21),
                    controlPoint2: CGPoint(x: 3.6, y: -21.1))
        arrow.line(to: CGPoint(x: 8.7, y: -14.1))
        arrow.curve(to: CGPoint(x: 10.7, y: -12.9), controlPoint1: CGPoint(x: 9.2, y: -13.4),
                    controlPoint2: CGPoint(x: 9.8, y: -13))
        arrow.line(to: CGPoint(x: 17.7, y: -12.1))
        arrow.curve(to: CGPoint(x: 18.1, y: -10.2), controlPoint1: CGPoint(x: 19, y: -12),
                    controlPoint2: CGPoint(x: 19.2, y: -10.8))
        arrow.close()
        arrow.lineJoinStyle = .round
        ctx.setShadow(offset: CGSize(width: 0, height: -1.4), blur: 2.8,
                      color: NSColor.black.withAlphaComponent(0.52).cgColor)
        NSColor(white: 0.07, alpha: 1).setFill()
        arrow.fill()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        if !solid { fill?.draw(in: arrow, angle: -70) }
        NSColor.white.setStroke()
        arrow.lineWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1.8 : 1.25
        arrow.stroke()
    }
}
