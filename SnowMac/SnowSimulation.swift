import CoreGraphics
import Foundation

// MARK: - Landing surface (window top edge or the screen ground)

/// A horizontal surface snow can settle on, discretised into columns.
/// Heights grow "upwards" from the surface line, which in our y-down
/// coordinate space means the visible snow line is `y - height(x)`.
final class SnowSurface {
    static let groundID: UInt32 = 0

    let id: UInt32
    let columnWidth: Float = 8

    var x: Float
    var y: Float          // surface line, local y-down points
    var width: Float
    var maxHeight: Float
    var heights: [Float]
    /// Per-column capacity: real drifts never saturate to a flat line,
    /// so every column tops out at its own random level.
    var capacities: [Float]
    /// Set when the backing window is not on screen (closed or on another
    /// Space). After a grace period the snow melts; if the window comes
    /// back first, the cap is still there.
    var missingSince: Float?

    init(id: UInt32, x: Float, y: Float, width: Float, maxHeight: Float) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.maxHeight = maxHeight
        let count = max(1, Int((width / 8).rounded(.up)))
        self.heights = [Float](repeating: 0, count: count)
        self.capacities = SnowSurface.makeCapacities(count: count, maxHeight: maxHeight)
    }

    private static func makeCapacities(count: Int, maxHeight: Float) -> [Float] {
        // Smoothly varying capacities: neighbouring columns differ a little,
        // distant ones a lot — like wind-sculpted snow.
        var caps = [Float](repeating: 0, count: count)
        var level = Float.random(in: 0.7...0.95)
        for i in 0..<count {
            level += Float.random(in: -0.16...0.16)
            level = min(1.0, max(0.55, level))
            caps[i] = maxHeight * level
        }
        return caps
    }

    /// Window moved or resized: keep the accumulated snow, resampling the
    /// heightmap proportionally onto the new width instead of shedding it.
    func retarget(x newX: Float, y newY: Float, width newWidth: Float) {
        let newCount = max(1, Int((newWidth / columnWidth).rounded(.up)))
        if newCount != heights.count {
            let oldHeights = heights
            let oldCaps = capacities
            var newHeights = [Float](repeating: 0, count: newCount)
            var newCaps = [Float](repeating: 0, count: newCount)
            let ratio = Float(oldHeights.count) / Float(newCount)
            for i in 0..<newCount {
                // Nearest-neighbour resample, then light smoothing.
                let src = min(oldHeights.count - 1, Int((Float(i) + 0.5) * ratio))
                newHeights[i] = oldHeights[src]
                newCaps[i] = oldCaps[src]
            }
            if newCount > 2 {
                for i in 1..<(newCount - 1) {
                    newHeights[i] = newHeights[i] * 0.6 + (newHeights[i - 1] + newHeights[i + 1]) * 0.2
                }
            }
            heights = newHeights
            capacities = newCaps
        }
        x = newX
        y = newY
        width = newWidth
    }

    var isEmpty: Bool {
        for h in heights where h > 0.01 { return false }
        return true
    }

    func height(atGlobalX gx: Float) -> Float {
        let col = Int(((gx - x) / columnWidth).rounded(.down))
        guard heights.indices.contains(col) else { return 0 }
        return heights[col]
    }

    /// A flake lands: snow piles into the nearest column and dusts its
    /// neighbours, then slumps sideways so drifts look wind-packed.
    /// The random multiplier keeps the surface organically uneven.
    func deposit(atGlobalX gx: Float, amount: Float) {
        let col = Int(((gx - x) / columnWidth).rounded(.down))
        guard heights.indices.contains(col) else { return }
        let jitter = Float.random(in: 0.45...1.75)
        let a = amount * jitter
        heights[col] = min(capacities[col], heights[col] + a * 0.60)
        if col > 0 { heights[col - 1] = min(capacities[col - 1], heights[col - 1] + a * 0.22) }
        if col + 1 < heights.count { heights[col + 1] = min(capacities[col + 1], heights[col + 1] + a * 0.22) }
        slump(around: col)
    }

    private func slump(around col: Int) {
        let threshold: Float = 4.5
        let lo = max(0, col - 8)
        let hi = min(heights.count - 1, col + 8)
        guard lo < hi else { return }
        for _ in 0..<2 {
            var i = lo
            while i < hi {
                let d = heights[i] - heights[i + 1]
                if d > threshold {
                    let move = d * 0.18
                    heights[i] -= move
                    heights[i + 1] = min(capacities[i + 1], heights[i + 1] + move * 0.9)
                } else if d < -threshold {
                    let move = -d * 0.18
                    heights[i + 1] -= move
                    heights[i] = min(capacities[i], heights[i] + move * 0.9)
                }
                i += 1
            }
        }
    }

    func melt(by amount: Float) {
        for i in heights.indices where heights[i] > 0 {
            heights[i] = max(0, heights[i] - amount)
        }
    }
}

// MARK: - Flake

struct Flake {
    var x: Float
    var y: Float
    var vx: Float
    var depth: Float      // 0 = far away, 1 = close to the glass
    var size: Float       // diameter in points
    var fallSpeed: Float  // base vertical speed, pt/s
    var phase: Float      // sway phase
    var spin: Float       // rotation speed
    var rot: Float
    var alpha: Float
}

// MARK: - Render payloads (mirrored in Shaders.metal)

struct FlakeRenderData {
    var x, y, size, alpha, rot, depth: Float
}

struct ColumnRenderData {
    var x, y, w, h, seed, alpha, settle: Float
}

// MARK: - Simulation (one per screen)

final class SnowSimulation {
    let screenSize: CGSize

    private(set) var flakes: [Flake] = []
    private var surfaces: [UInt32: SnowSurface] = [:]
    private let ground: SnowSurface

    var snowEnabled = true
    var accumulationEnabled = true
    var windStrength: Float = Float(WindStrength.breeze.rawValue)
    var targetFlakeCount: Int = 2200

    private var time: Float = 0
    private var wind: Float = 0
    private var windTarget: Float = 0
    private var windTimer: Float = 0

    init(screenSize: CGSize) {
        self.screenSize = screenSize
        self.ground = SnowSurface(id: SnowSurface.groundID,
                                  x: 0,
                                  y: Float(screenSize.height),
                                  width: Float(screenSize.width),
                                  maxHeight: 60)
        self.targetFlakeCount = Int(Float(screenSize.width) * 1.4)
    }

    // MARK: Window surfaces

    /// Called by the overlay controller with window frames already converted
    /// to this screen's local y-down coordinates (and clipped to the screen).
    func syncSurfaces(windowFrames: [UInt32: CGRect]) {
        // New, moved and resized windows. Snow is kept across moves and
        // resizes (resampled), never shed abruptly.
        for (id, frame) in windowFrames {
            let x = Float(frame.origin.x)
            let y = Float(frame.origin.y)
            let w = Float(frame.width)
            if let surface = surfaces[id] {
                if abs(surface.x - x) > 0.5 || abs(surface.y - y) > 0.5 || abs(surface.width - w) > 0.5 {
                    surface.retarget(x: x, y: y, width: w)
                }
                surface.missingSince = nil
            } else {
                surfaces[id] = SnowSurface(id: id, x: x, y: y, width: w, maxHeight: 20)
            }
        }
        // Windows that left the screen (closed or on another Space) get a
        // grace period before their caps start melting — Space switching
        // back and forth must not churn the snow.
        for (id, surface) in surfaces where id != SnowSurface.groundID {
            if windowFrames[id] == nil, surface.missingSince == nil {
                surface.missingSince = time
            }
        }
    }

    // MARK: Update

    /// Compact array rebuilt once per frame so the per-flake collision scan
    /// never touches the dictionary.
    private var activeSurfaces: [SnowSurface] = []

    /// True when nothing is falling and everything has melted — the overlay
    /// can then be paused to burn zero GPU/CPU.
    var isVisuallyEmpty: Bool {
        guard flakes.isEmpty, ground.isEmpty else { return false }
        for surface in surfaces.values where !surface.isEmpty { return false }
        return true
    }

    func update(dt rawDt: Float) {
        let dt = min(rawDt, 1.0 / 20.0)   // clamp hitches
        time += dt
        updateWind(dt: dt)

        // Melt: barely noticeable while snowing (equilibrium), fast when off.
        let meltRate: Float = snowEnabled ? 0.12 : 7.0
        ground.melt(by: meltRate * dt)
        let gracePeriod: Float = 25   // seconds off-screen before a cap melts
        for surface in surfaces.values where surface.id != SnowSurface.groundID {
            let rate: Float
            if let missing = surface.missingSince, time - missing > gracePeriod {
                rate = 6.0            // window closed long ago: melt away
            } else {
                rate = meltRate
            }
            surface.melt(by: rate * dt)
        }
        surfaces = surfaces.filter { $0.value.missingSince == nil || !$0.value.isEmpty }
        activeSurfaces = surfaces.values.filter {
            $0.id != SnowSurface.groundID && $0.missingSince == nil
        }.sorted { $0.y < $1.y }

        if snowEnabled {
            adjustFlakePopulation()
        } else if !flakes.isEmpty {
            flakes.removeAll(keepingCapacity: true)
        }

        let margin: Float = 48
        let width = Float(screenSize.width)
        let height = Float(screenSize.height)

        for i in flakes.indices {
            var f = flakes[i]

            // Horizontal: layered sway + gusty wind, damped like real drag.
            let sway = sinf(time * (0.55 + f.depth * 0.95) + f.phase) * (5.0 + 15.0 * f.depth)
            let targetVx = wind * (14.0 + 60.0 * f.depth) + sway
            f.vx += (targetVx - f.vx) * min(1, dt * 1.7)

            // Vertical: slow floaty fall with a subtle per-flake shimmer.
            let vy = f.fallSpeed * (1.0 + 0.12 * sinf(time * 1.3 + f.phase * 2.0))

            f.x += f.vx * dt
            f.y += vy * dt
            f.rot += f.spin * dt

            if f.x < -margin { f.x += width + margin * 2 }
            else if f.x > width + margin { f.x -= width + margin * 2 }

            if accumulationEnabled, trySettle(&f) {
                respawn(&f)
            } else if f.y - f.size > height {
                if accumulationEnabled {
                    ground.deposit(atGlobalX: f.x, amount: f.size * 0.20)
                }
                respawn(&f)
            }

            flakes[i] = f
        }
    }

    /// Lands the flake on the first surface it crosses. Returns true if settled.
    private func trySettle(_ f: inout Flake) -> Bool {
        let r = f.size * 0.5
        let bottom = f.y + r

        // Window caps, highest first (sorted in update()).
        for surface in activeSurfaces {
            guard f.x >= surface.x - 2, f.x <= surface.x + surface.width + 2 else { continue }
            let capLine = surface.y - surface.height(atGlobalX: f.x)
            if bottom >= capLine, f.y < surface.y + 3 {
                surface.deposit(atGlobalX: f.x, amount: f.size * 0.22)
                return true
            }
        }

        // Ground drift.
        let groundLine = Float(screenSize.height) - ground.height(atGlobalX: f.x)
        if bottom >= groundLine {
            ground.deposit(atGlobalX: f.x, amount: f.size * 0.22)
            return true
        }
        return false
    }

    private func respawn(_ f: inout Flake) {
        f.x = Float.random(in: -40...(Float(screenSize.width) + 40))
        f.y = Float.random(in: -140 ... -8)
        f.vx = 0
        f.rot = Float.random(in: 0...(2 * .pi))
    }

    private func makeFlake(anywhere: Bool) -> Flake {
        let depth = Float.random(in: 0...1)
        let size = 1.6 + depth * depth * 4.6 + Float.random(in: 0...0.8)
        return Flake(
            x: Float.random(in: 0...Float(screenSize.width)),
            y: anywhere ? Float.random(in: 0...Float(screenSize.height)) : Float.random(in: -120 ... -8),
            vx: 0,
            depth: depth,
            size: size,
            fallSpeed: 26 + depth * 52 + Float.random(in: -6...6),
            phase: Float.random(in: 0...(2 * .pi)),
            spin: Float.random(in: -1.2...1.2) * (0.4 + depth),
            rot: Float.random(in: 0...(2 * .pi)),
            alpha: 0.45 + depth * 0.55
        )
    }

    private func adjustFlakePopulation() {
        if flakes.count < targetFlakeCount {
            let add = min(targetFlakeCount - flakes.count, 40)
            for _ in 0..<add { flakes.append(makeFlake(anywhere: flakes.isEmpty)) }
        } else if flakes.count > targetFlakeCount {
            flakes.removeLast(flakes.count - targetFlakeCount)
        }
    }

    private func updateWind(dt: Float) {
        windTimer -= dt
        if windTimer <= 0 {
            windTimer = Float.random(in: 2.5...6.5)
            windTarget = Float.random(in: -1...1) * windStrength
        }
        wind += (windTarget - wind) * min(1, dt * 0.45)
        wind += sinf(time * 0.33) * 0.0008 * windStrength
    }

    // MARK: Render extraction

    func flakeRenderData(into buffer: UnsafeMutablePointer<FlakeRenderData>, capacity: Int) -> Int {
        let count = min(flakes.count, capacity)
        for i in 0..<count {
            let f = flakes[i]
            buffer[i] = FlakeRenderData(x: f.x, y: f.y, size: f.size,
                                        alpha: f.alpha, rot: f.rot, depth: f.depth)
        }
        return count
    }

    func columnRenderData(into buffer: UnsafeMutablePointer<ColumnRenderData>, capacity: Int) -> Int {
        var count = 0
        func emit(surface: SnowSurface, isGround: Bool) {
            let cw = surface.columnWidth
            // Window caps spill 4pt onto the window below and dissolve there;
            // the ground drift runs to the bottom of the screen.
            let overhang: Float = isGround ? 3.0 : 4.5
            for i in 0..<surface.heights.count {
                let h = surface.heights[i]
                guard h > 0.4 else { continue }
                guard count < capacity else { return }
                let cx = surface.x + Float(i) * cw
                // Overlap neighbours by 2pt so columns fuse into one band.
                buffer[count] = ColumnRenderData(
                    x: cx - 1,
                    y: surface.y - h,
                    w: cw + 2,
                    h: h + overhang,
                    seed: Float(surface.id &* 2654435761 &+ UInt32(i)) * 0.0001,
                    alpha: 1,
                    settle: isGround ? 1 : 0
                )
                count += 1
            }
        }
        for surface in surfaces.values where surface.id != SnowSurface.groundID {
            emit(surface: surface, isGround: false)
        }
        emit(surface: ground, isGround: true)
        return count
    }
}
