import Foundation
import KineticDomain
import Testing
@testable import KineticAgent

@MainActor
struct ProcessOutcomeTests {
    @Test(.timeLimit(.minutes(1))) func processOutcomes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let tool = directory.appendingPathComponent("tool")
        try """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 99
        printf '%s\\n' "$@" >> arguments
        case "$2" in
            "Exit zero") exit 0 ;;
            "Exit seven") exit 7 ;;
            "Signal") kill -TERM $$ ;;
            "Deadline") printf '%s\\n' "$$" > deadline-pid; exec /bin/sleep 10 ;;
            "Serial") test -s deadline-pid && ! kill -0 "$(cat deadline-pid)" 2>/dev/null && exit 0; exit 97 ;;
            "test.app") test "$1" = "-b" && exit 0; exit 98 ;;
        esac
        case "$1" in
            "/fixture/Settings") exit 0 ;;
            "/fixture/Settings failure") exit 7 ;;
        esac
        exit 98
        """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let missing = directory.appendingPathComponent("missing")

        var beeps = 0
        let runner = ActionRunner(
            shortcuts: ShortcutRunner(executable: tool),
            beep: { beeps += 1 },
            openBundle: { id, completion in
                SystemOpener.open(bundleIdentifier: id, executable: tool, completion: completion)
            }
        )
        let missingRunner = ActionRunner(
            shortcuts: ShortcutRunner(executable: missing),
            beep: { beeps += 1 },
            openBundle: { id, completion in
                SystemOpener.open(bundleIdentifier: id, executable: missing, completion: completion)
            }
        )

        var completions = 0
        for (target, action, expected) in [
            (runner, KineticAction.runShortcut(name: "Exit zero"), ActionOutcome.sent),
            (runner, .runShortcut(name: "Exit seven"), .failed(.shortcutFailed)),
            (runner, .runShortcut(name: "Signal"), .failed(.shortcutFailed)),
            (runner, .openApp(bundleID: "test.app", name: "Test"), .sent),
            (runner, .openApp(bundleID: "Exit seven", name: "Test"), .failed(.openFailed)),
            (runner, .openApp(bundleID: "Signal", name: "Test"), .failed(.openFailed)),
            (missingRunner, .openApp(bundleID: "test.app", name: "Test"), .failed(.openFailed)),
            (missingRunner, .runShortcut(name: "Never starts"), .failed(.shortcutLaunchFailed)),
        ] {
            beeps = 0
            var callbacks: [ActionOutcome] = []
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                target.run(action, at: nil) {
                    callbacks.append($0)
                    completions += 1
                    if callbacks.count == 1 { continuation.resume() }
                }
                #expect(callbacks.isEmpty)
            }
            #expect(callbacks == [expected])
            #expect(beeps == (expected == .sent ? 0 : 1))
        }

        beeps = 0
        var results: [ActionOutcome] = []
        let timedRunner = ActionRunner(
            shortcuts: ShortcutRunner(executable: tool, timeout: 2),
            beep: { beeps += 1 }
        )
        let deadline = ContinuousClock.now
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            timedRunner.run(.runShortcut(name: "Deadline"), at: nil) { results.append($0) }
            timedRunner.run(.runShortcut(name: "Serial"), at: nil) {
                results.append($0)
                continuation.resume()
            }
            #expect(results.isEmpty)
        }
        #expect(results == [.failed(.shortcutTimedOut), .sent])
        #expect(ContinuousClock.now - deadline >= .seconds(2))
        #expect(beeps == 1)
        try await Task.sleep(for: .milliseconds(600))
        #expect(results == [.failed(.shortcutTimedOut), .sent] && beeps == 1)
        #expect(completions == 8)

        var settingsOpened = 0
        var settingsBeeps = 0
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            SystemOpener.open(path: "/fixture/Settings", executable: tool, beep: { settingsBeeps += 1 }, onSuccess: {
                settingsOpened += 1
                continuation.resume()
            })
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            SystemOpener.open(path: "/fixture/Settings failure", executable: tool, beep: {
                settingsBeeps += 1
                continuation.resume()
            }, onSuccess: { settingsOpened += 1 })
        }
        #expect(settingsOpened == 1 && settingsBeeps == 1)

        let arguments = try String(contentsOf: directory.appendingPathComponent("arguments"), encoding: .utf8)
        #expect(arguments.split(separator: "\n").map(String.init) == [
            "run", "Exit zero", "run", "Exit seven", "run", "Signal", "-b", "test.app",
            "-b", "Exit seven", "-b", "Signal", "run", "Deadline", "run", "Serial",
            "/fixture/Settings", "/fixture/Settings failure",
        ])
    }
}

extension ProcessOutcomeTests {
    @Test(.timeLimit(.minutes(1))) func shortcutDeadlineBeforeExit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let tool = directory.appendingPathComponent("tool")
        let started = directory.appendingPathComponent("started")
        let exited = directory.appendingPathComponent("exited")
        try """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 99
        case "$2" in
            "Ignore TERM")
                trap '' TERM
                printf '%s\\n' "$$" > started
                /bin/sleep 4
                : > exited
                exit 0 ;;
            "Next")
                test -f exited && ! kill -0 "$(cat started)" 2>/dev/null && exit 0
                exit 97 ;;
        esac
        exit 98
        """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)

        let runner = ShortcutRunner(executable: tool, timeout: 2)
        var results: [ActionOutcome] = []
        let launch = ContinuousClock.now
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            runner.run("Ignore TERM") {
                results.append($0)
                #expect(ContinuousClock.now - launch >= .seconds(2))
                #expect(FileManager.default.fileExists(atPath: started.path))
                #expect(!FileManager.default.fileExists(atPath: exited.path))
            }
            runner.run("Next") {
                results.append($0)
                continuation.resume()
            }
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(results == [.failed(.shortcutTimedOut), .sent])
    }
}
