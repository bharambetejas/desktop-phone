# DeskPhone

A desktop for your iPhone. Connect a monitor by USB-C or AirPlay and get windows, a taskbar and apps, while the phone becomes the trackpad and keyboard. A Bluetooth mouse and keyboard work too.

## Install through TestFlight

GitHub builds, signs and uploads the app, so no Mac with Xcode is needed. You need a paid Apple Developer Program membership.

1. At [developer.apple.com/account/resources/identifiers](https://developer.apple.com/account/resources/identifiers/list), register the App ID `com.bharambetejas.deskphone` (forks: use your own, and change it in `project.yml`).
2. In [App Store Connect](https://appstoreconnect.apple.com/apps), add a new iOS app with that bundle ID.
3. Under Users and Access > Integrations > App Store Connect API, create a team key with the **Admin** role (cloud signing needs it) and download the `.p8` file.
4. Store the four secrets. Each command asks for its value, so nothing lands in your shell history:
   ```
   gh secret set APPLE_TEAM_ID
   gh secret set ASC_ISSUER_ID
   gh secret set ASC_KEY_ID
   gh secret set ASC_KEY_P8 < ~/Downloads/AuthKey_XXXXXXXXXX.p8
   ```
5. Run `gh workflow run TestFlight`. When the build has been processed, answer its encryption question in App Store Connect and add yourself as an internal tester.

## Install from Xcode

You need a Mac with Xcode 27 or later, and iOS 18 or later on the iPhone.

1. `brew install node xcodegen`
2. `scripts/setup.sh`
3. Open `DeskPhone.xcodeproj`, pick your team under Signing & Capabilities, and change the bundle identifier if Xcode says it is taken.
4. Connect the iPhone and press Run. With a free Apple ID the app stops opening after 7 days; run it again to renew.

The iPhone needs video output for a cable: iPhone 15 or later, except models such as the 16e that only support AirPlay.

## What it does

- **Desktop:** move, resize, snap, maximize and minimize windows, virtual desktops, app search, window switcher, wallpapers, dark mode, display scaling, session restore.
- **Everyday:** Files (also visible in the iOS Files app), tabbed browser, notes, image, video and PDF viewer, calculator.
- **Development:** code editor, JavaScript and Python runners that work offline, Git clone, commit, pull and push, web preview server, API client, SSH terminal with port forwarding, SFTP.
- **Terminal:** Debian 12 on the phone itself, with `apt`, Python, C, Node.js and Git. It downloads once (about 330 MB), keeps your files, and picks up where you left off. `install-claude` adds Claude Code 2.1.112, the last version for 32-bit systems.
- **Virtual machines:** emulates a 32-bit PC for light Linux, DOS and older Windows, with ISO and disk images and saved states.
- **Remote desktop:** RDP for Windows, VNC for Mac and Linux.

Settings lists every keyboard shortcut. On the trackpad: tap to click, two-finger tap to right-click, two fingers to scroll, tap then drag to drag. Swipe three fingers sideways to change desktop, up for all apps, down to show the desktop.

## Limits

- iOS does not let other installed apps appear in these windows.
- The desktop pauses while the phone is locked or another app is in front.
- Virtual machines are emulated, so they are slow. Changes to a disk image are kept only when you save the machine's state. Use a remote machine for 64-bit or heavy work.
- Websites cannot open a file picker for uploads.
- Some RDP servers, such as xrdp, ask for the password again on their own screen.

## Working on it

| Command | Does |
| --- | --- |
| `scripts/preview.sh` | Runs the desktop in a Mac window. Needs only Command Line Tools and Node. |
| `scripts/typecheck.sh` | Checks app code in seconds, after one full build. |
| `scripts/test.sh` | Runs the core, Git and SSH tests. |
| `scripts/preview.sh test DIR PART...` | Drives the real interface and saves screenshots in DIR. |

Parts: `shell apps web dev ssh vnc phone`, plus `vm` (set `DESKPHONE_ISO` to a bootable ISO) and `rdp` (needs Docker). Run at most five at a time on an 8 GB Mac.

`Sources/DeskCore` holds logic without UIKit, `Sources/DeskRemote` SSH and SFTP, `App/Sources` the app, and `Web` the bundled editor, runners, emulator, Git and RDP client.

iOS sends no input to the external screen, so the app draws its own cursor. `InputRouter` in `App/Sources/Shell/Input.swift` receives everything from the phone and delivers it to the view under the cursor.

Third-party licences are in [NOTICES.md](NOTICES.md).
