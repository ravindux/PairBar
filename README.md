# PairBar

A small Mac menu bar app for Logitech mice and keyboards that connect through a
USB dongle. It shows how much charge each device has left and lets you change
common settings without opening another app.

Website: [ravindux.github.io/PairBar](https://ravindux.github.io/PairBar/)

PairBar is unofficial. It is not affiliated with, endorsed by or supported by
Logitech.

## Download

You need macOS 13 or later.

1. Connect your mouse and keyboard to the USB dongle. If they already work through
   it, skip this step. To pair them with a Logi Bolt dongle, open
   [Logi Web Connect](https://logiwebconnect.com/) in Chrome, Edge or Opera. For a
   Unifying dongle, use Logitech's
   [Unifying Software](https://support.logi.com/hc/en-gb/articles/360025283513-Logitech-Unifying-Software).
   PairBar doesn't pair devices itself.
2. Download the zip from the
   [latest release](https://github.com/ravindux/PairBar/releases/latest).
3. Unzip it and move PairBar to your Applications folder.
4. Open PairBar. macOS blocks it the first time, because the app is not notarized
   by Apple.
5. Open System Settings > Privacy & Security, scroll down and click **Open
   Anyway** next to the message about PairBar, then confirm with **Open**. Apple
   describes this [on its support site](https://support.apple.com/en-us/102445).

Do step 5 only if you trust this source. You can also
[build PairBar yourself](#build-and-run) instead.

**To update:** turn smooth scrolling off, quit PairBar, then replace the app.
macOS may ask you to allow Accessibility again. If it does, remove the old PairBar
entry from the Accessibility list first. See the warning under
[Smooth scrolling](#smooth-scrolling).

## What it does

- Shows one icon per device in the menu bar: green above 50%, orange up to 50%,
  red when low (20% or less, or when the device itself says it is low). The
  percentage beside each icon can be turned off.
- Shows a bolt while a device is on power.
- Sends one notification when a device gets low.
- Lets the keyboard's brightness keys control an external monitor.
- Keeps the last reading of a device that is asleep or away.
- Optionally smooths scrolling for mouse wheels.

## Controls

Each control appears only if the device supports it.

| Mouse | Keyboard |
|---|---|
| Pointer speed (DPI) | Backlight: off, automatic or a fixed level |
| Scroll wheel: ratchet, free spin or automatic | F1–F12 as standard or media keys |
| Scroll direction | |
| Buttons: see below | Brightness keys for an external monitor: see below |

Either kind of device can also be switched to another computer it is already
paired with. **Switch Computer sends the device away, and PairBar can't bring it
back.** To return, use the button on the device itself.

PairBar never pairs or unpairs devices and never touches firmware. Other software
that manages the same device, such as Logi Options+, may override its settings.

## Buttons

New in 0.5. Each mouse has a Buttons menu for its extra buttons: wheel click,
back, forward, thumb button and the one behind the wheel, if the mouse allows it.
The left and right buttons can't be changed. Every button starts as Default,
which means PairBar leaves it alone.

| Needs no permission | Needs Accessibility |
|---|---|
| Mission Control, App Windows, Show Desktop | Previous Space, Next Space |
| Take Screenshot (opens the Screenshot toolbar) | Back, Forward, Middle Click |
| Do Nothing | Copy, Paste, Undo |
| | Play/Pause, Mute |

- An action runs once, when the button goes down. Holding or dragging does nothing
  more, so a wheel click set to Middle Click can't drag.
- Previous and Next Space use the shortcuts in System Settings > Keyboard, and
  beep if those are off.
- The mouse sends a changed button to PairBar instead of macOS, so other apps
  can't see it. Buttons set to Default still reach them.
- PairBar gives the buttons back when it quits. **If it crashes or is force quit,
  the changed buttons do nothing** until you open PairBar again or turn the mouse
  off and on.

## Brightness keys

New in 0.6. The brightness keys of a keyboard such as the MX Keys S can change an
external monitor. PairBar does this while a monitor that supports it is connected.
To stop it, turn off "Brightness Keys Control External Monitor" under the keyboard
in the menu.

- The keys change the screen the pointer is on, in 16 steps. Hold a key to keep
  going. On the Mac's own screen they work as usual.
- The monitor must support DDC/CI, and it must be turned on in the monitor's own
  menu. Many HDMI ports, hubs and DisplayLink docks don't pass it on.
- PairBar changes brightness only, never another monitor setting, and only when you
  press a key.
- It needs a Mac with Apple silicon. On Intel Macs the option doesn't appear.
- It relies on private macOS calls, so a macOS update could break it. The option
  then disappears and the keys work as before.
- PairBar gives the keys back when it quits, when the Mac sleeps and when the
  monitor is disconnected. **If it crashes or is force quit, these two keys do
  nothing** until you open PairBar again or turn the keyboard off and on.

## Supported devices

Devices connected through a Logi Bolt or Unifying dongle. Devices connected over
Bluetooth or only by cable are not supported.

Tested with an MX Master 3S and an MX Keys S on one Logi Bolt dongle, on
macOS 26. Pressing the MX Master 3S thumb button to open Mission Control works.
Changing the brightness of one external monitor works, on macOS 27.

Not tested yet:

- Intel Macs. On Apple silicon, the Intel version does read the devices through
  Rosetta.
- Unifying dongles
- Any other device
- Real presses of the other buttons, and the other button actions
- Real presses of the brightness keys (simulated presses work), using them for the
  Mac's own screen, and more than one monitor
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

`./build.sh --release` makes the zip for a release, for Apple silicon and Intel.

To change the icon, replace `AppIcon.png` (1024 x 1024) before building.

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

## Privacy

PairBar is built not to receive what you type.

- **From the dongle,** it uses Logitech's control channel, not the interface that
  carries typing. It reads battery levels and settings there, and receives presses
  of the mouse buttons you changed and, while a supported monitor is connected, the
  two brightness keys. It drops any other key that arrives there.
- **From macOS,** it receives scroll events, and only while smooth scrolling is on.
  It doesn't listen for keys or clicks and doesn't ask for Input Monitoring.
- **Accessibility** would allow an app to do more than PairBar does with it. macOS
  has no smaller permission for this, so allow it only if you trust the app.
  PairBar uses it for smooth scrolling and for button actions that send a key or a
  click.
- **Network:** PairBar has no network code. It collects nothing and sends nothing.
- **Saved on your Mac:** your PairBar settings and the last reading of each device,
  which includes the names of the computers it is paired with. Monitor names are
  not saved.

Since 0.6 the app uses Apple's hardened runtime, which makes it harder for other
programs to load code into it and borrow its permission. It is still signed ad hoc
and not notarized, so macOS can't tell you who made it. The source is here to
check, and you can build it yourself.

## Permissions

- **Accessibility:** for smooth scrolling, because PairBar has to replace the
  wheel's scroll events, and for button actions that send a key or a click. It
  reads scroll events only, never your keys or clicks. Everything else works
  without this permission.
- **Notifications:** only for the low battery alert.

The download is signed ad hoc, and so is your own build if your Mac has no Apple
Development signing identity. macOS may then forget the Accessibility permission
after every update. If that happens, turn smooth scrolling off, remove PairBar
from the Accessibility list in System Settings, then turn smooth scrolling on and
allow it again.

## Command line

    app=build/PairBar.app/Contents/MacOS/PairBar
    $app --print              # show charge and settings, then exit
    $app --print --verbose    # also show the raw messages
    $app --buttons            # list the mouse buttons, then exit
    $app --monitors           # show monitors and their brightness, then exit
    $app --set dpi=1200       # change one setting, then exit
    $app --open-at-login on   # or off

| Setting | Values |
|---|---|
| `dpi` | a speed the mouse supports |
| `wheel` | `auto`, `ratchet`, `free` |
| `reverse` | `on`, `off` |
| `backlight` | `off`, `auto`, or a level such as `3` |
| `fkeys` | `standard`, `media` |
| `brightness` | `0` to `100`, if one external monitor answers |

The output of `--print` includes the names of the computers your devices are
paired with. With `--verbose`, both `--print` and `--buttons` also contain them as
hex codes. Remove them before you post the output in a bug report.

## Credits

[Solaar](https://github.com/pwr-Solaar/Solaar), the Linux device manager for
Logitech hardware, was the reference for the HID++ protocol.
[MonitorControl](https://github.com/MonitorControl/MonitorControl) was the
reference for talking to monitors. No code was copied from either.

## License

MIT. See [LICENSE](LICENSE).
