import Foundation
import PlaybackKit

/// Machine-local user choice, separate from account-scoped EQ presets and media credentials.
enum MacAudioOutputPreferences {
    private static let key = "com.revamped.mac.audio-output-uid.v1"

    static func load(from defaults: UserDefaults) -> OutputDevicePreference {
        guard let value = defaults.string(forKey: key), let uid = OutputDeviceUID(value) else {
            return .systemDefault
        }
        return .device(uid)
    }

    static func save(_ preference: OutputDevicePreference, to defaults: UserDefaults) {
        switch preference {
        case .systemDefault: defaults.removeObject(forKey: key)
        case .device(let uid): defaults.set(uid.privateCoreAudioValue, forKey: key)
        }
    }
}
