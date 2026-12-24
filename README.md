# Bluetooth Remote for KOReader on MediaTek Kobos

A KOReader plugin that adds **Bluetooth on/off**, **pairing**, and **button mapping** for page-turner remotes on MediaTek-based Kobo e-readers. **Wi-Fi is not needed.**

> **Tested on** a Kobo Clara BW with Kobo firmware **4.46.23852** and KOReader **2026.07.2**. Community-confirmed on a Libra Colour (firmware 4.46.23852). Please [open an issue](../../issues) with your results on other devices, good or bad.

## Features

- **Bluetooth on/off without Wi-Fi.** No more "turn Wi-Fi on, connect, turn Wi-Fi off" routine. The plugin loads the radio drivers itself, even on the first use after a reboot.
- **Pairing menu.** Scan, pair, connect, disconnect, and forget devices from KOReader.
- **Learn mode.** Press a button on your remote and the plugin records it.
- **Short / long / double press.** Each press type can trigger a different action, so even a one-button remote can do three things.
- **Any KOReader action.** Uses KOReader's own action picker (the same one as gestures): turn page, brightness, warmth, chapter, bookmark, refresh, night mode, sleep, profiles, and more. You can also chain several actions.
- **One press = one action.** The plugin reads the remote with exclusive access, so a press can never turn two pages.
- **Survives sleep.** Bluetooth is turned off when the device sleeps (saves battery), then back on at wake, and the remote reconnects.
- **Gesture actions.** "Toggle Bluetooth", "Bluetooth on", and "Bluetooth off" can be assigned to gestures or profiles.
- **SimpleUI support.** If you use the SimpleUI plugin, a "Bluetooth" toggle button is available for its quick-settings bar.

## Supported devices

| Device | Codename | Status |
|---|---|---|
| Kobo Clara BW | `spaBW` | Tested (firmware 4.46.23852, KOReader 2026.07.2) |
| Kobo Clara Colour | `spaColour` | Should work (same platform), untested |
| Kobo Libra Colour | `monza` | Community-confirmed (firmware 4.46.23852) |
| Kobo Elipsa 2E | `condor` | Should work (same platform), untested |

### Firmware

Only **stable** Kobo firmware releases are supported. Beta firmware can change between builds, so it's not a reliable base to work on.

- Latest tested: **Kobo firmware 4.46.23852** with **KOReader 2026.07.2**.
- The **Kobo firmware 6 beta** doesn't include the Bluetooth service this plugin needs (`com.kobo.mtk.bluedroid`) and is **not supported**. Support will be looked at once firmware 6 is released as stable.

### Other Kobos

Older Kobos with a Freescale/NXP i.MX chip (Clara 2E, Libra 2, …) use a different Bluetooth stack and are **not** supported. The plugin stays hidden on those devices.

Works with any Bluetooth remote that acts as a keyboard or HID device: camera-shutter ("Selfie") remotes, page turners, keyboards, and game controllers in keyboard mode.

## Installation

1. Download latest release.
2. Copy the **`bluetoothremote.koplugin`** folder into `koreader/plugins/` on your Kobo:
   `/mnt/onboard/.adds/koreader/plugins/bluetoothremote.koplugin/`
3. If you have another Bluetooth plugin installed (for example `bluetooth.koplugin`), **disable it** in *☰ → Tools → More tools → Plugin management*. Two plugins would fight over the remote.
4. Restart KOReader.

## Quick start

All options are under **☰ → Settings (gear) → Network → Bluetooth**.

1. **Turn Bluetooth on.** Tap the first item. After a reboot, the first time takes about 10 seconds because the radio drivers are loaded. After that it takes about 1 second.
2. **Pair your remote.** Go to *Devices → Scan for new devices*, put the remote in pairing mode, and pick it from the list.
   *Already paired from Kobo's own Bluetooth settings?* Then it's listed under *Devices*. Tap it, then choose **Use as my remote**.
3. **Teach it your button.** Go to *Buttons → Learn a new button…* and press the button on the remote.
   Defaults: **short press = next page**, **long press = previous page**.
4. **Read.** Open a book and press the button.

### Changing what a button does

*Buttons → (your button)* shows three entries:

| Entry | Meaning |
|---|---|
| Short press | A quick tap |
| Long press | Hold for at least the *long-press time* (0.8 s by default). It triggers while you're still holding. |
| Double press | Two taps within the *double-press window* (0.35 s by default) |

Tap an entry to choose an action from KOReader's full action list. For page turns, choose **Turn pages** and set `+1` (next) or `-1` (previous).

Good to know:

- If a button has **no double-press action**, its short press reacts **instantly**.
- If it does have one, a short press waits for the double-press window (0.35 s by default) before acting, to make sure it isn't a double.
- Both times can be adjusted at the bottom of the *Buttons* menu.

### SimpleUI quick-settings bar

In SimpleUI, go to *Quick Settings Bar → Arrange Items → Add Action → **Bluetooth***.
Tapping the button turns Bluetooth on or off, and the icon is dimmed while Bluetooth is off.

## Menu reference

| Menu item | What it does |
|---|---|
| **Bluetooth: \<status\>** | Turns Bluetooth on/off. Shows *Off*, *On, waiting for …*, or *On, … connected*. |
| **Connect remote now** | Asks the saved remote to connect. Most remotes also reconnect by themselves when you press a button. |
| **Devices** | Your saved remote, *Scan for new devices*, and paired devices (each with *Use as my remote / Connect / Disconnect / Forget*). |
| **Buttons** | *Learn a new button…*, the list of learned buttons, *Remote button closes pop-ups*, *Long-press time*, *Double-press window*. |
| **Turn Bluetooth back on after sleep** | On by default. Bluetooth is always turned off before sleep. This option turns it back on at wake. |
| **Diagnostics** | *Status details* (drivers, input devices, saved remote, last button) and *Recent log*. |

## Troubleshooting

| Problem | What to try |
|---|---|
| Log shows `ServiceUnknown` … `com.kobo.mtk.bluedroid was not provided by any .service files` | Your Kobo firmware doesn't include the Bluetooth service, most likely the firmware 6 beta. See [Firmware](#firmware) and use the latest stable firmware. |
| "Could not turn Bluetooth on" | Open *Diagnostics → Recent log*. If a driver step failed, reboot the Kobo and try again with Wi-Fi off. |
| Status stays "On, waiting for …" | Press a button on the remote to wake it, or use *Connect remote now*. Check *Diagnostics → Status details*: the remote should appear under "Bluetooth input devices". |
| Remote not found when scanning | Put it in pairing mode (often: hold the button until the LED blinks fast). If it's already paired to another device (phone), unpair it there first. |
| "Learn a new button" says not connected | The remote must be connected first (status shows *connected*). |
| Button does nothing in a book | Check *Buttons → (your button)*: the short-press action must not be *nothing*. Actions only run when no menu or dialog is open. |
| Single press feels slow | Remove the double-press action, or shorten the double-press window. |
| A pop-up blocks the remote | Turn on *Buttons → Remote button closes pop-ups → Enabled*. A press then closes message pop-ups, dictionary/Wikipedia, footnotes, the top menu, and the highlight menu, as a tap outside them does. Each type can be switched off. Yes/No questions are never answered by the remote. |

To report a bug, include the text from *Diagnostics → Status details* and *Recent log*, plus your Kobo model and KOReader version.

## Known limitation: going back to Nickel

After Bluetooth has been used in KOReader, **exiting back to Kobo's own software (Nickel) without rebooting can crash and restart the device.** This is a bug in MediaTek's closed-source Wi-Fi/Bluetooth driver, and no plugin can fix it.

**If you used Bluetooth, reboot instead of exiting to Nickel.** Restarting KOReader itself is fine.

## Documentation

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): how it works (radio stack, D-Bus API, input handling, press detection), the module reference, and how to run the tests.
- [CHANGELOG.md](CHANGELOG.md)

## Credits

- The MediaTek Bluetooth investigation by [OGKevin](https://github.com/OGKevin) ([kobo.koplugin docs](https://ogkevin.github.io/kobo.koplugin/dev/investigations/bluetooth/00-overview.html)) documented the `com.kobo.mtk.bluedroid` D-Bus interface and the driver bring-up order. This plugin is an independent implementation, and no code was copied.
- [KOReader](https://github.com/koreader/koreader): `enable-wifi.sh` showed how the WMT chip is powered on.

## License

[MIT](LICENSE) © 2026 [MuazT](https://github.com/MuazT)

**Use at your own risk.** This plugin loads kernel modules and talks to low-level system services. It's been written carefully, but the authors are not responsible for crashes, data loss, or other damage.
