import Foundation

/// Opens apps through `/usr/bin/open`, which needs no AppKit. Failing beeps, like any other action.
enum SystemOpener {
    static func open(bundleIdentifier: String, onFailure: @escaping @Sendable () -> Void) {
        run(["-b", bundleIdentifier], onFailure: onFailure)
    }

    static func open(path: String, onFailure: (@Sendable () -> Void)? = nil) {
        run([path], onFailure: onFailure ?? { beep() })
    }

    static func open(url: URL, withApplicationAt path: String) {
        run(["-a", path, url.absoluteString], onFailure: { open(path: path) })
    }

    private static func run(_ arguments: [String], onFailure: @escaping @Sendable () -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { finished in
            if finished.terminationStatus != 0 {
                onFailure()
            }
        }
        do {
            try process.run()
        } catch {
            onFailure()
        }
    }

    private static func beep() {
        DispatchQueue.main.async { SystemBeep.play() }
    }
}
