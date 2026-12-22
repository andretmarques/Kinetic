import Foundation
import KineticDomain
import os

/// Runs Shortcuts.app shortcuts one at a time, so a stuck one can't pile up threads and processes.
final class ShortcutRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "kinetic.shortcuts", qos: .userInitiated)
    private let executable: URL
    private let timeout: TimeInterval

    init(executable: URL = URL(fileURLWithPath: "/usr/bin/shortcuts"), timeout: TimeInterval = .init(ActionFailure.shortcutDeadlineSeconds)) {
        self.executable = executable
        self.timeout = timeout
    }

    func run(_ name: String, completion: @escaping @MainActor @Sendable (ActionOutcome) -> Void) {
        queue.async { [executable, timeout] in
            let process = Process()
            process.executableURL = executable
            process.arguments = ["run", name]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async { completion(.failed(.shortcutLaunchFailed)) }
                return
            }

            let timedOut = OSAllocatedUnfairLock(initialState: false)
            let terminator = DispatchWorkItem {
                timedOut.withLock { expired in
                    guard process.isRunning else { return }
                    expired = true
                    DispatchQueue.main.async { completion(.failed(.shortcutTimedOut)) }
                    process.terminate()
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: terminator)
            process.waitUntilExit()
            terminator.cancel()

            guard !timedOut.withLock({ $0 }) else { return }
            let outcome: ActionOutcome
            if process.terminationReason == .exit && process.terminationStatus == 0 {
                outcome = .sent
            } else {
                outcome = .failed(.shortcutFailed)
            }
            DispatchQueue.main.async { completion(outcome) }
        }
    }
}
