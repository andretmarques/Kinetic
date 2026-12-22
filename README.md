<p align="center">
  <img src="Branding/kinetic-icon-1024.png" width="148" alt="Kinetic icon">
</p>

<h1 align="center">Kinetic</h1>

<p align="center"><strong>Motion, tamed.</strong><br>
Your PC mouse and keyboard, finally feeling native on the Mac.</p>

<p align="center">
  <img src="Branding/preview.gif" width="720" alt="Kinetic in motion: pointer, scrolling, buttons and keyboard settings">
</p>

<p align="center">
  <a href="https://github.com/andretmarques/Kinetic/releases/latest/download/Kinetic.dmg"><strong>⬇ Download Kinetic for Mac</strong></a><br>
  <sub>Free and open source · macOS 26 or later · Apple silicon and Intel</sub>
</p>

You bought a great mouse and a great keyboard. Then you plugged them into a Mac: the pointer overshoots, the wheel scrolls backwards, the side buttons sit idle, ⌘ is in the wrong place and F11 does nothing.

Kinetic fixes all of that in a few clicks. No rules to write and no drivers to install. Set it once, then forget it's there.

## What you get

- **🎯 A pointer you can trust.** Set the speed and acceleration for each mouse, including truly linear movement with acceleration off.
- **🖱 Scrolling your way.** Reverse the mouse wheel without touching your trackpad, and choose how far each notch scrolls.
- **⚡️ Any button, any action.** Press a button on your mouse and give it a job: switch desktops, open Mission Control, control media, or launch an app or shortcut.
- **⌨️ A Mac keyboard, from any keyboard.** Swap Alt and Win so ⌘ sits where your hands expect it, and get Mac F-keys for brightness, Mission Control, Spotlight, media and volume.
- **🪟 At home on your Mac.** A Liquid Glass settings window, plus a menu bar panel for the things you change most.

## So light you'll forget it's there

|  |  |
|---|---|
| **~30 MB** | of memory in the background with the menu bar icon on |
| **~5 MB** | with the icon off, measured just after starting |
| **0%** | CPU while idle |
| **0** | drivers or system extensions |
| **~12 MB** | for the whole app |

The settings window closes completely when you're done. All that stays is one small background process that does nothing until you scroll, click or press a key.

## Moving from a PC? Keep your gear

Switching to a Mac shouldn't mean buying a new mouse and keyboard, or relearning your hands. Kinetic closes the gap in a few minutes.

| On a PC, you're used to | On a Mac, without Kinetic | With Kinetic |
|---|---|---|
| The wheel scrolling the way you expect | It scrolls the opposite way, tied to your trackpad | Reverse the wheel only. Your trackpad stays as it is |
| A pointer that moves as far as your hand does | One macOS pointer setting shared by every mouse | Acceleration off, per mouse, with a speed slider |
| Side buttons that do something | They often sit idle | Back and forward, desktops, or anything else you pick |
| The key beside the space bar being the one you reach for | That's Alt, but a Mac expects ⌘ there | Swap Alt and Win, and ⌘ sits where a Mac keyboard has it |
| Media and brightness on the top row | F-keys that do little or nothing | Brightness, Mission Control, Spotlight, media and volume |

There are no drivers to install. Your trackpad and your Mac's built-in key layout stay as they are. Pause Kinetic to stop its mouse changes and remove its confirmed keyboard mappings.

**The one habit to change:** Kinetic doesn't move Ctrl. On a Mac, most shortcuts use ⌘ instead of Ctrl, so with the swap on, your thumb does the work:

| To | Press |
|---|---|
| Copy, paste, undo | ⌘C, ⌘V, ⌘Z |
| Switch apps | ⌘Tab |
| Close a window, quit an app | ⌘W, ⌘Q |
| Search for anything | ⌘Space |
| Screenshot an area | ⌘⇧4 |

## Get started

1. **[Download Kinetic](https://github.com/andretmarques/Kinetic/releases/latest/download/Kinetic.dmg)**, open the file and drag **Kinetic** to **Applications**.
2. **Open Kinetic.** It takes you straight to System Settings, one permission at a time. Turn on **Kinetic Agent** under **Accessibility** and **Input Monitoring**. It needs these to see and change your scrolling, buttons and keys.
3. **Choose your setup.** The last step offers the usual fixes with one click each: acceleration off, the wheel reversed, side buttons for desktops, and the Alt and Win swap with Mac F-keys for each keyboard. Turn off anything you don't want.

That's it. Kinetic starts by itself when you log in, and your settings apply whenever a device connects.

## User guide

Everything lives in five sections of the settings window. Changes apply straight away.

### Pointer

- **Speed** runs from 1 to 20. Speed 10 is macOS's normal speed.
- **Acceleration** has three modes:
  - **Off:** the pointer moves the same distance however fast you move your hand. About speed 16 is 1:1 with your mouse.
  - **macOS:** small movements are precise and fast flicks travel further.
  - **Custom:** set your own **Curve**, from 0 (gentlest) to 3 (very aggressive).
- **Try it** gives you a target to test on, and **Use macOS Defaults** undoes it all.

### Scrolling

- **Reverse vertical scrolling** and **Reverse horizontal scrolling** change the mouse wheel only.
- **Change scroll speed** sets the lines per notch, from 1 to 10. macOS's normal speed is 3.

### Buttons

1. Bring **Buttons** to the front and press a remappable button while identification is active. Kinetic names it and lights up its row for two seconds. That press does not run the action.
2. Click the action next to it, and pick or search for what it should do:
   - **Desktops:** next or previous desktop, Mission Control, App Exposé, Show Desktop
   - **System:** Spotlight, Notification Center, Lock Screen, screenshots, Dictation
   - **Navigation:** back, forward, tabs, close window, quit app
   - **Mouse:** middle click, right click, double click
   - **Media:** play, pause, tracks, volume, brightness
   - **Custom:** any keyboard shortcut, any app, or a macOS Shortcut
3. To try the saved assignment in the profile you’re editing, use **Test** or **Arm**. **Test** runs the action immediately in the frontmost app. For a click remap, choose **Arm**, wait for the target instructions, then switch apps if needed. Move the pointer to the target and press the named button within 10 seconds. Other buttons follow the live profile while you aim.

Choosing **Cancel**, switching profiles, leaving Buttons or editing settings asks Kinetic to cancel the test. Its action may still run. Wait for the warning to clear before pressing a mouse button. If the test has already caught the press, it still handles that press through release. Buttons with the same number on different mice can trigger the same test. **Sent** means Kinetic sent the input or the system tool reported success. Check the target app for the effect.

The left and right buttons can't be remapped. If Settings says “Switch to Desktop 2” is off, turn it on in **System Settings → Keyboard → Keyboard Shortcuts → Mission Control**. Press the same mouse button or F-key again. Settings clears the message when Kinetic sends the shortcut. You can tell it worked when macOS switches desktops.

The **Editing** picker selects which mouse settings you change. **Scrolling** and **Buttons** also show the profile Kinetic is using. A lone enabled mouse uses its own profile if it has one and **All Mice** otherwise. With several enabled mice, scrolling and buttons use **All Mice** because macOS can't tell which mouse sent the event. Pointer speed still applies per mouse. Click **Open active profile** to edit the live profile in the current section.

### Keyboard

Each external keyboard model gets its own switches:

- **Use Mac layout** swaps Alt and Win.
- **Mac-style F-keys** turns on the top row actions below.

| F1, F2 | F3 | F4 | F5 | F6 | F7, F8, F9 | F10, F11, F12 |
|---|---|---|---|---|---|---|
| Brightness | Mission Control | Spotlight | Dictation | Stays F6 | Previous, play or pause, next | Mute, volume down, volume up |

Click any key in the grid to give it a different action. F-key settings apply to every keyboard, including Fn+F-keys on your Mac's own, because macOS doesn't say which keyboard a key came from.

For remaps applied directly to a keyboard, an existing mapping for the same key takes precedence. The Alt and Win swap can apply to some keys while others keep their existing mappings. Kinetic can add a mapping once its key is free, such as after a reconnect that resets the keyboard’s map. If macOS cannot report the current mappings, Kinetic leaves them alone.

Pausing, hiding a keyboard or quitting removes only Kinetic’s confirmed mappings that still match the keyboard’s current map. Unverified changes and mappings left by older versions can stay until the keyboard resets or the Mac restarts.

**Need a real F5?** A PC keyboard's Fn key never reaches macOS, so hold **Right Control** to get the other mode, or choose a different key under **Hold for the other mode**. Double-tap that key to flip the mode until you double-tap it again, pause Kinetic, or the Mac-F-key keyboard disconnects. You can also make standard F1–F12 the default under **F-keys do**.

### General

- **Keep Kinetic on** starts it at login.
- **Pause all changes** suspends Kinetic's mouse and keyboard changes until you turn it off.
- **Show menu bar icon** adds a panel with quick switches for Kinetic, reverse scroll, acceleration and F-keys, plus a pointer speed slider. **Open active profile** in the panel opens Settings to that profile in **Scrolling**. The **Settings** tile opens the window as usual. The panel shares **Undo** and the import or reset checkpoint with Settings. Turn the icon off to use the least memory.
- **Devices** lists what's connected. Some keyboards, mice and wireless receivers report themselves as both, so turn off whichever one yours isn't.
- **Undo** in the toolbar reverses the latest saved edit once, even after reopening Settings. Each slider release counts as one edit. Undo leaves the login item, permissions and actions already performed alone.
- **Export** and **Import** move settings between Macs. Recovery history stays on this Mac. **Reset to Defaults** clears profiles and mappings. **Restore before Import** or **Restore before Reset** brings back the setup before the latest changed import or reset, replacing edits made since then. Undo immediately after an import or reset also consumes its checkpoint.
- **Show setup again** reruns the setup.
- **Updates** checks GitHub when Settings opens if a check is due, then once a day while the window stays open. Use **Check for Updates** to check again while Settings is open. If the installed version is **Unknown**, Settings disables update checks. When an update is available, the badge beside **General** takes you to its version and **View Release on GitHub**, which opens that release’s page.

## Run it locally

You'll need macOS 26, plus Xcode 26 or the Command Line Tools with the macOS 26 SDK.

```sh
git clone https://github.com/andretmarques/Kinetic.git
cd Kinetic
./build.sh
open build/Kinetic.app
```

macOS asks you to approve the permissions again after each rebuild.

## Contribute

Open pull requests against `dev`. See the [release instructions](CLAUDE.md#release) for preparing a version, publishing a verified DMG and advancing `main`.

## Good to know

- **Several mice at once:** pointer speed is set per mouse, but scrolling and buttons use your "All Mice" settings.
- **Password fields and the login window:** scrolling, buttons and F-keys don't apply there. The Alt and Win swap still does.
- **Brightness keys** control the built-in display only.
- **Pointer control** relies on a private macOS API, so a future macOS update could affect it.

## License

[MIT](LICENSE). Free to use, change and share.
