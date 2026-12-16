import Foundation

/// Opens apps through `/usr/bin/open`, which needs no AppKit.
enum SystemOpener {
    typealias Completion = @MainActor @Sendable (Bool) -> Void
    private static let toolURL = URL(fileURLWithPath: "/usr/bin/open")

    static func open(bundleIdentifier: String, executable: URL = Self.toolURL, completion: @escaping Completion) {
        run(["-b", bundleIdentifier], executable: executable, completion: completion)
    }

    static func open(path: String, executable: URL = Self.toolURL, completion: @escaping Completion) {
        run([path], executable: executable, completion: completion)
    }

    static func open(
        path: String,
        executable: URL = Self.toolURL,
        beep: @escaping @MainActor @Sendable () -> Void = { SystemBeep.play() },
        onSuccess: (@MainActor @Sendable () -> Void)? = nil
    ) {
        run([path], executable: executable) { opened in
            if opened {
                onSuccess?()
            } else {
                beep()
            }
        }
    }

    private static func run(_ arguments: [String], executable: URL, completion: @escaping Completion) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { finished in
            let opened = finished.terminationReason == .exit && finished.terminationStatus == 0
            DispatchQueue.main.async { completion(opened) }
        }
        do {
            try process.run()
        } catch {
            DispatchQueue.main.async { completion(false) }
        }
    }
}
