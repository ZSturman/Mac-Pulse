import Foundation

/// Where settings are stored. UI test runs that use a storage fixture (`-MacPulseStorageFixture`, Debug builds only)
/// read and write a separate preferences suite, so tests never change the installed app's settings
/// (the Debug and installed apps share a bundle identifier). The suite is cleared at each fixture launch
/// unless `-MacPulseKeepTestSettings YES` is passed, which a relaunch uses to check that settings persist.
/// Launch arguments such as `-storageAlertThreshold 20` still apply to either store for that run only.
enum AppSettings {
    static let testSuiteName = "com.local.MacPulse.uitest"

    static let defaults: UserDefaults = {
        #if DEBUG
        let standard = UserDefaults.standard
        if standard.string(forKey: "MacPulseStorageFixture") != nil, let suite = UserDefaults(suiteName: testSuiteName) {
            if !standard.bool(forKey: "MacPulseKeepTestSettings") {
                suite.removePersistentDomain(forName: testSuiteName)
            }
            return suite
        }
        #endif
        return .standard
    }()
}
