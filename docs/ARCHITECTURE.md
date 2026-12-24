# Architecture

This document explains how the plugin works internally, for contributors and anyone porting it to another device.

## Contents

1. [Background: Bluetooth on MediaTek Kobos](#1-background-bluetooth-on-mediatek-kobos)
2. [Turning Bluetooth on and off](#2-turning-bluetooth-on-and-off)
3. [D-Bus API](#3-d-bus-api)
4. [Reading the remote](#4-reading-the-remote)
5. [Press detection](#5-press-detection)
6. [Actions](#6-actions)
7. [Plugin lifecycle and state](#7-plugin-lifecycle-and-state)
8. [Sleep and wake](#8-sleep-and-wake)
9. [Module reference](#9-module-reference)
10. [Settings file](#10-settings-file)
11. [Testing](#11-testing)
12. [Design decisions](#12-design-decisions)

---

## 1. Background: Bluetooth on MediaTek Kobos

MediaTek Kobos (Clara BW / Colour, Libra Colour, Elipsa 2E; SoC MT8113) have one combo chip for Wi-Fi and Bluetooth. It's driven by MediaTek's **WMT** ("wireless management task") driver stack:

| Piece | Role |
|---|---|
| `wmt_drv.ko` | Core WMT driver |
| `wmt_chrdev_wifi.ko` | Wi-Fi function control (`/dev/wmtWifi`) |
| `wmt_cdev_bt.ko` | Bluetooth function (`/dev/stpbt`) |
| `wlan_drv_gen4m.ko` | Wi-Fi network driver (`wlan0`) |
| `/usr/bin/wmt_loader` | Detects the chip and inserts the remaining modules |
| `/usr/bin/wmt_launcher` | Firmware daemon: feeds firmware patches to the chip when a function powers on |
| `mtkbtd` / `btservice` | Kobo's Bluetooth daemon, D-Bus service `com.kobo.mtk.bluedroid` (auto-started on the first D-Bus call) |

The modules live in `/drivers/$PLATFORM/mt66xx/` (on the Clara BW: `PLATFORM=mt8113t-ntx`).

**Why the old workflow needed Wi-Fi:** KOReader's `enable-wifi.sh` loads the WMT modules and powers the chip on. Bluetooth needs the modules too. Once they're loaded, Bluetooth works without Wi-Fi, which is why "turn Wi-Fi on, connect Bluetooth, turn Wi-Fi off" worked.

**Rules this plugin follows:**

- **Never unload the WMT modules.** Unloading and reloading them panics the kernel. KOReader's `disable-wifi.sh` also skips unloading on this platform.
- **Don't send any D-Bus call to `com.kobo.mtk.bluedroid` before the driver stack is loaded.** The call would auto-start the daemon too early.
- **After a cold boot, follow Nickel's order:** first the modules, then `wmt_loader`, then `wmt_launcher`, and only then power on. Powering on without the firmware daemon reportedly panics the kernel.

## 2. Turning Bluetooth on and off

`btr_stack.lua` generates the shell scripts. `btr_shell.lua` runs them in the background (see §7).

### Is the stack loaded? (`Stack.isLoaded()`)

All of these must be true:

- `/dev/stpbt` exists
- all four modules are in `/proc/modules`
- a process named `/usr/bin/wmt_launcher` is running

### Turn on, warm (stack already loaded)

```sh
dbus-send --system --print-reply --dest=com.kobo.mtk.bluedroid / com.kobo.bluetooth.BluedroidManager1.On
# then repeat until Powered reads true (max 15 tries, 1 s apart):
dbus-send ... /org/bluez/hci0 org.freedesktop.DBus.Properties.Set string:org.bluez.Adapter1 string:Powered variant:boolean:true
dbus-send ... /org/bluez/hci0 org.freedesktop.DBus.Properties.Get string:org.bluez.Adapter1 string:Powered
```

On the Clara BW this took well under a second.

### Turn on, cold (first use after boot)

1. `insmod wmt_drv.ko` (if not loaded), then wait 250 ms
2. `/usr/bin/wmt_loader`
3. `insmod` any of `wmt_chrdev_wifi`, `wmt_cdev_bt`, `wlan_drv_gen4m` that are still missing
4. Start `wmt_launcher -p /lib/firmware` detached (`setsid`, all fds closed), then wait 3 s
5. If Wi-Fi isn't up, run the chip power-on handshake from `enable-wifi.sh`:
   ```sh
   echo 0xDB9DB9 > /proc/driver/wmt_dbg ; echo "7 9 0" > /proc/driver/wmt_dbg ; sleep 1
   echo 0xDB9DB9 > /proc/driver/wmt_dbg ; echo "7 9 1" > /proc/driver/wmt_dbg
   echo 1 > /dev/wmtWifi
   ```
6. Same as warm: `On()`, then `Powered=true`
7. If step 5 powered the Wi-Fi function and `wpa_supplicant` isn't running, run `echo 0 > /dev/wmtWifi`. Bluetooth keeps its own reference to the chip, so it stays on.

The script prints progress lines (`[btremote] …`), which end up in *Diagnostics → Recent log*. The exit codes are:

| Code | Meaning |
|---|---|
| 10 | No module directory found |
| 11 | `insmod wmt_drv` failed |
| 12 | Inserting one of the other modules failed |
| 20 | The adapter never reported `Powered=true` |

### Turn off

```sh
dbus-send ... Properties.Set ... Powered variant:boolean:false
dbus-send ... com.kobo.bluetooth.BluedroidManager1.Off
```

The daemons and kernel modules stay loaded (see the rules in §1).

## 3. D-Bus API

All calls go to `--dest=com.kobo.mtk.bluedroid`, **not** `org.bluez`. Object paths and interfaces follow BlueZ:

| Purpose | Object | Call |
|---|---|---|
| Start/stop the stack | `/` | `com.kobo.bluetooth.BluedroidManager1.On` / `.Off` |
| Adapter power | `/org/bluez/hci0` | `Properties.Set/Get org.bluez.Adapter1 Powered` |
| Scan | `/org/bluez/hci0` | `org.bluez.Adapter1.StartDiscovery` / `StopDiscovery` |
| List devices | `/` | `org.freedesktop.DBus.ObjectManager.GetManagedObjects` |
| Pair | `/org/bluez/hci0/dev_XX_XX_…` | `org.bluez.Device1.Pair` |
| Trust | device | `Properties.Set org.bluez.Device1 Trusted true` |
| Connect / disconnect | device | `org.bluez.Device1.Connect` / `Disconnect` |
| Forget | `/org/bluez/hci0` | `org.bluez.Adapter1.RemoveDevice objpath:<device>` |

Notes:

- **No pairing agent is needed.** `org.bluez.AgentManager1` isn't exposed, and `Pair()` handles "just works" HID pairing on its own.
- `Connect` on a device that is already connected returns `org.bluez.Error.AlreadyConnected`. The plugin treats that as success.
- Device object paths are validated (`^/org/bluez/hci0/dev_[%x_]+$`) and MAC addresses are validated before they're put in a shell command.

`btr_bluez.lua` parses the text output of `dbus-send --print-reply`. It tracks `object path "…"` lines, then reads the `string "<Property>"` and `variant <type> <value>` pairs below them.

## 4. Reading the remote

When a Bluetooth HID device connects, the kernel creates `/dev/input/eventN` through **uhid**. Its sysfs link contains `uhid`, which tells it apart from the built-in inputs (`gpio-keys`, touchscreen, power key):

```
/sys/class/input/event3 -> ../../devices/virtual/misc/uhid/0005:248A:8266.0004/input/input6/event3
```

### Matching the saved remote

The plugin compares `/sys/class/input/eventN/device/uniq` with the saved Bluetooth address. On this kernel `uniq` is **byte-reversed**: the address `13:17:20:00:D9:88` shows up as `88:D9:00:20:17:13`. `Bluez.addressMatchesUniq()` accepts either order.

If that fails, it falls back to matching the device name. With no saved remote, any uhid input device is used.

### Exclusive reader (`btr_input.lua`)

- `open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)`, then **`ioctl(EVIOCGRAB, 1)`**. With exclusive access no other reader can see the events, including KOReader's core input, the ExternalKeyboard plugin, or another Bluetooth plugin. This is what rules out double actions.
- The device is **not** added to KOReader's input system, so its key codes never go through KOReader's `event_map`, and they can't collide with built-in buttons such as Power.
- `drain()` reads every pending `struct input_event` (16 bytes on 32-bit ARM) in batches and hands each `EV_KEY` event on as `(code, value, timestamp)`.
- `read()` failing with anything other than `EAGAIN`/`EINTR` (normally `ENODEV`) means the remote disconnected. The reader is closed and the plugin goes back to scanning for it.

### Example: a one-button "Selfie" shutter remote

One press, as recorded on the device:

```
MSC code=4 value=786665     (HID usage 0x0C00E9, Consumer "Volume Increment")
KEY code=115 value=1        (KEY_VOLUMEUP pressed)
SYN
MSC code=4 value=786665
KEY code=115 value=0        (released ~150 ms later)
SYN
```

Holding it sends no autorepeat. Each press produces exactly one down/up pair.

## 5. Press detection

`btr_press.lua` is pure Lua: it doesn't depend on KOReader and has unit tests. It's fed `(code, value, t)` and is ticked by the polling loop.

| Situation | Behaviour |
|---|---|
| Key has only a short action | Fires **on press**, with no delay |
| Long action set | Fires **as soon as** the hold time is reached, while still held. The release is then ignored. |
| Double action set | After a short release, waits `double_window`. A second press inside the window fires *double*. Otherwise *short* fires when the window ends. |
| Autorepeat (`value == 2`) | Ignored |
| Release without a press (e.g. after reconnecting) | Ignored |

Timestamps come from the kernel event (`CLOCK_REALTIME`), so polling latency doesn't affect how long a hold measures. `tick()` uses `time.realtime()` from the same clock.

### Closing pop-ups (optional, off by default)

KOReader closes many pop-ups on a hardware key press or a tap outside them. The remote is read exclusively, so that never happens on its own. With *Remote button closes pop-ups* enabled, `Service:_onKey` checks **on press**, after learn mode and before the press detector.

`Popup.find(UIManager._window_stack, matchers, enabled)` looks at the **topmost real window** only, skipping invisible widgets and toasts. It closes that window if it matches an enabled kind:

| Kind (`dismiss_kinds` key) | Recognized by | Closed with (same as a tap outside / a key) |
|---|---|---|
| `info`: message pop-ups | `InfoMessage` (or subclass) with `dismissable ~= false` | `onAnyKeyPressed()`; a `readonly` message lets the press through |
| `dict`: dictionary and Wikipedia | `DictQuickLookup` | `onClose()`, which clears the selection |
| `footnote`: footnotes | `FootnoteWidget` | `onClose()` |
| `menu`: top menu | a container window whose `[1]` is a `TouchMenu` | `TouchMenu:closeMenu()` |
| `highlight`: highlight menu | the `ButtonDialog` that is `ReaderUI.instance.highlight.highlight_dialog` (no other button dialog) | `onClose()`, which runs `tap_close_callback` and clears the selection |

Anything else on top is left alone, including Yes/No `ConfirmBox`, `MultiConfirmBox`, other `ButtonDialog`s, viewers, and lists. Kinds are matched by class, not by "anything closable", so a pop-up type added in a future KOReader version isn't closed by surprise. If a close function throws, the error is logged and the press is processed normally.

Checking on press, not after short/long/double is decided, closes the pop-up instantly, and the press can't also count towards a long or double press.

## 6. Actions

Mappings use KOReader's **Dispatcher**, the same system as gestures and profiles:

- `Dispatcher:addSubMenu(Service, menu, keys[code], kind)` builds the action picker, with the full action list, multiple actions, and ordering.
- `Dispatcher:execute(keys[code][kind])` runs the actions. They go to the top widget, as gesture actions do, so a reader action only runs when the book is the top widget.

A newly learned button gets these defaults:

```lua
short  = { page_jmp =  1, settings = { order = { "page_jmp" } } }  -- next page
long   = { page_jmp = -1, settings = { order = { "page_jmp" } } }  -- previous page
double = {}
```

The plugin also registers its own Dispatcher actions: `bluetoothremote_toggle`, `bluetoothremote_on`, `bluetoothremote_off`.

## 7. Plugin lifecycle and state

KOReader creates a **new plugin instance** every time you switch between the file browser and a book. So the plugin is split in two:

- **`main.lua` (per instance):** menus, Dispatcher registration, SimpleUI registration, and forwarding events (`Suspend`, `Resume`, `FlushSettings`, `CloseWidget`).
- **`btr_service.lua` (one per KOReader process):** Bluetooth state, open readers, the press detector, settings, and the log. Because Lua caches the module, the state survives switching screens.

### State machine

```
off ──turnOn()──▶ turning_on ──script ok──▶ on ──turnOff()──▶ turning_off ──▶ off
                       └──script failed──▶ off
```

### Main loop (`Service:_tick`, scheduled with `UIManager:scheduleIn`)

- **While on with no reader open:** every 2 s it scans `/sys/class/input` for the remote and opens it when found.
- **While connected:** every 0.1 s it drains the events, then ticks the press detector. It also re-scans every 2 s for extra input nodes (some remotes create two).
- **While off:** the loop isn't scheduled at all.

`UIManager:preventStandby()` is held while Bluetooth is on, so KOReader's automatic standby doesn't freeze polling.

### Background jobs (`btr_shell.lua`)

D-Bus calls that can block for long (On, Pair, Connect, driver loading) run as background shell jobs, so the UI never freezes:

- The job script, its output, and its exit code live in `/tmp/bluetoothremote/`, which is in RAM. The onboard partition is never used.
- Every job first closes all inherited file descriptors, the same as KOReader's `enable-wifi.sh`. Without that, a daemon it starts (`wmt_launcher`) would keep the onboard partition busy and break USB mass storage.
- Lua polls for the exit-code file every 0.25 s and then calls the callback.

Fast queries (`Powered`, `GetManagedObjects`) run synchronously with `io.popen`.

### Startup

If the driver stack is loaded and the adapter is already powered (for example after "Restart KOReader"), the service starts in state `on` and picks up the remote right away.

## 8. Sleep and wake

- **`Suspend`:** if Bluetooth is on (or turning on), it remembers that, closes the readers, and **synchronously** runs `Powered=false` + `Off()`. Background jobs wouldn't run once the device is asleep.
- **`Resume`:** if Bluetooth was on and *Turn Bluetooth back on after sleep* is enabled, it turns Bluetooth back on after 1 s. If KOReader is still restoring Wi-Fi (`NetworkMgr.pending_connection` or `pending_connectivity_check`), it waits up to 20 s first, because both use the same chip. Then it calls `Connect` on the saved remote.
- A `suspended` flag makes repeated Suspend/Resume events harmless.

## 9. Module reference

| Module | Depends on KOReader | Purpose |
|---|---|---|
| `main.lua` | yes | Plugin entry: menus, learn dialog, device dialogs, Dispatcher actions, SimpleUI quick action |
| `btr_service.lua` | yes | Shared state, on/off, connect, main loop, key routing, suspend/resume, settings |
| `btr_stack.lua` | lfs, device | Driver stack detection and generation of the on/off scripts |
| `btr_bluez.lua` | **no** | D-Bus command builders, output parsers, address helpers |
| `btr_input.lua` | ffi, lfs | Finding uhid input nodes, exclusive non-blocking evdev reader, key names |
| `btr_press.lua` | **no** | Short / long / double press state machine |
| `btr_popup.lua` | **no** | Pop-up kinds, matching, and closing for *Remote button closes pop-ups* (KOReader classes passed in) |
| `btr_shell.lua` | logger, UIManager | Sync `run()` and background `runAsync()` |
| `icons/bluetooth.svg` | n/a | Icon for SimpleUI's quick-settings bar |

### SimpleUI integration

SimpleUI exposes `QA.register(descriptor)` in `features/sui_quickactions`. The plugin registers:

```lua
{
  id = "bluetoothremote_toggle",
  label = "Bluetooth",
  icon = "<plugin>/icons/bluetooth.svg",
  is_active = function() return state is "on" or "turning_on" end,  -- dimmed when false
  is_in_place = true,
  execute = function() toggle Bluetooth end,
}
```

If SimpleUI isn't installed, the `require` fails quietly and nothing happens. The plugin never changes SimpleUI's settings. Users add the button themselves.

## 10. Settings file

`koreader/settings/bluetoothremote.lua` (LuaSettings):

```lua
return {
    ["remote"] = { ["address"] = "13:17:20:00:D9:88", ["name"] = "Selfie" },
    ["keys"] = {
        [115] = {                                  -- Linux key code
            ["short"]  = { ["page_jmp"] = 1,  ["settings"] = { ["order"] = { "page_jmp" } } },
            ["long"]   = { ["page_jmp"] = -1, ["settings"] = { ["order"] = { "page_jmp" } } },
            ["double"] = {},
        },
    },
    ["long_time"] = 0.8,        -- seconds
    ["double_window"] = 0.35,   -- seconds
    ["auto_resume"] = true,
    ["dismiss_popups"] = false, -- "Remote button closes pop-ups" (off by default)
    ["dismiss_kinds"] = { ["menu"] = false }, -- per kind; missing = on
}
```

Mapping changes made through the Dispatcher menus are saved on KOReader's `FlushSettings` event (sleep, closing a book, exit) and when the plugin instance closes.

## 11. Testing

### Unit tests

`spec/run_tests.lua` covers `btr_press` and `btr_bluez`. The D-Bus parser is tested against real output captured on a Clara BW. Run it with any LuaJIT / Lua 5.1:

```sh
cd bluetoothremote.koplugin
luajit spec/run_tests.lua
```

There is no Lua on your computer? You can use the Kobo's LuaJIT over SSH (KOReader's SSH server, port 2222) without copying any files. The helper bundles all modules and tests into one script and pipes it in on stdin:

```sh
tools/test-on-kobo.sh <kobo-ip>          # syntax-check all files + run the unit tests
tools/test-on-kobo.sh --bundle > b.lua   # or just produce the bundle
```

### Checking the generated shell scripts

On the device, check the generated scripts with `sh -n` (busybox ash). The cold-start, warm-start, and off scripts all pass.

### Manual test checklist

- [ ] Bluetooth on (warm: Wi-Fi was on earlier since boot)
- [ ] Bluetooth on (cold: rebooted, Wi-Fi never on). The log shows the `insmod` / `wmt_launcher` steps.
- [ ] Scan → pair → remote connects. *Status details* shows `[in use, exclusive]`.
- [ ] Learn a button. Short press = exactly one page forward.
- [ ] Long press triggers while held. A double press fires only *double*.
- [ ] Sleep → wake → the remote works again without touching the menu
- [ ] Bluetooth on, then Wi-Fi on/off from KOReader → Bluetooth still works
- [ ] Restart KOReader with Bluetooth on → the remote keeps working
- [ ] USB mass storage works after Bluetooth was used (no busy onboard partition)
- [ ] SimpleUI button toggles and dims correctly
- [ ] *Remote button closes pop-ups* ON: a press closes each kind (message, dictionary, Wikipedia, footnote, top menu, highlight menu) and does not turn the page; the next press turns the page
- [ ] A kind switched off in the submenu is not closed
- [ ] Same setting: a Yes/No box (e.g. *Forget device*) is NOT closed by the remote
- [ ] Setting OFF: behaviour unchanged

## 12. Design decisions

| Decision | Why |
|---|---|
| Read the evdev node ourselves with `EVIOCGRAB` instead of KOReader's input | Guarantees one press = one action. No `event_map` edits, so the remote can't collide with built-in keys. |
| Poll at 10 Hz while connected | KOReader offers no public hook for watching an extra fd. Ten checks a second costs little CPU, and kernel timestamps keep press timing accurate. |
| Dispatcher for actions | The full, always up-to-date KOReader action list in a UI users already know from gestures |
| Shell scripts for the driver bring-up | Matches what `enable-wifi.sh` does, runs detached from KOReader's process, and is easy to debug from the log |
| Turn Bluetooth off before sleep | Saves battery, and suspending the MTK Bluetooth stack while it's active is untested |
| Never touch the Nickel-return crash | It happens inside the closed-source MediaTek driver. The README documents it instead. |
