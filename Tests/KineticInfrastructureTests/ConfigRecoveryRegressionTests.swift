import Foundation
import KineticDomain
import Testing
import KineticInfrastructure

@Suite struct ConfigRecoveryRegressionTests {
    private func makeRepository() -> ConfigRepository {
        ConfigRepository(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test(arguments: [-1, 0]) func legacyImportKeepsRecovery(version: Int) throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        try repository.update(.setPointerSpeed(mouse: "*", 13))
        let original = try repository.loadSnapshot()
        let legacy = Data("""
        {"version":\(version),"mice":{"*":{"pointer":{"speed":7}}}}
        """.utf8)
        let imported = try ConfigRepository.importConfig(from: legacy)
        let replacement = try repository.commit(.replace(imported, kind: .importSettings, expected: original)).snapshot
        let first = try repository.commit(.edit(.setPaused(true))).snapshot
        let second = try repository.commit(.edit(.setPointerSpeed(mouse: "*", 11))).snapshot

        let reopened = ConfigRepository(directory: repository.directory)
        let loaded = try reopened.loadSnapshot()
        #expect(loaded.config.version == KineticConfig().version)
        #expect(loaded.history == second.history)
        #expect(loaded.history.checkpoint?.slot == replacement.history.checkpoint?.slot)
        let undo = try #require(loaded.history.undo)
        let undone = try reopened.commit(.restore(undo)).snapshot
        #expect(undone.config == first.config)
        let checkpoint = try #require(undone.history.checkpoint)
        let restored = try reopened.commit(.restore(checkpoint)).snapshot
        #expect(restored.config.mouseProfile(for: "*").pointer.speed == 13)
        #expect(restored.history.undo == nil && restored.history.checkpoint == nil)
    }

    @Test func legacySavedSettingsCanBeExportedAndUndone() throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let legacy = Data(#"{"version":0,"mice":{"*":{"pointer":{"speed":7}}}}"#.utf8)
        try legacy.write(to: file)
        let loaded = try repository.loadSnapshot()
        #expect(try Data(contentsOf: file) == legacy)
        #expect(loaded.config.version == KineticConfig().version)
        #expect(loaded.config.mouseProfile(for: "*").pointer.speed == 7)
        let exported = try ConfigRepository.exportData(loaded.config)
        let root = try #require(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        #expect(root["version"] as? Int == KineticConfig().version)
        #expect(root["_revision"] == nil && root["_recovery"] == nil)
        #expect(try ConfigRepository.importConfig(from: exported) == loaded.config)

        try repository.update(.setPointerSpeed(mouse: "*", 11))
        let reopened = ConfigRepository(directory: repository.directory)
        let undo = try #require(reopened.loadSnapshot().history.undo)
        #expect(try reopened.commit(.restore(undo)).snapshot.config == loaded.config)
    }

    @Test(arguments: [false, true]) func staleActionLeavesDamagedSettingsAndBackup(restore: Bool) throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let backup = repository.directory.appendingPathComponent("config.corrupt.json")
        let beforeFirstEdit = try repository.loadSnapshot()
        let edited = try repository.commit(.edit(.setPaused(true))).snapshot
        let action = try #require(edited.history.undo)
        let change: ConfigChange = restore ? .restore(action) : .replace(KineticConfig(), kind: .reset, expected: beforeFirstEdit)
        let damaged = Data("{".utf8)
        let previousBackup = Data("previous backup".utf8)
        try damaged.write(to: file)
        try previousBackup.write(to: backup)

        #expect(throws: RecoveryError.stale) { try repository.commit(change) }
        let bytesAfterRejection = try? Data(contentsOf: file)
        let backupAfterRejection = try Data(contentsOf: backup)
        #expect(bytesAfterRejection == damaged)
        #expect(backupAfterRejection == previousBackup)

        #expect(throws: DecodingError.self) { try repository.loadSnapshot(quarantineCorruption: false) }
        #expect(try Data(contentsOf: file) == damaged)
        #expect(try Data(contentsOf: backup) == previousBackup)

        #expect(try repository.update(.setPaused(true)).paused)
        #expect(try Data(contentsOf: backup) == damaged)
    }

    @Test(arguments: ["null", "true", "\"0\"", "0.5", "99"])
    func savedVersionIsValidated(version: String) throws {
        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        let file = repository.directory.appendingPathComponent("config.json")
        let unsupported = Data("""
        {"version":\(version),"mice":{}}
        """.utf8)
        try unsupported.write(to: file)
        #expect(throws: ConfigImportError.self) { try repository.loadSnapshot() }
        #expect(throws: ConfigImportError.self) { try repository.update(.setPaused(true)) }
        #expect(try Data(contentsOf: file) == unsupported)
    }
}
