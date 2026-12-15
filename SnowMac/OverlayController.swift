import AppKit
import MetalKit

/// One transparent click-through overlay window + renderer per screen.
private final class ScreenOverlay {
    let window: NSWindow
    let mtkView: MTKView
    let renderer: SnowRenderer
    let sim: SnowSimulation
    let screen: NSScreen

    init?(screen: NSScreen) {
        self.screen = screen
        let sim = SnowSimulation(screenSize: screen.frame.size)
        guard let renderer = SnowRenderer(sim: sim) else { return nil }
        self.sim = sim
        self.renderer = renderer

        let window = NSWindow(contentRect: screen.frame,
                              styleMask: .borderless,
                              backing: .buffered,
                              defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        self.window = window

        let view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size),
                           device: MTLCreateSystemDefaultDevice())
        view.delegate = renderer
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 60
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = view
        self.mtkView = view
    }

    var scaleFactor: CGFloat { screen.backingScaleFactor }

    func start() { window.orderFrontRegardless() }
    func stop() { window.orderOut(nil) }
}

/// Owns the per-screen overlays and feeds them window positions
/// from the global WindowTracker, converted to screen-local coordinates.
final class OverlayController {
    private var overlays: [ScreenOverlay] = []
    private let tracker = WindowTracker()
    private var observers: [NSObjectProtocol] = []
    private var screensAsleep = false
    private var pauseTimer: Timer?

    func start() {
        rebuildOverlays()

        tracker.onUpdate = { [weak self] windows in
            self?.distribute(windows: windows)
        }
        tracker.start()

        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
                self?.rebuildOverlays()
            })

        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil, queue: .main) { [weak self] _ in
                self?.screensAsleep = true
                self?.updatePauseStates()
            })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
                self?.screensAsleep = false
                self?.updatePauseStates()
            })

        // Once a second: park the renderer when there is literally nothing
        // to show (snow off, everything melted) — zero GPU/CPU while idle.
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updatePauseStates()
        }
        RunLoop.main.add(timer, forMode: .common)
        pauseTimer = timer
    }

    func stop() {
        tracker.stop()
        pauseTimer?.invalidate()
        pauseTimer = nil
        overlays.forEach { $0.stop() }
        overlays.removeAll()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }

    private func updatePauseStates() {
        let snowOff = !Settings.shared.snowEnabled
        for overlay in overlays {
            // Pause only when snow is off AND everything has melted —
            // never at launch, when the sim simply hasn't spawned flakes yet.
            overlay.mtkView.isPaused = screensAsleep || (snowOff && overlay.sim.isVisuallyEmpty)
        }
    }

    private func rebuildOverlays() {
        overlays.forEach { $0.stop() }
        overlays = NSScreen.screens.compactMap { ScreenOverlay(screen: $0) }
        overlays.forEach { $0.start() }
        distribute(windows: tracker.windows)
    }

    /// Converts Quartz global window frames into each screen's local
    /// y-down coordinate space and hands them to that screen's simulation.
    private func distribute(windows: [TrackedWindow]) {
        // Height of the primary display anchors the Quartz<->AppKit flip.
        guard let primary = NSScreen.screens.first(where: {
            $0.frame.origin == .zero
        }) ?? NSScreen.screens.first else { return }
        let primaryHeight = primary.frame.height

        for overlay in overlays {
            let frame = overlay.screen.frame
            // Top of this screen in Quartz coordinates (y grows down).
            let quartzTop = primaryHeight - frame.origin.y - frame.height

            var local: [UInt32: CGRect] = [:]
            local.reserveCapacity(windows.count)
            for window in windows {
                let quartz = window.frame
                // Clip horizontally to this screen.
                let x0 = max(quartz.origin.x, frame.origin.x)
                let x1 = min(quartz.origin.x + quartz.width, frame.origin.x + frame.width)
                guard x1 - x0 > 48 else { continue }
                // The window's top edge must live on this screen.
                let localY = quartz.origin.y - quartzTop
                guard localY >= -2, localY <= frame.height - 8 else { continue }
                local[window.id] = CGRect(x: x0 - frame.origin.x,
                                          y: localY,
                                          width: x1 - x0,
                                          height: quartz.height)
            }
            overlay.sim.syncSurfaces(windowFrames: local)
        }
    }
}
