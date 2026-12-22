# Kinetic

A macOS 26 app that makes a PC mouse and keyboard feel native on the Mac ([README](README.md)). [STRUCTURE.md](STRUCTURE.md) has the rules for where files and facts go.

## Where things live

| Part | Its one job | Path |
|---|---|---|
| `KineticDomain` | Pure logic and models, no system I/O | [Sources/KineticDomain](Sources/KineticDomain) |
| `KineticInfrastructure` | The system I/O: config file, agent channel, processes | [Sources/KineticInfrastructure](Sources/KineticInfrastructure) |
| `Kinetic` | The settings app (executable) | [Sources/Kinetic](Sources/Kinetic) |
| `KineticAgent` | The background login item that applies the settings (executable) | [Sources/KineticAgent](Sources/KineticAgent) |
| `KineticMenuBar` | The menu bar icon and panel, a dynamic library the agent loads | [Sources/KineticMenuBar](Sources/KineticMenuBar) |
| Tests | `KineticDomainTests`, `KineticInfrastructureTests` | [Tests](Tests) |
| `Scripts/` | Command-line tools that maintainers and CI run; none ships in the app | [Scripts](Scripts) |
| `Packaging/` | The Info.plists, the agent's launch plist and the icon that `build.sh` copies into the app | [Packaging](Packaging) |
| `Branding/` | Icon sources (SVG layers), the 1024 px icon, the menu bar glyph and the README animation | [Branding](Branding) |
| `ReleaseNotes/` | One file per release, named after its version (the tag without a leading `v`) | [ReleaseNotes](ReleaseNotes) |
| CI | Verifies pull requests into `dev` and pushes to `dev` | [.github/workflows/build.yml](.github/workflows/build.yml) |

[The Settings window](Sources/Kinetic/App/KineticApp.swift) owns the [update monitor](Sources/KineticInfrastructure/UpdateMonitor.swift). The monitor uses the [GitHub release lookup](Sources/KineticInfrastructure/UpdateCheck.swift) for automatic and manual checks.

The agent’s [keyboard mapper](Sources/KineticInfrastructure/KeyMapper.swift) handles all of Kinetic’s per-service HID key map writes on one queue. The `keyboard-claims.json` file beside the config tracks ownership by service for the current macOS boot. Before changing a service’s map, the mapper clears its confirmed claims on disk and marks proposed mappings as pending. If it skips the write or the service rejects it, the mapper saves only prior claims that still match. After an accepted write, it confirms additions only when the same service returns the exact target map. If verification or the final save fails, cleanup leaves uncertain rows alone because another tool may have recreated them.

## Action results

The background agent owns action outcomes because it observes event dispatch and system tool exits. See [ActionOutcome](Sources/KineticDomain/Models/ActionOutcome.swift) for the result contract. Settings reads the current failure from the agent status and shows it only while the writer is confirmed live. Profile navigation also checks that the reported profile matches the saved settings.

Buttons tests use the saved assignment for the row shown in Settings, even when the live profile differs. A transient request identifies the row and writer. The agent checks the saved assignment before dispatch and reports the result separately from ordinary action failures. A click test waits up to 10 seconds and uses the physical press's points. Before routing the press, the tap records the claim in the mailbox against the same saved config revision. The press follows the live rules if the mailbox cannot grant the claim. After a successful claim, the router uses the original down's event number to match its release, even after cancellation or a settings change.

## Commands

- Test: `swift test`. On a Mac with Command Line Tools and no Xcode, the macro plugins are not found, so run `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`.
- Build the app: `./build.sh` (debug, this Mac's architecture) or `./build.sh release` (universal). Output is `build/Kinetic.app` ([build.sh](build.sh)). Open it only when the user asks: it has the installed app's bundle id, so it replaces the running agent and uses the user's live settings.

## Settings storage

[ConfigRepository](Sources/KineticInfrastructure/ConfigRepository.swift) locks one read, edit and atomic replacement for each settings change. Settings and the agent share the revision, one Undo slot and the checkpoint before the latest changed import or reset. The file keeps the settings keys at the root. Older builds can read them and drop the recovery metadata when they save. Export and import transfer settings alone. Recovery keeps the Mac's login item preference and completed setup.

## Release

Feature and release PRs target `dev`. The [Verify workflow](.github/workflows/build.yml) checks the Markdown links, then runs the release fixtures, Swift tests and universal build. Merge a PR once Verify passes for its reviewed head. `main` tracks the commit shipped in the published release.

1. In a release PR, set `CFBundleShortVersionString` in [both bundle plists](Packaging) to the release version. Give both bundles the same `CFBundleVersion`, greater than the builds on `main` and in any managed release awaiting promotion. Add `ReleaseNotes/<version>.md` with a first line of `# Codename` followed by the release notes.
2. After the PR merges, sync a clean `dev` checkout with `origin/dev` and run `Scripts/release.sh <version>`. The [draft workflow](.github/workflows/release.yml) signs and notarizes the DMG from that commit. Follow it with `gh run list --workflow release.yml --branch dev`.
3. Inspect the draft on [GitHub Releases](https://github.com/andretmarques/Kinetic/releases). Check the notes and the attached `Kinetic.dmg`. Run `Scripts/release.sh --publish <tag>` with an authenticated maintainer account. Use the tag shown by the draft workflow, for example `alpha-2.0` or `v1.2.3`. The command checks the artifact, release ancestry and bundle build numbers even while an earlier publication awaits promotion.
4. Follow the [promotion workflow](.github/workflows/promote-release.yml) with `gh run list --workflow promote-release.yml`. Publication makes the download public first. Promotion then advances `main` to the tagged commit. If promotion fails, run `gh workflow run promote-release.yml --ref dev -f tag=<tag>` with the exact published tag. A retry succeeds without another push if `main` already points to that commit.

Run one publication at a time. The command checks the published release IDs and tags again just before sending the PATCH. It stops if the list changes or the read fails. Two clients can still both finish that check before either sends its PATCH.

Retry an interrupted draft with `gh run rerun <draft-run-id>`. GitHub uses the original run's recorded SHA even if `dev` has advanced. A complete matching draft skips signing if the candidate is still on `dev`, ahead of `main` and passes the published-release checks.

If an upload left an incomplete draft, confirm on GitHub Releases that it is still a draft. Run `git ls-remote --tags origin "refs/tags/<tag>" "refs/tags/<tag>^{}"` and check that the tag points to the original run's recorded SHA. If the output has a ref ending in `^{}`, use the SHA on that line. Run `gh release delete <tag>` to remove the draft. This keeps the existing tag. Rerun the original workflow with `gh run rerun <draft-run-id>` to rebuild and upload the DMG for that tag.

## Status

See [published releases](https://github.com/andretmarques/Kinetic/releases) for shipped versions and their notes.

Next: none.
