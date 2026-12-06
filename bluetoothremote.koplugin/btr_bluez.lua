--[[--
Talks to Kobo's MediaTek Bluetooth daemon over D-Bus (com.kobo.mtk.bluedroid),
which exposes a BlueZ-like API (org.bluez.Adapter1 / org.bluez.Device1).

IMPORTANT: any D-Bus call to com.kobo.mtk.bluedroid auto-starts the daemon,
so callers must make sure the radio driver stack is loaded first
(see btr_stack.lua) before calling anything here.

The parsing functions are pure Lua (unit tested in spec/).
--]]

local Bluez = {}

Bluez.DEST = "com.kobo.mtk.bluedroid"
Bluez.ADAPTER = "/org/bluez/hci0"

local SEND = "dbus-send --system --print-reply --dest=" .. Bluez.DEST

-- Shell command builders --------------------------------------------------

function Bluez.isValidDevicePath(path)
    return type(path) == "string" and path:match("^/org/bluez/hci0/dev_[%x_]+$") ~= nil
end

function Bluez.pathFromAddress(addr)
    if type(addr) ~= "string" or not addr:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then return nil end
    return Bluez.ADAPTER .. "/dev_" .. addr:upper():gsub(":", "_")
end

local function prop_set(path, iface, name, typ, value)
    return string.format("%s %s org.freedesktop.DBus.Properties.Set string:%s string:%s variant:%s:%s",
        SEND, path, iface, name, typ, value)
end

Bluez.cmd = {
    on = SEND .. " / com.kobo.bluetooth.BluedroidManager1.On",
    off = SEND .. " / com.kobo.bluetooth.BluedroidManager1.Off",
    power_on = prop_set(Bluez.ADAPTER, "org.bluez.Adapter1", "Powered", "boolean", "true"),
    power_off = prop_set(Bluez.ADAPTER, "org.bluez.Adapter1", "Powered", "boolean", "false"),
    get_powered = SEND .. " " .. Bluez.ADAPTER ..
        " org.freedesktop.DBus.Properties.Get string:org.bluez.Adapter1 string:Powered",
    start_discovery = SEND .. " " .. Bluez.ADAPTER .. " org.bluez.Adapter1.StartDiscovery",
    stop_discovery = SEND .. " " .. Bluez.ADAPTER .. " org.bluez.Adapter1.StopDiscovery",
    managed_objects = SEND .. " / org.freedesktop.DBus.ObjectManager.GetManagedObjects",
}

function Bluez.cmdPair(path)
    assert(Bluez.isValidDevicePath(path))
    return "dbus-send --system --print-reply --reply-timeout=40000 --dest=" .. Bluez.DEST ..
        " " .. path .. " org.bluez.Device1.Pair"
end

function Bluez.cmdConnect(path)
    assert(Bluez.isValidDevicePath(path))
    return "dbus-send --system --print-reply --reply-timeout=20000 --dest=" .. Bluez.DEST ..
        " " .. path .. " org.bluez.Device1.Connect"
end

function Bluez.cmdDisconnect(path)
    assert(Bluez.isValidDevicePath(path))
    return SEND .. " " .. path .. " org.bluez.Device1.Disconnect"
end

function Bluez.cmdTrust(path)
    assert(Bluez.isValidDevicePath(path))
    return prop_set(path, "org.bluez.Device1", "Trusted", "boolean", "true")
end

function Bluez.cmdRemove(path)
    assert(Bluez.isValidDevicePath(path))
    return SEND .. " " .. Bluez.ADAPTER .. " org.bluez.Adapter1.RemoveDevice objpath:" .. path
end

function Bluez.cmdDeviceGet(path, prop)
    assert(Bluez.isValidDevicePath(path))
    assert(prop:match("^%a+$"))
    return SEND .. " " .. path .. " org.freedesktop.DBus.Properties.Get string:org.bluez.Device1 string:" .. prop
end

-- Parsers (pure) ------------------------------------------------------------

--- Parse the reply of Properties.Get for a boolean. Returns true/false/nil.
function Bluez.parseBoolean(output)
    if type(output) ~= "string" then return nil end
    local v = output:match("variant%s+boolean%s+(%a+)")
    if v == "true" then return true end
    if v == "false" then return false end
    return nil
end

--- Human-readable error name from a dbus-send failure, e.g. "AlreadyConnected".
function Bluez.parseError(output)
    if type(output) ~= "string" then return nil end
    return output:match("Error org%.bluez%.Error%.(%w+)") or output:match("Error ([%w%.]+)")
end

--- Parse GetManagedObjects output into a list of devices:
--- { path, address, name, paired, trusted, connected, rssi, icon }
function Bluez.parseManagedObjects(output)
    local devices, by_path = {}, {}
    if type(output) ~= "string" then return devices end
    local cur, key
    for line in output:gmatch("[^\n]+") do
        local obj = line:match('^%s*object path "([^"]+)"%s*$')
        if obj then
            key = nil
            if obj:match("^/org/bluez/hci0/dev_[%x_]+$") then
                cur = by_path[obj]
                if not cur then
                    cur = {
                        path = obj,
                        address = obj:match("dev_([%x_]+)$"):gsub("_", ":"),
                        name = "", paired = false, trusted = false, connected = false,
                    }
                    by_path[obj] = cur
                    table.insert(devices, cur)
                end
            else
                -- the adapter itself, or an object path used as a *value*
                -- (e.g. "Adapter" property): only a top-level path resets `cur`
                if obj == Bluez.ADAPTER then cur = nil end
            end
        elseif cur then
            local k = line:match('^%s*string "(%a+)"%s*$')
            if k then
                key = k
            elseif key then
                local typ, val = line:match("^%s*variant%s+(%w+)%s+(.-)%s*$")
                if typ then
                    if typ == "string" then
                        val = val:match('^"(.*)"$') or val
                    end
                    if key == "Name" or key == "Alias" then
                        if key == "Name" or cur.name == "" then cur.name = val end
                    elseif key == "Address" then
                        cur.address = val
                    elseif key == "Paired" then
                        cur.paired = (val == "true")
                    elseif key == "Trusted" then
                        cur.trusted = (val == "true")
                    elseif key == "Connected" then
                        cur.connected = (val == "true")
                    elseif key == "RSSI" then
                        cur.rssi = tonumber(val)
                    elseif key == "Icon" then
                        cur.icon = val
                    end
                    key = nil
                end
            end
        end
    end
    return devices
end

--- Linux exposes a Bluetooth HID device's address in sysfs `uniq`, but on
--- this kernel it's byte-reversed (13:17:20:00:D9:88 -> 88:D9:00:20:17:13).
--- Returns true if `uniq` matches `address` in either order.
function Bluez.addressMatchesUniq(address, uniq)
    if type(address) ~= "string" or type(uniq) ~= "string" then return false end
    local a, u = address:upper(), uniq:upper():gsub("%s+", "")
    if a == u then return true end
    local parts = {}
    for b in a:gmatch("%x%x") do table.insert(parts, 1, b) end
    return table.concat(parts, ":") == u
end

return Bluez
