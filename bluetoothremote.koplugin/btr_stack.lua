--[[--
MediaTek radio stack (Wi-Fi + Bluetooth share one chip) on Kobo MTK devices
(Clara BW / Clara Colour / Libra Colour / Elipsa 2E).

Why the old plugin needed "turn Wi-Fi on first": Bluetooth needs the WMT kernel
modules and MediaTek's firmware daemon (wmt_launcher). KOReader's
enable-wifi.sh happens to load them. After a fresh boot where nothing used the
radio yet, we load them ourselves, in the same order Nickel does:

  1. insmod wmt_drv
  2. run wmt_loader (detects the chip, inserts the other modules)
  3. insmod whatever wmt_loader left out
  4. start wmt_launcher (firmware daemon), let it settle
  5. chip power-on handshake (same as enable-wifi.sh), Wi-Fi function on
  6. BluedroidManager1.On + Powered=true
  7. Wi-Fi function off again (only if we turned it on and Wi-Fi isn't in use)

The modules are never unloaded (unloading/reloading them panics the kernel),
the same as KOReader's disable-wifi.sh on this platform.
--]]

local lfs = require("libs/libkoreader-lfs")
local Bluez = require("btr_bluez")

local Stack = {}

Stack.MODULES = { "wmt_drv", "wmt_chrdev_wifi", "wmt_cdev_bt", "wlan_drv_gen4m" }
Stack.BT_NODE = "/dev/stpbt"
Stack.LAUNCHER = "/usr/bin/wmt_launcher"

-- Kobo models with the MediaTek radio.
Stack.MTK_MODELS = {
    Kobo_spaBW = "Clara BW",
    Kobo_spaColour = "Clara Colour",
    Kobo_monza = "Libra Colour",
    Kobo_condor = "Elipsa 2E",
}

function Stack.isSupportedDevice()
    local Device = require("device")
    if not Device:isKobo() then return false end
    if Device.isMTK and Device:isMTK() then return true end
    return Stack.MTK_MODELS[Device.model] ~= nil
end

local function readFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

function Stack.isModuleLoaded(name)
    local mods = readFile("/proc/modules") or ""
    return mods:find("^" .. name .. " ") ~= nil or mods:find("\n" .. name .. " ") ~= nil
end

function Stack.isLauncherRunning()
    for entry in lfs.dir("/proc") do
        if entry:match("^%d+$") then
            local cmd = readFile("/proc/" .. entry .. "/cmdline")
            if cmd and cmd:match("^[^%z]*") == Stack.LAUNCHER then return true end
        end
    end
    return false
end

--- True when the radio stack is up enough that talking to the Bluetooth
--- daemon over D-Bus is safe.
function Stack.isLoaded()
    if lfs.attributes(Stack.BT_NODE, "mode") == nil then return false end
    for _, m in ipairs(Stack.MODULES) do
        if not Stack.isModuleLoaded(m) then return false end
    end
    return Stack.isLauncherRunning()
end

--- Human-readable status lines (for the diagnostics screen).
function Stack.describe()
    local lines = {}
    for _, m in ipairs(Stack.MODULES) do
        table.insert(lines, string.format("%s %s", Stack.isModuleLoaded(m) and "✓" or "✗", m))
    end
    table.insert(lines, string.format("%s %s", lfs.attributes(Stack.BT_NODE, "mode") and "✓" or "✗", Stack.BT_NODE))
    table.insert(lines, string.format("%s wmt_launcher running", Stack.isLauncherRunning() and "✓" or "✗"))
    return table.concat(lines, "\n")
end

--- Shell script that brings Bluetooth up. Prints progress lines.
--- Exit code 0 = adapter powered. `cold` = also load the driver stack.
function Stack.turnOnScript(cold)
    local s = {}
    local function add(line) table.insert(s, line) end
    add("set -u")
    add([[log() { echo "[btremote] $*"; }]])
    if cold then
        add([[
KDIR="/drivers/${PLATFORM:-}/mt66xx"
[ -d "$KDIR" ] || KDIR=$(ls -d /drivers/*/mt66xx 2>/dev/null | head -n 1)
[ -d "$KDIR" ] || { log "no mt66xx module dir"; exit 10; }
loaded() { grep -q "^$1 " /proc/modules; }
if ! loaded wmt_drv; then
    log "insmod wmt_drv"
    insmod "$KDIR/wmt_drv.ko" || { log "insmod wmt_drv failed"; exit 11; }
    usleep 250000
fi
if [ -x /usr/bin/wmt_loader ]; then
    log "running wmt_loader"
    /usr/bin/wmt_loader >/dev/null 2>&1
fi
for m in wmt_chrdev_wifi wmt_cdev_bt wlan_drv_gen4m; do
    if ! loaded "$m"; then
        log "insmod $m"
        insmod "$KDIR/$m.ko" || { log "insmod $m failed"; exit 12; }
        usleep 250000
    fi
done
if ! pidof wmt_launcher >/dev/null 2>&1; then
    log "starting wmt_launcher"
    setsid /usr/bin/wmt_launcher -p /lib/firmware >/dev/null 2>&1 </dev/null &
    sleep 3
fi
WIFI_WAS_POWERED=0
if [ -e /sys/class/net/wlan0 ] && ifconfig wlan0 2>/dev/null | grep -q UP; then WIFI_WAS_POWERED=1; fi
if [ "$WIFI_WAS_POWERED" = 0 ]; then
    log "chip power-on handshake"
    echo "0xDB9DB9" > /proc/driver/wmt_dbg
    echo "7 9 0" > /proc/driver/wmt_dbg
    sleep 1
    echo "0xDB9DB9" > /proc/driver/wmt_dbg
    echo "7 9 1" > /proc/driver/wmt_dbg
    echo 1 > /dev/wmtWifi
    WE_POWERED_WIFI=1
fi
]])
    end
    add('log "BluedroidManager1.On"')
    add(Bluez.cmd.on .. " >/dev/null || log 'On() returned an error'")
    add('log "Powered=true"')
    add([[i=0
while :; do
    ]] .. Bluez.cmd.power_on .. [[ >/dev/null 2>&1
    if ]] .. Bluez.cmd.get_powered .. [[ 2>/dev/null | grep -q "boolean true"; then break; fi
    i=$((i+1))
    [ $i -ge 15 ] && { log "adapter did not power on"; exit 20; }
    sleep 1
done
log "adapter powered"]])
    if cold then
        add([[if [ "${WE_POWERED_WIFI:-0}" = 1 ] && ! pidof wpa_supplicant >/dev/null 2>&1; then
    log "Wi-Fi function off again"
    echo 0 > /dev/wmtWifi
fi]])
    end
    add("exit 0")
    return table.concat(s, "\n")
end

function Stack.turnOffScript()
    return table.concat({
        Bluez.cmd.power_off .. " >/dev/null 2>&1",
        Bluez.cmd.off .. " >/dev/null 2>&1",
        "exit 0",
    }, "\n")
end

return Stack
