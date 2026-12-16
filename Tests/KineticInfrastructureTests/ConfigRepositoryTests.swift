import Darwin
import Foundation
import KineticDomain
import Testing
@testable import KineticInfrastructure

@Suite struct ConfigRepositoryTests {
    private func makeRepository() -> ConfigRepository {
        ConfigRepository(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test func missingFileLoadsDefaults() {
        #expect(makeRepository().loadConfig() == KineticConfig())
    }

    @Test func updatesPersist() throws {
        let repository = makeRepository()
        try repository.update(.setPaused(true))
        #expect(repository.loadConfig().paused)
    }

    @Test func twoWritersDoNotOverwriteEachOther() throws {
        let settingsApp = makeRepository()
        let agent = ConfigRepository(directory: settingsApp.directory)
        try settingsApp.update(.setPaused(true))
        try agent.update(.setFKeyMode(.standard))
        let config = settingsApp.loadConfig()
        #expect(config.paused)
        #expect(config.keyboard.fKeyMode == .standard)
    }

    @Test(arguments: [true, false]) @MainActor func menuCommitWins(nestedLoad: Bool) throws {
        let settings = makeRepository()
        let agent = ConfigRepository(directory: settings.directory)
        let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "A", isApple: false, isBuiltIn: false)
        try agent.update(.setReverseVertical(mouse: mouse.key, true))
        try agent.update(.setButtonAction(mouse: mouse.key, button: 3, .mute))
        try agent.update(.setButtonAction(mouse: "*", button: 3, .missionControl))
        let store = Store<AgentReducer>(initialState: AgentState(config: agent.loadConfig()))
        store.send(.devicesChanged([mouse]))
        store.send(.statusObserved(accessibility: true, inputMonitoring: true, tapActive: true, fnLocked: false, secureInputOn: false))

        var applied: [(KineticConfig, InputRules)] = []
        var published: AgentStatus?
        var rendered: MenuBarModel?
        store.effectHandler = { effect in
            switch effect {
            case let .persist(edit):
                do {
                    try settings.update(.setDeviceHidden(key: mouse.key, true))
                    let committed = try agent.update(edit)
                    if nestedLoad { store.send(.configLoaded(committed)) }
                } catch {
                    Issue.record(error)
                }
            case .finishMenu:
                store.send(.menuFinished(agent.loadConfig()))
            case let .publish(status):
                published = status
            case .renderMenu:
                rendered = MenuBarModel(state: store.state)
            case let .applySettings(config, _, rules, _):
                applied.append((config, rules))
            default: break
            }
        }
        store.send(.menu(.setPointerSpeed(4)))

        let disk = agent.loadConfig()
        let (lastConfig, lastRules) = try #require(applied.last)
        #expect(lastRules == InputRules(config: disk, devices: [mouse]))
        #expect(lastConfig == disk)
        #expect(!lastRules.reverseVertical)
        #expect(lastRules.buttonActions[3] == .missionControl)
        #expect(published?.profile == .noMouse)
        #expect(store.state.publishedStatus == published)
        #expect(rendered?.profile == .noMouse)
        #expect(disk.hiddenDevices.contains(mouse.key))
        #expect(disk.mice[mouse.key]?.pointer.speed == 4)
    }

    @Test @MainActor func menuFinishAppliesDiskAfterEveryWrite() throws {
        for failedWrites: Set<Int> in [[], [1, 2, 3], [2]] {
            let repository = makeRepository()
            let mice = (1...2).map {
                DeviceInfo(kind: .mouse, vendorID: $0, productID: 1, name: "Mouse", isApple: false, isBuiltIn: false)
            }
            for mouse in mice {
                try repository.update(.setPointerSpeed(mouse: mouse.key, 8))
            }
            let store = Store<AgentReducer>(initialState: AgentState(config: repository.loadConfig()))
            store.send(.devicesChanged(mice))
            var operations: [String] = []
            store.effectHandler = { effect in
                switch effect {
                case let .persist(edit):
                    operations.append("persist")
                    if !failedWrites.contains(operations.count), (try? repository.update(edit)) == nil {
                        Issue.record("Could not save menu edit")
                    }
                case .finishMenu:
                    operations.append("finish")
                    store.send(.menuFinished(repository.loadConfig()))
                case let .applySettings(config, _, rules, _):
                    operations.append("apply")
                    #expect(config == repository.loadConfig())
                    #expect(rules == InputRules(config: config, devices: mice))
                case .renderMenu:
                    operations.append("render")
                case .publish:
                    Issue.record("Pointer speed changed the published status")
                default: break
                }
            }
            store.send(.menu(.setPointerSpeed(4)))
            #expect(operations == ["persist", "persist", "persist", "finish", "apply", "render"])
            for (index, mouse) in mice.enumerated() {
                #expect(store.state.config.mice[mouse.key]?.pointer.speed == (failedWrites.contains(index + 2) ? 8 : 4))
            }
            #expect(store.state.config.mice["*"]?.pointer.speed == (failedWrites.contains(1) ? 10 : 4))
        }
    }

    @Test func profileCompatibility() throws {
        let repository = makeRepository()
        let legacy = #"{"eventTapActive":true,"accessibilityGranted":true,"inputMonitoringGranted":true,"devices":[],"fnLocked":false,"secureInputOn":false}"#
        let file = repository.directory.appendingPathComponent("status.json")
        #expect(repository.loadStatus() == AgentStatus())
        try Data(legacy.utf8).write(to: file)
        #expect(repository.loadStatus().eventTapActive)
        #expect(repository.loadStatus().profile == nil)
        for profile in [MouseProfileUse.device(key: "mouse:1:2", name: "M"), .shared, .multiple, .noMouse, .paused, .unavailable] {
            var status = AgentStatus(eventTapActive: true)
            status.profile = profile
            try repository.saveStatus(status)
            #expect(repository.loadStatus() == status)
            status.writerPID = 42
            status.writer = UUID()
            status.requestID = UUID()
            try repository.saveStatus(status)
            #expect(repository.loadStatus() == status)
        }
        try Data("{".utf8).write(to: file)
        #expect(repository.loadStatus() == AgentStatus())
    }

    private func stampedStatus() -> AgentStatus {
        var status = AgentStatus(eventTapActive: true, devices: [
            DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "A", isApple: false, isBuiltIn: false),
        ])
        status.profile = .shared
        status.requestID = UUID()
        status.writer = UUID()
        status.writerPID = 42
        return status
    }

    @Test(arguments: [false, true]) func retirementRequiresCommittedIcon(target: Bool) throws {
        let agent = makeRepository()
        defer { try? FileManager.default.removeItem(at: agent.directory) }
        let settings = ConfigRepository(directory: agent.directory)
        let file = agent.directory.appendingPathComponent("status.json")
        let config = agent.directory.appendingPathComponent("config.json")
        let bundle = agent.directory.appendingPathComponent("Kinetic.app")
        let live = stampedStatus()
        let writer = try #require(live.writer)
        let click = try agent.beginProfile(for: bundle, writer: writer, now: 1)
        try #require(try agent.markReady(click, now: 1))
        let ready = try #require(settings.readyProfile(for: bundle, now: 1))
        try agent.saveStatus(live)
        let proof = try Data(contentsOf: file)
        var snapshot = AgentStatus(eventTapActive: true, devices: live.devices, fnLocked: true)
        snapshot.profile = .shared

        try settings.update(.setShowMenuBarIcon(target))
        try settings.update(.setShowMenuBarIcon(!target))
        #expect(try !agent.retireStatus(snapshot, forMenuBarIcon: target))
        #expect(try Data(contentsOf: file) == proof)
        #expect(settings.readyProfile(for: bundle, now: 1) == ready)

        try settings.update(.setShowMenuBarIcon(target))
        try settings.update(.setPointerSpeed(mouse: "*", 4))
        let saved = try Data(contentsOf: config)
        var invalid = snapshot
        invalid.writer = writer
        #expect(try !agent.retireStatus(invalid, forMenuBarIcon: target))
        invalid.writer = nil
        invalid.writerPID = 42
        #expect(try !agent.retireStatus(invalid, forMenuBarIcon: target))
        invalid.writerPID = nil
        invalid.requestID = live.requestID
        #expect(try !agent.retireStatus(invalid, forMenuBarIcon: target))
        #expect(try Data(contentsOf: file) == proof)

        #expect(try agent.retireStatus(snapshot, forMenuBarIcon: target))
        #expect(settings.loadStatus() == snapshot)
        #expect(try Data(contentsOf: config) == saved)
        #expect(settings.readyProfile(for: bundle, now: 1) == ready)
        try settings.update(.setShowMenuBarIcon(!target))
        #expect(agent.loadConfig().showMenuBarIcon == !target)
        #expect(settings.loadStatus() == snapshot)
        try agent.saveStatus(live)
        #expect(settings.loadStatus() == live)
    }

    @Test func retirementReadsSavedIcon() throws {
        let agent = makeRepository()
        let settings = ConfigRepository(directory: agent.directory)
        let files = FileManager.default
        defer { try? files.removeItem(at: agent.directory) }
        let config = agent.directory.appendingPathComponent("config.json")
        let backup = agent.directory.appendingPathComponent("config.corrupt.json")
        let live = stampedStatus()
        let snapshot = AgentStatus(eventTapActive: true)
        let defaultIcon = KineticConfig().showMenuBarIcon
        func check(_ target: Bool) throws {
            try agent.saveStatus(live)
            #expect(try !agent.retireStatus(snapshot, forMenuBarIcon: !target))
            #expect(settings.loadStatus() == live)
            #expect(try agent.retireStatus(snapshot, forMenuBarIcon: target))
            #expect(settings.loadStatus() == snapshot)
        }

        try check(defaultIcon)
        #expect(!files.fileExists(atPath: config.path))
        let legacy = Data(#"{"showMenuBarIcon":false}"#.utf8)
        try legacy.write(to: config)
        try check(false)
        #expect(try Data(contentsOf: config) == legacy)
        let omitted = Data("{}".utf8)
        try omitted.write(to: config)
        try check(defaultIcon)
        #expect(try Data(contentsOf: config) == omitted)

        let malformed = Data("{".utf8)
        try malformed.write(to: config)
        try agent.saveStatus(live)
        #expect(throws: DecodingError.self) { try agent.retireStatus(snapshot, forMenuBarIcon: true) }
        #expect(settings.loadStatus() == live)
        #expect(try Data(contentsOf: config) == malformed)
        try files.moveItem(at: config, to: backup)
        #expect(try !agent.retireStatus(snapshot, forMenuBarIcon: defaultIcon))
        #expect(settings.loadStatus() == live)
        #expect(!files.fileExists(atPath: config.path))
        try files.createDirectory(at: config, withIntermediateDirectories: false)
        #expect(throws: CocoaError.self) { try agent.retireStatus(snapshot, forMenuBarIcon: true) }
        #expect(settings.loadStatus() == live)
        #expect(try files.contentsOfDirectory(atPath: config.path).isEmpty)
        #expect(try Data(contentsOf: backup) == malformed)
    }

    @Test func retirementFailurePreservesProof() throws {
        let agent = makeRepository()
        let settings = ConfigRepository(directory: agent.directory)
        let files = FileManager.default
        defer { try? files.removeItem(at: agent.directory) }
        let status = agent.directory.appendingPathComponent("status.json")
        let lock = agent.directory.appendingPathComponent(".config.lock")
        let saved = agent.directory.appendingPathComponent("saved-fixture")
        let snapshot = AgentStatus(eventTapActive: true)
        try settings.update(.setShowMenuBarIcon(false))
        try agent.saveStatus(stampedStatus())
        let proof = try Data(contentsOf: status)
        for obstruction in [lock, status] {
            try files.moveItem(at: obstruction, to: saved)
            try files.createDirectory(at: obstruction, withIntermediateDirectories: false)
            #expect(throws: CocoaError.self) { try agent.retireStatus(snapshot, forMenuBarIcon: false) }
            try files.removeItem(at: obstruction)
            try files.moveItem(at: saved, to: obstruction)
            #expect(try Data(contentsOf: status) == proof)
            #expect(try !files.contentsOfDirectory(atPath: agent.directory.path).contains { $0.hasPrefix(".kinetic.") })
        }
        #expect(try agent.retireStatus(snapshot, forMenuBarIcon: false))
        #expect(settings.loadStatus() == snapshot)
    }

    @Test func profileHandoff() async throws {
        let agent = makeRepository()
        let settings = ConfigRepository(directory: agent.directory, profileAgentPIDs: { [42] })
        let bundle = agent.directory.appendingPathComponent("Kinetic.app")
        let writer = UUID()
        let nonce = UUID()
        try ConfigRepository.exportData(KineticConfig()).write(to: agent.directory.appendingPathComponent("config.json"))
        var status = AgentStatus(eventTapActive: true, devices: [
            DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "A", isApple: false, isBuiltIn: false),
        ])
        status.profile = .shared
        status.writer = writer
        status.writerPID = 42
        status.requestID = nonce
        try agent.saveStatus(status)

        let first = try agent.beginProfile(for: bundle, writer: writer, now: 10)
        #expect(settings.readyProfile(for: bundle, now: 11) == nil)
        #expect(try settings.takeProfile(first, for: bundle, nonce: nonce, deadline: 13, now: 11) == nil)
        #expect(try !agent.markReady(first, now: 9))
        #expect(try !agent.markReady(first, now: 15))
        #expect(try agent.markReady(first, now: 11))
        let ready = try #require(settings.readyProfile(for: bundle, now: 14.99))
        let slot = agent.directory.appendingPathComponent(".profile-open.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: slot.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
        let alias = agent.directory.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: bundle)
        #expect(settings.readyProfile(for: alias, now: 11) == ready)
        #expect(settings.readyProfile(for: bundle, now: 9) == nil)
        #expect(settings.readyProfile(for: bundle, now: 15) == nil)
        #expect(settings.readyProfile(for: agent.directory, now: 11) == nil)
        #expect(try settings.takeProfile(ready, for: agent.directory, nonce: nonce, deadline: 13, now: 11) == nil)
        #expect(try settings.takeProfile(ready, for: bundle, nonce: nonce, deadline: 13, now: 13) == nil)
        var samples = [12.0, 15.0].makeIterator()
        func sampleUptime() -> TimeInterval { samples.next() ?? 15 }
        #expect(try settings.takeProfile(ready, for: bundle, nonce: nonce, deadline: 16, now: sampleUptime()) == nil)

        let cancelled = try agent.beginProfile(for: bundle, writer: writer, now: 11)
        try settings.discardProfile(for: bundle, through: 11)
        #expect(try !agent.markReady(cancelled, now: 12))

        // Give the replacement the same fields so the ID alone distinguishes the two.
        let replacement = try agent.beginProfile(for: bundle, writer: writer, now: 10)
        #expect(try !agent.markReady(first, now: 12))
        #expect(try agent.markReady(replacement, now: 12))
        try agent.revokeProfile(writer: writer, id: first.id)
        try settings.discardProfile(for: bundle, through: 9)
        #expect(try settings.takeProfile(ready, for: bundle, nonce: nonce, deadline: 13, now: 12) == nil)
        let next = try #require(settings.readyProfile(for: bundle, now: 12))
        #expect(next.id == replacement.id)

        async let left = settings.takeProfile(next, for: bundle, nonce: nonce, deadline: 13, now: 12) != nil
        async let right = settings.takeProfile(next, for: bundle, nonce: nonce, deadline: 13, now: 12) != nil
        let results = try await (left, right)
        #expect(results.0 != results.1)
        #expect(try settings.takeProfile(next, for: bundle, nonce: nonce, deadline: 13, now: 12) == nil)

        let queued = try agent.beginProfile(for: bundle, writer: writer, now: 12)
        #expect(try agent.markReady(queued, now: 12))
        let queuedReady = try #require(settings.readyProfile(for: bundle, now: 12))
        try agent.revokeProfile(writer: writer, id: nil)
        #expect(try settings.takeProfile(queuedReady, for: bundle, nonce: nonce, deadline: 13, now: 12) == nil)

        try Data("{".utf8).write(to: slot)
        #expect(settings.readyProfile(for: bundle, now: 12) == nil)

        let obstructed = try agent.beginProfile(for: bundle, writer: writer, now: 12)
        #expect(try agent.markReady(obstructed, now: 12))
        let readyToRemove = try #require(settings.readyProfile(for: bundle, now: 12))
        var lockSamples = 0
        func obstructRemove() -> TimeInterval {
            lockSamples += 1
            if lockSamples == 2 {
                do {
                    try FileManager.default.removeItem(at: slot)
                    try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: false)
                } catch {
                    Issue.record(error)
                }
            }
            return 12
        }
        #expect(throws: (any Error).self) {
            try settings.takeProfile(readyToRemove, for: bundle, nonce: nonce, deadline: 13, now: obstructRemove())
        }
    }

    @Test(arguments: [false, true]) func profileTakeUsesFreshDefaults(fromMenu: Bool) throws {
        let agent = makeRepository()
        let settings = ConfigRepository(directory: agent.directory, profileAgentPIDs: { [42] })
        let bundle = agent.directory.appendingPathComponent("Kinetic.app")
        let writer = UUID()
        let nonce = UUID()
        #expect(settings.loadConfig() == KineticConfig())
        let request: ProfileOpen?
        if fromMenu {
            let click = try agent.beginProfile(for: bundle, writer: writer, now: 1)
            #expect(try agent.markReady(click, now: 1))
            let ready = try #require(settings.readyProfile(for: bundle, now: 1))
            request = ready
        } else {
            request = nil
        }

        var status = AgentStatus(eventTapActive: true, devices: [
            DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "A", isApple: false, isBuiltIn: false),
        ])
        status.profile = .shared
        status.writer = writer
        status.writerPID = 42
        status.requestID = UUID()
        try agent.saveStatus(status)
        #expect(try settings.takeProfile(request, for: bundle, nonce: nonce, deadline: 2, now: 1) == nil)

        status.requestID = nonce
        status.profile = .multiple
        try agent.saveStatus(status)
        #expect(try settings.takeProfile(request, for: bundle, nonce: nonce, deadline: 2, now: 1) == nil)

        status.profile = .shared
        try agent.saveStatus(status)
        let (config, confirmed) = try #require(try settings.takeProfile(request, for: bundle, nonce: nonce, deadline: 2, now: 1))
        #expect(config == KineticConfig())
        #expect(confirmed == status)
        #expect(confirmed.confirmedProfile(config: config).key == "*")
        if let request {
            #expect(try settings.takeProfile(request, for: bundle, nonce: nonce, deadline: 2, now: 1) == nil)
        }
        #expect(!FileManager.default.fileExists(atPath: settings.directory.appendingPathComponent("config.json").path))
    }

    @Test(arguments: [false, true]) func legacySavedConfigAuthorizesProfileNavigation(fromMenu: Bool) throws {
        let agent = makeRepository()
        let settings = ConfigRepository(directory: agent.directory, profileAgentPIDs: { [42] })
        let bundle = agent.directory.appendingPathComponent("Kinetic.app")
        let configURL = agent.directory.appendingPathComponent("config.json")
        let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "A", isApple: false, isBuiltIn: false)
        let writer = UUID()
        let nonce = UUID()
        let request: ProfileOpen?
        if fromMenu {
            let click = try agent.beginProfile(for: bundle, writer: writer, now: 1)
            #expect(try agent.markReady(click, now: 1))
            let ready = try #require(settings.readyProfile(for: bundle, now: 1))
            request = ready
        } else {
            request = nil
        }

        var status = AgentStatus(eventTapActive: true, devices: [mouse])
        status.profile = .shared
        status.writer = writer
        status.writerPID = 42
        status.requestID = nonce
        try agent.saveStatus(status)
        try Data(#"{"onboardingDone":true,"mice":{"*":{}}}"#.utf8).write(to: configURL)
        var saved = KineticConfig()
        saved.onboardingDone = true
        #expect(agent.loadConfig() == saved)
        let (config, confirmed) = try #require(try settings.takeProfile(request, for: bundle, nonce: nonce, deadline: 2, now: 1))
        #expect(config == saved)
        #expect(confirmed.confirmedProfile(config: config).key == KineticConfig.allMiceKey)
        #expect(settings.readyProfile(for: bundle, now: 1) == nil)
    }

    @Test func quarantinedConfigCannotAuthorizeProfileNavigation() throws {
        let agent = makeRepository()
        let settings = ConfigRepository(directory: agent.directory, profileAgentPIDs: { [42] })
        let bundle = agent.directory.appendingPathComponent("Kinetic.app")
        let configURL = agent.directory.appendingPathComponent("config.json")
        let backupURL = agent.directory.appendingPathComponent("config.corrupt.json")
        let mouse = DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "A", isApple: false, isBuiltIn: false)
        let writer = UUID()
        let nonce = UUID()
        var saved = KineticConfig()
        saved.mice[mouse.key] = saved.mice["*"]
        try ConfigRepository.exportData(saved).write(to: configURL)

        var status = AgentStatus(eventTapActive: true, devices: [mouse])
        status.profile = saved.mouseProfileUse(devices: [mouse])
        #expect(status.profile == .device(key: mouse.key, name: mouse.name))
        status.writer = writer
        status.writerPID = 42
        try agent.saveStatus(status)
        let click = try agent.beginProfile(for: bundle, writer: writer, now: 1)
        #expect(try agent.markReady(click, now: 1))
        let ready = try #require(settings.readyProfile(for: bundle, now: 1))

        let malformed = Data("{".utf8)
        try malformed.write(to: configURL)
        #expect(agent.loadConfig() == KineticConfig())
        #expect(settings.loadConfig() == KineticConfig())
        #expect(try Data(contentsOf: backupURL) == malformed)
        #expect(!FileManager.default.fileExists(atPath: configURL.path))
        status.profile = .shared
        status.requestID = nonce
        try agent.saveStatus(status)
        for request in [nil, ready] {
            #expect(try settings.takeProfile(request, for: bundle, nonce: nonce, deadline: 3, now: 2) == nil)
        }

        try ConfigRepository.exportData(saved).write(to: configURL)
        status.profile = .device(key: mouse.key, name: mouse.name)
        try agent.saveStatus(status)
        let freshClick = try agent.beginProfile(for: bundle, writer: writer, now: 2)
        #expect(try agent.markReady(freshClick, now: 2))
        let freshReady = try #require(settings.readyProfile(for: bundle, now: 2))
        for request in [nil, freshReady] {
            let (config, confirmed) = try #require(try settings.takeProfile(request, for: bundle, nonce: nonce, deadline: 3, now: 2))
            #expect(config == saved)
            #expect(confirmed.confirmedProfile(config: config).key == mouse.key)
        }
        #expect(try Data(contentsOf: backupURL) == malformed)
    }

    @Test func profileWriterIgnoresAnotherUsersAgent() {
        let localAgent: pid_t = 42
        let foreignAgent: pid_t = 43
        let localOther: pid_t = 44
        let foreignUID = getuid() == 0 ? 1 : 0
        let name = KineticIdentifiers.agentExecutable
        let pids = RunningProcesses.identifiersForCurrentUser(named: name, listPIDs: { type, uid, buffer, bytes in
            let candidates: [(pid_t, uid_t)] = [
                (localAgent, getuid()), (foreignAgent, uid_t(foreignUID)), (localOther, getuid()),
            ]
            let matches = candidates.filter { type != UInt32(PROC_UID_ONLY) || $0.1 == uid }
            let size = Int32(matches.count * MemoryLayout<pid_t>.stride)
            if let buffer {
                guard bytes >= size else { return 0 }
                let output = buffer.assumingMemoryBound(to: pid_t.self)
                for (index, candidate) in matches.enumerated() {
                    output[index] = candidate.0
                }
            }
            return size
        }, processName: { $0 == localOther ? "Other" : name })
        #expect(pids == [localAgent])

        let agent = makeRepository()
        let settings = ConfigRepository(directory: agent.directory, profileAgentPIDs: { pids })
        var status = AgentStatus()
        status.writer = UUID()
        status.writerPID = localAgent
        #expect(settings.hasLiveProfileWriter(status))
        status.writerPID = foreignAgent
        #expect(!settings.hasLiveProfileWriter(status))
    }

    @Test func writerProof() throws {
        let agent = makeRepository()
        let settings = ConfigRepository(directory: agent.directory, profileAgentPIDs: { [42] })
        let bundle = agent.directory.appendingPathComponent("Kinetic.app")
        let writer = UUID()
        let nonce = UUID()
        let click = try agent.beginProfile(for: bundle, writer: writer, now: 1)
        #expect(try agent.markReady(click, now: 1))
        let ready = try #require(settings.readyProfile(for: bundle, now: 1))
        try ConfigRepository.exportData(KineticConfig()).write(to: agent.directory.appendingPathComponent("config.json"))
        var status = AgentStatus(eventTapActive: true, devices: [
            DeviceInfo(kind: .mouse, vendorID: 1, productID: 2, name: "A", isApple: false, isBuiltIn: false),
        ])
        status.profile = .shared
        try agent.saveStatus(status)
        #expect(try settings.takeProfile(ready, for: bundle, nonce: nonce, deadline: 2, now: 1) == nil)

        status.writerPID = 42
        status.writer = UUID()
        status.requestID = nonce
        try agent.saveStatus(status)
        #expect(try settings.takeProfile(ready, for: bundle, nonce: nonce, deadline: 2, now: 1) == nil)

        status.writer = writer
        try agent.saveStatus(status)
        #expect(agent.loadStatus().requestID == nonce)
        status.fnLocked = true
        try agent.saveStatus(status)
        #expect(agent.loadStatus().requestID == nonce)
        #expect(try settings.takeProfile(ready, for: bundle, nonce: UUID(), deadline: 2, now: 1) == nil)
        for pids: [Int32] in [[], [43], [42, 43]] {
            let other = ConfigRepository(directory: agent.directory, profileAgentPIDs: { pids })
            #expect(try other.takeProfile(ready, for: bundle, nonce: nonce, deadline: 2, now: 1) == nil)
        }

        status.devices.append(DeviceInfo(kind: .mouse, vendorID: 2, productID: 3, name: "B", isApple: false, isBuiltIn: false))
        try agent.saveStatus(status)
        #expect(try settings.takeProfile(ready, for: bundle, nonce: nonce, deadline: 2, now: 1) == nil)
        status.profile = .multiple
        try agent.saveStatus(status)
        let configURL = agent.directory.appendingPathComponent("config.json")
        try Data("{}".utf8).write(to: configURL)
        #expect(throws: (any Error).self) {
            try settings.takeProfile(ready, for: bundle, nonce: nonce, deadline: 2, now: 1)
        }
        #expect(throws: ConfigImportError.self) {
            try settings.takeProfile(nil, for: bundle, nonce: nonce, deadline: 2, now: 1)
        }
        for invalid in ["[]", #"{"mice":[]}"#, #"{"mice":{},"version":null}"#,
                        #"{"mice":{},"version":true}"#, #"{"mice":{},"version":"1"}"#,
                        #"{"mice":{},"version":1.5}"#, #"{"mice":{},"version":0}"#,
                        #"{"mice":{},"version":99}"#] {
            try Data(invalid.utf8).write(to: configURL)
            for request in [nil, ready] {
                #expect(throws: (any Error).self) {
                    try settings.takeProfile(request, for: bundle, nonce: nonce, deadline: 2, now: 1)
                }
            }
        }
        try FileManager.default.removeItem(at: configURL)
        try FileManager.default.createDirectory(at: configURL, withIntermediateDirectories: false)
        for request in [nil, ready] {
            #expect(throws: CocoaError.self) {
                try settings.takeProfile(request, for: bundle, nonce: nonce, deadline: 2, now: 1)
            }
        }
        try FileManager.default.removeItem(at: configURL)
        var saved = KineticConfig()
        saved.mice["*"]?.pointer.speed = 4
        try ConfigRepository.exportData(saved).write(to: configURL)
        let editor = try #require(try settings.takeProfile(nil, for: bundle, nonce: nonce, deadline: 2, now: 1))
        #expect(editor.0 == saved)
        #expect(editor.1 == status)
        let menu = try #require(try settings.takeProfile(ready, for: bundle, nonce: nonce, deadline: 2, now: 1))
        #expect(menu.0 == saved)
    }

    @Test func profileLockFailure() throws {
        let repository = makeRepository()
        let bundle = repository.directory.appendingPathComponent("Kinetic.app")
        let writer = UUID()
        let lock = repository.directory.appendingPathComponent(".config.lock")
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try repository.beginProfile(for: bundle, writer: writer, now: 1) }
        #expect(throws: (any Error).self) { try repository.saveStatus(AgentStatus(eventTapActive: true)) }
        #expect(repository.readyProfile(for: bundle, now: 1) == nil)
        #expect(repository.loadStatus() == AgentStatus())
    }

    @Test func failedReadyWriteLeavesNoTemporaryFileOrShortcut() throws {
        let agent = makeRepository()
        let bundle = agent.directory.appendingPathComponent("Kinetic.app")
        let slot = agent.directory.appendingPathComponent(".profile-open.json")
        let click = try agent.beginProfile(for: bundle, writer: UUID(), now: 1)
        func obstructRename() -> TimeInterval {
            do {
                try FileManager.default.moveItem(at: slot, to: agent.directory.appendingPathComponent("saved-fixture"))
                try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: false)
            } catch {
                Issue.record(error)
            }
            return 1
        }
        #expect(throws: (any Error).self) { try agent.markReady(click, now: obstructRename()) }
        #expect(try !FileManager.default.contentsOfDirectory(atPath: agent.directory.path).contains { $0.hasPrefix(".kinetic.") })
        #expect(agent.readyProfile(for: bundle, now: 1) == nil)
        #expect(throws: (any Error).self) { try agent.beginProfile(for: bundle, writer: click.writer, now: 1) }

        let statusPath = agent.directory.appendingPathComponent("status.json")
        try FileManager.default.createDirectory(at: statusPath, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try agent.saveStatus(AgentStatus(eventTapActive: true)) }
        #expect(agent.loadStatus() == AgentStatus())
    }

    @Test func concurrentEditsAreAllKept() async throws {
        let repository = makeRepository()
        let keys = (0..<200).map { "keyboard:\($0)" }
        await withTaskGroup(of: Void.self) { group in
            for key in keys {
                group.addTask {
                    try? repository.update(.setDeviceHidden(key: key, true))
                }
            }
        }
        #expect(repository.loadConfig().hiddenDevices == Set(keys))
    }

    @Test func unreadableConfigIsKeptAsABackup() throws {
        let repository = makeRepository()
        let configURL = repository.directory.appendingPathComponent("config.json")
        try Data("not json".utf8).write(to: configURL)
        #expect(repository.loadConfig() == KineticConfig())
        let backup = repository.directory.appendingPathComponent("config.corrupt.json")
        #expect(FileManager.default.fileExists(atPath: backup.path))
    }

    @Test func concurrentCorruptReadersKeepBackup() async throws {
        let agent = makeRepository()
        let settings = ConfigRepository(directory: agent.directory)
        let configURL = agent.directory.appendingPathComponent("config.json")
        let backupURL = agent.directory.appendingPathComponent("config.corrupt.json")
        let malformed = Data("{".utf8)
        try Data("older backup".utf8).write(to: backupURL)
        try malformed.write(to: configURL)

        await withTaskGroup(of: Void.self) { group in
            for reader in [agent, settings, agent, settings] {
                group.addTask { #expect(reader.loadConfig() == KineticConfig()) }
            }
        }
        #expect(settings.loadConfig() == KineticConfig())
        #expect(try Data(contentsOf: backupURL) == malformed)
        #expect(!FileManager.default.fileExists(atPath: configURL.path))
    }

    @Test func statusRoundTrips() throws {
        let repository = makeRepository()
        let status = AgentStatus(eventTapActive: true, fnLocked: true)
        try repository.saveStatus(status)
        #expect(repository.loadStatus() == status)
    }

    @Test func importRejectsThingsThatAreNotKineticSettings() {
        for invalid in ["{}", #"{"foo":1}"#, "not json", "[]", #"{"version":1}"#] {
            #expect(throws: (any Error).self) {
                try ConfigRepository.importConfig(from: Data(invalid.utf8))
            }
        }
    }

    @Test func importRejectsNewerVersions() {
        #expect(throws: ConfigImportError.self) {
            try ConfigRepository.importConfig(from: Data(#"{"version":99,"mice":{}}"#.utf8))
        }
    }

    @Test func everyActionSurvivesExportAndImport() throws {
        var config = KineticConfig()
        let actions = KineticAction.catalog + [
            .passThrough,
            .keyCombo(KeyCombo(keyCode: 1, modifiers: KeyCombo.command)),
            .openApp(bundleID: "a.b", name: "B"),
            .runShortcut(name: "S"),
        ]
        for (index, action) in actions.enumerated() {
            config.mice["*"]?.buttons[String(index + 2)] = action
        }
        config.hiddenDevices = ["keyboard:046d:c54d"]
        let restored = try ConfigRepository.importConfig(from: ConfigRepository.exportData(config))
        #expect(restored == config)
    }
}

extension ConfigRepositoryTests {
    @Test func statusCompatibility() throws {
        struct LegacyStatus: Decodable {
            let writer: UUID?
            let writerPID: Int32?
            let requestID: UUID?
            let profile: MouseProfileUse?
            let eventTapActive: Bool
        }

        let repository = makeRepository()
        defer { try? FileManager.default.removeItem(at: repository.directory) }
        try repository.update(.setFKeyMode(.standard))
        let configFile = repository.directory.appendingPathComponent("config.json")
        let configBytes = try Data(contentsOf: configFile)
        let statusFile = repository.directory.appendingPathComponent("status.json")

        let oldJSON = #"{"eventTapActive":true,"accessibilityGranted":true,"inputMonitoringGranted":true,"devices":[],"fnLocked":false,"secureInputOn":false}"#
        try Data(oldJSON.utf8).write(to: statusFile)
        var status = repository.loadStatus()
        #expect(status.eventTapActive && status.actionFailure == nil)

        status.writer = UUID()
        status.writerPID = 42
        status.requestID = UUID()
        status.profile = .noMouse
        status.actionFailure = .desktopDisabled(2)
        try repository.saveStatus(status)
        #expect(repository.loadStatus() == status)
        let oldReader = try JSONDecoder().decode(LegacyStatus.self, from: Data(contentsOf: statusFile))
        #expect(oldReader.writer == status.writer && oldReader.writerPID == 42)
        #expect(oldReader.requestID == status.requestID && oldReader.profile == .noMouse && oldReader.eventTapActive)

        status.requestID = UUID()
        try repository.saveStatus(status)
        #expect(repository.loadStatus() == status)
        status.actionFailure = nil
        try repository.saveStatus(status)
        #expect(repository.loadStatus() == status)
        #expect(try Data(contentsOf: configFile) == configBytes)
    }
}
