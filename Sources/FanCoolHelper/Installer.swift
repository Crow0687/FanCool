import Foundation
import FanCoolCore
import Darwin

enum Installer {
    static func install(clientHash: String, expectedHelperHash: String, userID: UInt32) throws {
        guard geteuid() == 0, HelperIdentity.currentCodeHash() == expectedHelperHash else {
            throw FanCoolError.hardware("后台服务身份校验失败，未安装。")
        }
        let authorization = try InstalledAuthorization(clientCodeHash: clientHash, helperCodeHash: expectedHelperHash, userID: userID)
        for path in ["/Library/PrivilegedHelperTools", "/Library/LaunchDaemons", HelperIdentity.configurationDirectory] {
            try createProtectedDirectory(path)
        }
        try stopExistingService()
        try recoverPendingControl()
        try migrateLegacyInstallation(archiveLogs: true)
        let files = FileManager.default
        let temporary = "/Library/PrivilegedHelperTools/.fancool-\(UUID().uuidString)"
        defer { try? files.removeItem(atPath: temporary) }
        try files.copyItem(atPath: CommandLine.arguments[0], toPath: temporary)
        try files.setAttributes([.posixPermissions: 0o755, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: temporary)
        guard HelperIdentity.codeHash(at: URL(fileURLWithPath: temporary)) == expectedHelperHash else {
            throw FanCoolError.hardware("复制后的后台服务签名不一致，未启用。")
        }
        guard rename(temporary, HelperIdentity.executablePath) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        try JSONEncoder().encode(authorization).write(to: URL(fileURLWithPath: HelperIdentity.configurationPath), options: .atomic)
        try files.setAttributes([.posixPermissions: 0o644, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: HelperIdentity.configurationPath)
        let plist: [String: Any] = [
            "Label": HelperIdentity.service,
            "ProgramArguments": [HelperIdentity.executablePath, "--daemon"],
            "MachServices": [HelperIdentity.service: true],
            "UserName": "root", "ProcessType": "Adaptive", "ExitTimeOut": 20,
            "KeepAlive": ["SuccessfulExit": false], "ThrottleInterval": 3
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: HelperIdentity.launchPlistPath), options: .atomic)
        try files.setAttributes([.posixPermissions: 0o644, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: HelperIdentity.launchPlistPath)
        try launchctl(["bootstrap", "system", HelperIdentity.launchPlistPath])
        print("FanCool 后台服务已安装并绑定当前 app。")
    }
    static func uninstall() throws {
        guard geteuid() == 0 else { throw FanCoolError.hardware("移除后台服务需要管理员授权。") }
        try stopExistingService()
        try recoverPendingControl()
        try migrateLegacyInstallation(archiveLogs: false)
        for path in [HelperIdentity.launchPlistPath, HelperIdentity.executablePath, HelperIdentity.configurationPath, HelperIdentity.journalPath,
                     HelperIdentity.compatibilityLeasePath, HelperIdentity.auditPath, HelperIdentity.auditPath + ".previous",
                     HelperIdentity.configurationDirectory + "/smc-writes.legacy.jsonl",
                     HelperIdentity.configurationDirectory + "/smc-writes.legacy.previous.jsonl"] {
            if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }
        }
        _ = rmdir(HelperIdentity.configurationDirectory)
        print("FanCool 后台服务已移除。")
    }
    private static func createProtectedDirectory(_ path: String) throws {
        if !FileManager.default.fileExists(atPath: path) {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o755, .ownerAccountID: 0, .groupOwnerAccountID: 0])
        }
        guard HelperIdentity.isProtectedPath(path, directory: true) else {
            throw FanCoolError.hardware("安装目录权限不安全：\(path)。未继续安装。")
        }
    }
    fileprivate static func stopExistingService(service: String = HelperIdentity.service) throws {
        let status = try launchctl(["print", "system/" + service], allowFailure: true)
        if status == 0 { try launchctl(["bootout", "system/" + service]) }
    }
    private static func migrateLegacyInstallation(archiveLogs: Bool) throws {
        let loaded = try launchctl(["print", "system/" + LegacyInstallation.service], allowFailure: true) == 0
        try LegacyHelperMigration.run(present: loaded || LegacyInstallation.isPresent,
                                    operations: LegacyMigration(archiveLogs: archiveLogs))
    }
    private static func recoverPendingControl() throws {
        let lease = try FirmwareLeaseJournal.load()
        let ids = ControlJournal.load()
        guard lease != nil || !ids.isEmpty else { return }
        let audit = try WriteAudit(url: URL(fileURLWithPath: HelperIdentity.auditPath), owner: 0)
        let hardware = try SMCHardware(audit: audit, compatibilityLease: lease, saveCompatibilityLease: FirmwareLeaseJournal.save)
        let session = ControlSession(hardware: hardware, ownershipChanged: ControlJournal.save)
        session.recover(ids)
        // The global reset can acknowledge asynchronously. Keep the old recovery
        // record and allow it to settle before installing/removing a daemon.
        for _ in 0..<12 where !session.controlledFans.isEmpty || !hardware.recoveryFans.isEmpty {
            usleep(250_000)
            session.check()
        }
        guard session.controlledFans.isEmpty, hardware.recoveryFans.isEmpty else {
            throw FanCoolError.hardware("旧控制会话尚未恢复系统，已保留恢复记录，未继续替换或移除后台。")
        }
    }
    @discardableResult
    fileprivate static func launchctl(_ arguments: [String], allowFailure: Bool = false) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = output
        try process.run()
        let errorData = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 && !allowFailure {
            throw FanCoolError.hardware("后台服务启停失败：\(String(decoding: errorData, as: UTF8.self))")
        }
        return process.terminationStatus
    }
}

private struct LegacyMigration: LegacyMigrationOperations {
    let archiveLogs: Bool

    func validate() throws {
        for directory in ["/Library/PrivilegedHelperTools", "/Library/LaunchDaemons", LegacyInstallation.configurationDirectory] {
            guard HelperIdentity.isProtectedPath(directory, directory: true) else { throw unsafeLegacy() }
        }
        for path in [LegacyInstallation.executablePath, LegacyInstallation.launchPlistPath, LegacyInstallation.configurationPath] {
            guard HelperIdentity.isProtectedPath(path, directory: false) else { throw unsafeLegacy() }
        }
        let authorization = try JSONDecoder().decode(InstalledAuthorization.self,
            from: Data(contentsOf: URL(fileURLWithPath: LegacyInstallation.configurationPath)))
        guard authorization.userID > 0, HelperIdentity.validCodeHash(authorization.clientCodeHash),
              HelperIdentity.validCodeHash(authorization.helperCodeHash),
              HelperIdentity.codeHash(at: URL(fileURLWithPath: LegacyInstallation.executablePath)) == authorization.helperCodeHash else {
            throw unsafeLegacy()
        }
        // Validate dirty records before delegating recovery to the signed old
        // helper; its older journal loader must not silently ignore corrupt data.
        for name in ["control-state.json", "fan-control-lease.json"] {
            let path = LegacyInstallation.configurationDirectory + "/" + name
            var info = stat()
            if lstat(path, &info) != 0 {
                guard errno == ENOENT else { throw unsafeLegacy() }
                continue
            }
            guard HelperIdentity.isProtectedPath(path, directory: false), info.st_mode & 0o077 == 0, info.st_nlink == 1 else { throw unsafeLegacy() }
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            if name == "control-state.json" {
                let ids = try JSONDecoder().decode([Int].self, from: data)
                guard ids.allSatisfy({ (0..<10).contains($0) }) else { throw unsafeLegacy() }
            } else {
                guard try JSONDecoder().decode(FirmwareControlLease.self, from: data).isValid else { throw unsafeLegacy() }
            }
        }
    }
    func stop() throws { try Installer.stopExistingService(service: LegacyInstallation.service) }
    func archive() throws {
        guard archiveLogs else { return }
        for (sourceName, destinationName) in [("smc-writes.jsonl", "smc-writes.legacy.jsonl"),
                                             ("smc-writes.jsonl.previous", "smc-writes.legacy.previous.jsonl")] {
            let source = LegacyInstallation.configurationDirectory + "/" + sourceName
            let fd = open(source, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            if fd < 0 { if errno == ENOENT { continue }; throw unsafeLegacy() }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size <= 4 * 1024 * 1024 else { throw unsafeLegacy() }
            let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
            let destination = HelperIdentity.configurationDirectory + "/" + destinationName
            let target = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            if target < 0 {
                // An earlier migration attempt may already have archived it.
                var existing = stat()
                guard errno == EEXIST, lstat(destination, &existing) == 0,
                      existing.st_uid == 0, existing.st_mode & S_IFMT == S_IFREG,
                      existing.st_mode & 0o077 == 0, existing.st_nlink == 1 else { throw unsafeLegacy() }
                continue
            }
            defer { close(target) }
            do {
                try FileHandle(fileDescriptor: target, closeOnDealloc: false).write(contentsOf: data)
                guard fsync(target) == 0 else { throw unsafeLegacy() }
            } catch { _ = unlink(destination); throw error }
        }
    }
    func uninstallAndRecover() throws {
        // Fixed protected executable, pinned to the root-owned authorization
        // hash above. Its own old paths allow it to release Ftst and dirty fans
        // before deleting any ownership records. Never run a shell or a path
        // supplied by user preferences.
        try validate()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: LegacyInstallation.executablePath)
        process.arguments = ["--uninstall"]
        let output = Pipe()
        process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw FanCoolError.hardware("旧后台迁移未完成，已保留恢复记录：\(String(decoding: data, as: UTF8.self))")
        }
    }
    func verifyRemoved() throws {
        guard !LegacyInstallation.isPresent,
              try Installer.launchctl(["print", "system/" + LegacyInstallation.service], allowFailure: true) != 0 else {
            throw FanCoolError.hardware("旧后台仍然存在，未启用新后台。")
        }
        let hardware = try SMCHardware()
        let fans = try hardware.fans()
        let globalReleased = hardware.isByteRegister("Ftst") ? try hardware.number("Ftst") == 0 : true
        guard fans.allSatisfy({ $0.mode == 0 || $0.mode == 3 }), globalReleased else {
            throw FanCoolError.hardware("旧后台已退出，但风扇系统模式尚未确认，未启用新后台；请稍后重试授权。")
        }
    }
    func resumeRecovery() throws {
        guard LegacyInstallation.isPresent else { return }
        try validate()
        _ = try Installer.launchctl(["bootstrap", "system", LegacyInstallation.launchPlistPath], allowFailure: true)
    }
    private func unsafeLegacy() -> FanCoolError {
        .hardware("旧后台文件、签名或恢复记录不完整或权限异常，未执行迁移；请先修复旧版后台，再更新授权。")
    }
}
