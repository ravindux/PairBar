# PairBar

A small Mac menu bar app for Logitech mice and keyboards that connect through a
USB dongle. It shows how much charge each device has left and lets you change
common settings without opening another app.

PairBar is unofficial. It is not affiliated with, endorsed by or supported by
Logitech.

## What it does

- Shows one icon per device in the menu bar: green above 50%, orange up to 50%,
  red when low (20% or less, or when the device itself says it is low). The
  percentage beside each icon can be turned off.
- Shows a bolt while a device is on power.
- Sends one notification when a device gets low.
- Keeps the last reading of a device that is asleep or away.
- Optionally smooths scrolling for mouse wheels.

## Controls

Each control appears only if the device supports it.

| Mouse | Keyboard |
|---|---|
| Pointer speed (DPI) | Backlight: off, automatic or a fixed level |
| Scroll wheel: ratchet, free spin or automatic | F1–F12 as standard or media keys |
| Scroll direction | |

Either kind of device can also be switched to another computer it is already
paired with. **Switch Computer sends the device away, and PairBar can't bring it
back.** To return, use the button on the device itself.

PairBar never pairs or unpairs devices and never touches firmware. Other software
that manages the same device, such as Logi Options+, may override its settings.

## Supported devices

Devices connected through a Logi Bolt or Unifying dongle. Devices connected over
Bluetooth or only by cable are not supported.

Tested with an MX Master 3S and an MX Keys S on one Logi Bolt dongle, on
macOS 26.

Not tested yet:

- Unifying dongles
- Any other device
- Live smooth scrolling, including its safeguard described below
- Switch Computer
- Low battery notifications
- Open at Login
- macOS versions before 26

Reports about any of these are welcome.

## Build and run

You need macOS 13 or later and Xcode or its command line tools
(`xcode-select --install`).

    ./build.sh
    open build/PairBar.app

To keep it, move `build/PairBar.app` to your Applications folder. Quit PairBar
before you rebuild or replace it.

To give the app an icon, put a 1024 x 1024 `AppIcon.png` next to `build.sh`
before building.

## Smooth scrolling

Smooth scrolling is off by default. Choose a glide length under Smooth Scrolling
in the menu to turn it on. It affects only ordinary mouse wheels; trackpads and
Magic Mouse are left alone, and so is zooming with Control or Command held. Turn
off smooth scrolling in other apps, such as Mos or LinearMouse, first.

> **Warning:** turn smooth scrolling off in PairBar *before* you remove its
> Accessibility permission and *before* you update or rebuild it.
>
> Developers have reported on Apple's forums (threads
> [735204](https://developer.apple.com/forums/thread/735204) and
> [844416](https://developer.apple.com/forums/thread/844416)) that removing this
> permission from an app that is filtering input can freeze the mouse and
> keyboard until the Mac is restarted. PairBar checks once a second and stops
> filtering if the permission is gone, but this safeguard is untested.

## Permissions

- **Accessibility:** only for smooth scrolling, because PairBar has to replace the
  wheel's scroll events. It handles scroll events only, never keys or clicks.
  Everything else works without this permission.
- **Notifications:** only for the low battery alert.

PairBar makes no network connections.

If your Mac has no Apple Development signing identity, the app is signed ad hoc
and macOS may forget the Accessibility permission after every build. If that
happens, turn smooth scrolling off, remove PairBar from the Accessibility list in
System Settings, then turn smooth scrolling on and allow it again.

## Command line

    app=build/PairBar.app/Contents/MacOS/PairBar
    $app --print              # show charge and settings, then exit
    $app --print --verbose    # also show the raw messages
    $app --set dpi=1200       # change one setting, then exit
    $app --open-at-login on   # or off

| Setting | Values |
|---|---|
| `dpi` | a speed the mouse supports |
| `wheel` | `auto`, `ratchet`, `free` |
| `reverse` | `on`, `off` |
| `backlight` | `off`, `auto`, or a level such as `3` |
| `fkeys` | `standard`, `media` |

The output of `--print` includes the names of the computers your devices are
paired with. Remove them before you post it in a bug report.

## Credits

[Solaar](https://github.com/pwr-Solaar/Solaar), the Linux device manager for
Logitech hardware, was the reference for the HID++ protocol.

## License

MIT. See [LICENSE](LICENSE).
