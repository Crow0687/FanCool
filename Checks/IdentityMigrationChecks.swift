import Foundation
import FanCoolCore

private final class MigrationFixture: LegacyMigrationOperations {
    var events: [String] = []
    var failure: String?
    var rollbackFails = false
    func step(_ name: String) throws {
        events.append(name)
        if failure == name { throw FanCoolError.hardware(name) }
    }
    func validate() throws { try step("validate") }
    func stop() throws { try step("stop") }
    func archive() throws { try step("archive") }
    func uninstallAndRecover() throws { try step("recover-and-uninstall") }
    func verifyRemoved() throws { try step("verify") }
    func resumeRecovery() throws {
        try step("resume-recovery")
        if rollbackFails { throw FanCoolError.unavailable }
    }
}

func runIdentityMigrationChecks() throws -> Int {
    var count = 0
    func expect(_ value: Bool, _ name: String) throws {
        guard value else { throw FanCoolError.hardware("Identity migration check failed: \(name)") }
        count += 1
    }
    try expect(HelperIdentity.appIdentifier == "local.fancool.app" && HelperIdentity.service == "local.fancool.helper"
        && HelperIdentity.helperIdentifier == HelperIdentity.service, "active app and helper identities use FanCool")
    try expect(HelperIdentity.executablePath.hasSuffix("/local.fancool.helper")
        && HelperIdentity.launchPlistPath.hasSuffix("/local.fancool.helper.plist")
        && HelperIdentity.configurationDirectory.hasSuffix("/FanCool"), "active paths use FanCool")
    try expect(Set(LegacyInstallation.knownPaths).isDisjoint(with: [HelperIdentity.executablePath, HelperIdentity.launchPlistPath,
        HelperIdentity.configurationPath, HelperIdentity.journalPath, HelperIdentity.compatibilityLeasePath]), "legacy cleanup cannot remove active installation paths")
    let absent = MigrationFixture()
    try LegacyHelperMigration.run(present: false, operations: absent)
    try expect(absent.events.isEmpty, "fresh installations never execute legacy operations")
    let success = MigrationFixture()
    try LegacyHelperMigration.run(present: true, operations: success)
    let sequence = ["validate", "stop", "archive", "recover-and-uninstall", "verify"]
    try expect(success.events == sequence, "validation and archival precede recovery/removal and new-service admission")
    for (index, name) in sequence.enumerated() {
        let broken = MigrationFixture(); broken.failure = name
        do {
            try LegacyHelperMigration.run(present: true, operations: broken)
            try expect(false, "migration must throw at \(name)")
        } catch {
            try expect(broken.events == Array(sequence.prefix(index + 1)) + (index == 0 ? [] : ["resume-recovery"]),
                       "failure at \(name) blocks all later operations and only validated services can resume recovery")
        }
    }
    let rollback = MigrationFixture(); rollback.failure = "recover-and-uninstall"; rollback.rollbackFails = true
    do { try LegacyHelperMigration.run(present: true, operations: rollback); try expect(false, "rollback failure must still block install") }
    catch { try expect(error.localizedDescription == "recover-and-uninstall", "recovery retry failure preserves the original migration error") }

    let suite = "FanCool.IdentityChecks." + UUID().uuidString
    let store = UserDefaults(suiteName: suite)!
    defer { store.removePersistentDomain(forName: suite) }
    let session = Data("saved manual targets".utf8)
    let old: [String: Any] = [FanPreferences.profileKey: SmartProfile.quiet.rawValue,
                             "FanCool.appliedSession.v1": session, "unrelated": "ignored"]
    try expect(LegacyInstallation.importPreferences(old, into: store), "first import migrates the old app domain")
    try expect(FanPreferences.profile(in: store) == .quiet && store.data(forKey: "FanCool.appliedSession.v1") == session,
               "saved strategy and applied session survive the bundle ID change")
    try expect(store.object(forKey: "unrelated") == nil, "migration imports only known product preferences")
    store.set(SmartProfile.cool.rawValue, forKey: FanPreferences.profileKey)
    try expect(!LegacyInstallation.importPreferences(old, into: store) && FanPreferences.profile(in: store) == .cool,
               "old preferences cannot reappear after the user changes the new domain")
    store.removePersistentDomain(forName: suite)
    store.set(SmartProfile.balanced.rawValue, forKey: FanPreferences.profileKey)
    _ = LegacyInstallation.importPreferences(old, into: store)
    try expect(FanPreferences.profile(in: store) == .balanced, "existing new-domain choices win during first import")
    store.removePersistentDomain(forName: suite)
    _ = LegacyInstallation.importPreferences([FanPreferences.profileKey: "invalid", "FanCool.appliedSession.v1": "not data"], into: store)
    try expect(store.object(forKey: FanPreferences.profileKey) == nil && store.object(forKey: "FanCool.appliedSession.v1") == nil,
               "invalid preference types are not imported")
    return count
}
