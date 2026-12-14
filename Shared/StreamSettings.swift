import Foundation

enum StreamSettings {
    static let groupIdentifier = "group.com.local.teslamirror"
    static let defaultFramesPerSecond: Int32 = 15
    private static let frameRateKey = "framesPerSecond"

    enum SettingsError: LocalizedError {
        case groupUnavailable
        case invalidFrameRate

        var errorDescription: String? {
            switch self {
            case .groupUnavailable:
                return "The shared App Group is unavailable. Check the app and broadcast extension signing."
            case .invalidFrameRate:
                return "The saved frame rate must be between 1 and 30 fps."
            }
        }
    }

    private static func sharedDefaults() throws -> UserDefaults {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) != nil,
              let defaults = UserDefaults(suiteName: groupIdentifier) else {
            throw SettingsError.groupUnavailable
        }
        return defaults
    }

    static func loadFrameRate() throws -> Int32 {
        let defaults = try sharedDefaults()
        guard defaults.object(forKey: frameRateKey) != nil else {
            return defaultFramesPerSecond
        }
        let value = defaults.integer(forKey: frameRateKey)
        guard (1...30).contains(value) else {
            throw SettingsError.invalidFrameRate
        }
        return Int32(value)
    }

    static func saveFrameRate(_ value: Int32) throws {
        guard (1...30).contains(value) else {
            throw SettingsError.invalidFrameRate
        }
        try sharedDefaults().set(Int(value), forKey: frameRateKey)
    }
}
