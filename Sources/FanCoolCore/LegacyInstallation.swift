import Foundation
import Darwin

/// Historical identifiers exist only to migrate or remove an older installation.
/// New code must use HelperIdentity for all active services and data paths.
public enum LegacyInstallation {
    public static let appIdentifier = "local.minifan.app"
    public static let service = "local.minifan.helper"
    public static let executablePath = "/Library/PrivilegedHelperTools/" + service
    public static let launchPlistPath = "/Library/LaunchDaemons/" + service + ".plist"
    public static let configurationDirectory = "/Library/Application Support/MiniFan"
    public static let configurationPath = configurationDirectory + "/authorization.json"
    public static let dataFiles = ["authorization.json", "control-state.json", "fan-control-lease.json", "smc-writes.jsonl", "smc-writes.jsonl.previous"]
    public static var knownPaths: [String] {
        [executablePath, launchPlistPath] + dataFiles.map { configurationDirectory + "/" + $0 }
    }
    public static var isPresent: Bool {
        knownPaths.contains { path in var info = stat(); return lstat(path, &info) == 0 }
    }
    public static let preferenceKeys = [FanPreferences.profileKey, "FanCool.appliedSession.v1"]
    private static let preferenceMarker = "FanCool.identityMigration.v1"

    /// Import only product preferences, once. Existing new-domain choices win.
    @discardableResult
    public static func importPreferences(_ oldDomain: [String: Any], into defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: preferenceMarker) else { return false }
        for key in preferenceKeys where defaults.object(forKey: key) == nil {
            guard let value = oldDomain[key] else { continue }
            if key == FanPreferences.profileKey, let name = value as? String, SmartProfile(rawValue: name) != nil {
                defaults.set(name, forKey: key)
            } else if key == "FanCool.appliedSession.v1", let data = value as? Data {
                // SavedFanSession performs its existing validation before use.
                defaults.set(data, forKey: key)
            }
        }
        defaults.set(true, forKey: preferenceMarker)
        return true
    }
    public static func migrateUserPreferences() {
        let defaults = UserDefaults.standard
        guard let oldDomain = defaults.persistentDomain(forName: appIdentifier) else { return }
        _ = importPreferences(oldDomain, into: defaults)
        // Keep the original domain until the privileged migration succeeds, so
        // returning to the old App after an installation failure retains settings.
        _ = defaults.synchronize()
    }
    /// Call only after a successful reply from the authenticated new helper.
    public static func finishUserPreferencesMigration() {
        let defaults = UserDefaults.standard
        guard !isPresent, defaults.bool(forKey: preferenceMarker),
              defaults.persistentDomain(forName: appIdentifier) != nil,
              defaults.synchronize() else { return }
        defaults.removePersistentDomain(forName: appIdentifier)
    }
}

public protocol LegacyMigrationOperations {
    func validate() throws
    func stop() throws
    func archive() throws
    func uninstallAndRecover() throws
    func verifyRemoved() throws
    func resumeRecovery() throws
}

public enum LegacyHelperMigration {
    public static func run(present: Bool, operations: LegacyMigrationOperations) throws {
        guard present else { return }
        // Never execute or restart an unvalidated legacy executable.
        try operations.validate()
        do {
            try operations.stop()
            try operations.archive()
            try operations.uninstallAndRecover()
            try operations.verifyRemoved()
        } catch {
            // Its original daemon can keep retrying dirty recovery records.
            try? operations.resumeRecovery()
            throw error
        }
    }
}
