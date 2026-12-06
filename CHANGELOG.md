# Changelog

## 1.0.0-beta (2026-12-06)

First public beta.

- Turns Bluetooth on and off on MediaTek Kobos without needing Wi-Fi, including the first time after a boot (loads the radio drivers itself).
- Scans for, pairs, connects, disconnects, and forgets devices from the KOReader menu.
- Learn mode: press a remote button to add it.
- Each button supports short, long, and double press, and each can be mapped to any KOReader action through the standard Dispatcher action picker.
- Reads the remote with exclusive access (`EVIOCGRAB`), so one press triggers exactly one action.
- Turns Bluetooth off before sleep, then back on at wake and reconnects the remote. This can be switched off.
- Adds Toggle / On / Off Bluetooth actions for gestures and profiles.
- Adds a "Bluetooth" toggle button to SimpleUI's quick-settings bar.
