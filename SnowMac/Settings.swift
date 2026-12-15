import Foundation

enum SnowIntensity: Int, CaseIterable {
    case light = 900
    case medium = 2200
    case heavy = 4200

    var title: String {
        switch self {
        case .light: return "Лёгкий снег"
        case .medium: return "Умеренный"
        case .heavy: return "Метель"
        }
    }

    /// Target number of live flakes per point of screen width, scaled later.
    var flakesPerScreenWidth: Double {
        Double(rawValue) / 1500.0
    }
}

enum WindStrength: Double, CaseIterable {
    case calm = 0.12
    case breeze = 0.45
    case gusty = 1.0

    var title: String {
        switch self {
        case .calm: return "Штиль"
        case .breeze: return "Лёгкий бриз"
        case .gusty: return "Порывистый"
        }
    }
}

final class Settings {
    static let shared = Settings()

    private let defaults = UserDefaults.standard

    private enum Key {
        static let snowEnabled = "snowEnabled"
        static let accumulationEnabled = "accumulationEnabled"
        static let intensity = "intensity"
        static let wind = "wind"
    }

    var snowEnabled: Bool {
        get { defaults.object(forKey: Key.snowEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.snowEnabled) }
    }

    var accumulationEnabled: Bool {
        get { defaults.object(forKey: Key.accumulationEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.accumulationEnabled) }
    }

    var intensity: SnowIntensity {
        get { SnowIntensity(rawValue: defaults.integer(forKey: Key.intensity)) ?? .medium }
        set { defaults.set(newValue.rawValue, forKey: Key.intensity) }
    }

    var wind: WindStrength {
        get {
            let raw = defaults.object(forKey: Key.wind) as? Double ?? WindStrength.breeze.rawValue
            return WindStrength(rawValue: raw) ?? .breeze
        }
        set { defaults.set(newValue.rawValue, forKey: Key.wind) }
    }
}
