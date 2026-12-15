import Foundation

/// Runs Shortcuts.app shortcuts one at a time, so a stuck one can't pile up threads and processes.
final class ShortcutRunner: @unchecked Sendable {
    private static let timeout: TimeInterval = 60

    private let queue = DispatchQueue(label: "kinetic.shortcuts", qos: .userInitiated)

    func run(_ name: String, onFailure: @escaping @Sendable (String) -> Void) {
        queue.async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", name]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else {
                onFailure("Kinetic couldn't start Shortcuts. Open the Shortcuts app and try again.")
                return
            }

            let terminator = DispatchWorkItem {
                if process.isRunning {
                    process.terminate()
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.timeout, execute: terminator)
            process.waitUntilExit()
            terminator.cancel()

            if process.terminationStatus != 0 {
                onFailure("The shortcut didn't complete. Check that it still exists and runs in Shortcuts.")
            }
        }
    }
}
