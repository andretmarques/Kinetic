# House Call

Kinetic can now update itself. Settings tells you when a new version is out, and one click installs it. This release also leaves key mappings from other tools in place and shows which mouse profile is in use.

## Updates

- **Kinetic checks for new versions.** Settings looks on GitHub when you open it, at most once a day, and again each day while it stays open. An icon beside **General** means an update is available. To check sooner, click **Check for Updates** in **General**.
- **Install and Relaunch updates Kinetic in place.** It downloads the new version, checks that it is newer, intact, signed by the developer and notarized by Apple, then replaces the app and reopens it. Your settings stay, and the agent restarts if it was running.
- **Nothing installs until you click.** Each update also links to its page on GitHub, where you can read the notes or download it yourself.

## Keyboard

- **Kinetic keeps key mappings set by other tools.** alpha-1.4 replaced mappings made with `hidutil`. Kinetic now adds its own beside them, and if both want the same key, the existing mapping wins. Pausing or quitting removes only the mappings Kinetic can confirm are its own.

## Mouse

- **See which profile is in use.** **Scrolling**, **Buttons** and the menu bar panel now show the active mouse profile. **Open active profile** takes you to it.
- **Kinetic says why it uses All Mice.** With several mice enabled, macOS can't tell which one scrolled or clicked, so scrolling and buttons use the **All Mice** profile. Pointer speed is still set per mouse.
- **Failed changes in the menu bar panel no longer look saved.** If a change you make there can't be saved, the panel goes back to the saved setting.

## Worth knowing

- You need to install alpha-1.5 by hand, as described below. **Install and Relaunch** works for the versions after it.
- Update checks run only while Settings is open. They don't send your settings, your devices or your Kinetic version.
- Kinetic can only replace itself in a folder it can write to. If it can't, for example when you run it from the disk image, it shows the GitHub link instead.
- If another tool already maps some of the Alt, Win or F-keys, Kinetic's swap or media keys can work on some keys and not on others.
- If macOS reports no mappings for a keyboard that has some, Kinetic can replace what another tool set there.
- A mapping left behind by an older version counts as an existing one. If a key does the wrong thing after the update, reconnect the keyboard or restart your Mac.

## Install

1. [Download `Kinetic.dmg`](https://github.com/andretmarques/Kinetic/releases/download/alpha-1.5/Kinetic.dmg), open it and drag **Kinetic** to **Applications**.
2. Open Kinetic, then turn on **Kinetic Agent** under **Accessibility** and **Input Monitoring** if asked.

Requires macOS 26 or later. Runs on Apple silicon and Intel.

This is an alpha, so expect rough edges and please report what you find.
