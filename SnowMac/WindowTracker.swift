import CoreGraphics
import Foundation

struct TrackedWindow: Equatable {
    let id: CGWindowID
    /// Frame in Quartz global coordinates (origin at the top-left of the primary display, y grows down).
    let frame: CGRect
}

/// Polls the on-screen window list twice per second.
///
/// Bounds and layer information are visible without Screen Recording or
/// Accessibility permissions, so the app needs no special entitlements.
final class WindowTracker {
    private(set) var windows: [TrackedWindow] = []

    var onUpdate: (([TrackedWindow]) -> Void)?

    private var timer: Timer?

    func start() {
        poll()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else {
            return
        }

        var result: [TrackedWindow] = []
        result.reserveCapacity(32)

        for entry in rawList {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? Int32,
                  ownerPID != ownPID,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let bounds = CGRect(dictionaryRepresentation: (entry[kCGWindowBounds as String] as? [String: Any] ?? [:]) as CFDictionary),
                  bounds.width > 48,
                  bounds.height > 48,
                  let number = entry[kCGWindowNumber as String] as? Int else {
                continue
            }
            if let alpha = entry[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            result.append(TrackedWindow(id: CGWindowID(number), frame: bounds))
        }

        windows = result
        onUpdate?(result)
    }
}
