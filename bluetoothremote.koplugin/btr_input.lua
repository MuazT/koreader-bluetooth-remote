--[[--
Reads key events straight from the remote's /dev/input/eventN, separately from
KOReader's own input handling.

The device is opened with EVIOCGRAB (exclusive access), so no other reader
(KOReader core, the ExternalKeyboard plugin, another Bluetooth plugin…) gets
the same key press. That's what makes double page turns impossible.
--]]

local bit = require("bit")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Bluez = require("btr_bluez")

require("ffi/posix_h")
require("ffi/linux_input_h")
pcall(ffi.cdef, "int ioctl(int, unsigned long, ...);")

local C = ffi.C

local EV_KEY = 1
local EVENT_SIZE = ffi.sizeof("struct input_event")
local BATCH = 16

local Input = {}
Input.__index = Input

local function readLine(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*l")
    f:close()
    return s
end

--- List Bluetooth HID input devices: { path, name, uniq }.
--- Bluetooth HID nodes are created through uhid; built-in Kobo inputs aren't.
function Input.listBluetoothDevices()
    local list = {}
    local ok, iter, state = pcall(lfs.dir, "/sys/class/input")
    if not ok then return list end
    for entry in iter, state do
        local n = entry:match("^event(%d+)$")
        if n then
            local sys = "/sys/class/input/" .. entry
            local target = lfs.symlinkattributes(sys, "target") or ""
            if target:match("uhid") then
                table.insert(list, {
                    path = "/dev/input/" .. entry,
                    name = readLine(sys .. "/device/name") or "",
                    uniq = readLine(sys .. "/device/uniq") or "",
                    num = tonumber(n),
                })
            end
        end
    end
    table.sort(list, function(a, b) return a.num < b.num end)
    return list
end

--- Find the input node(s) of a given remote. Matches by address, then by name.
--- If address and name are both nil, returns every Bluetooth input node.
function Input.findDevices(address, name)
    local all = Input.listBluetoothDevices()
    if not address and not name then return all end
    local matched = {}
    for _, d in ipairs(all) do
        if address and Bluez.addressMatchesUniq(address, d.uniq) then table.insert(matched, d) end
    end
    if #matched == 0 and name and name ~= "" then
        for _, d in ipairs(all) do
            if d.name == name then table.insert(matched, d) end
        end
    end
    return matched
end

--- Open a device. Returns an Input object or nil, err.
function Input.open(path)
    local fd = C.open(path, bit.bor(C.O_RDONLY, C.O_NONBLOCK, C.O_CLOEXEC))
    if fd < 0 then
        return nil, "open failed: " .. ffi.string(C.strerror(ffi.errno()))
    end
    local grabbed = C.ioctl(fd, C.EVIOCGRAB, ffi.cast("int", 1)) == 0
    if not grabbed then
        logger.warn("BTRemote: EVIOCGRAB failed on", path, "- continuing without exclusive access")
    end
    local self = setmetatable({
        fd = fd,
        path = path,
        grabbed = grabbed,
        buf = ffi.new("struct input_event[?]", BATCH),
    }, Input)
    logger.info("BTRemote: opened", path, "fd", fd, "grabbed", grabbed)
    return self
end

function Input:close()
    if self.fd and self.fd >= 0 then
        if self.grabbed then C.ioctl(self.fd, C.EVIOCGRAB, ffi.cast("int", 0)) end
        C.close(self.fd)
        logger.info("BTRemote: closed", self.path)
    end
    self.fd = nil
end

--- Read all pending events. Calls on_key(code, value, t_seconds) for EV_KEY.
--- Returns false if the device is gone (disconnected), true otherwise.
function Input:drain(on_key)
    if not self.fd then return false end
    while true do
        local n = C.read(self.fd, self.buf, EVENT_SIZE * BATCH)
        if n < 0 then
            local err = ffi.errno()
            if err == C.EAGAIN then return true end
            if err == C.EINTR then -- retry
            else
                logger.info("BTRemote: read error", err, "on", self.path, "- treating as disconnected")
                return false
            end
        elseif n == 0 then
            return false
        else
            local count = math.floor(tonumber(n) / EVENT_SIZE)
            for i = 0, count - 1 do
                local ev = self.buf[i]
                if ev.type == EV_KEY then
                    local t = tonumber(ev.time.tv_sec) + tonumber(ev.time.tv_usec) / 1e6
                    on_key(tonumber(ev.code), tonumber(ev.value), t)
                end
            end
            if count < BATCH then return true end
        end
    end
end

--- Current time on the same clock as the event timestamps (CLOCK_REALTIME).
function Input.now()
    local time = require("ui/time")
    return time.to_s(time.realtime())
end

-- Friendly names for common key codes (for menus).
Input.KEY_NAMES = {
    [28] = "Enter", [57] = "Space", [103] = "Up", [105] = "Left", [106] = "Right", [108] = "Down",
    [104] = "Page Up", [109] = "Page Down", [113] = "Mute", [114] = "Volume Down", [115] = "Volume Up",
    [116] = "Power", [139] = "Menu", [158] = "Back", [159] = "Forward", [163] = "Next track",
    [164] = "Play/Pause", [165] = "Previous track", [172] = "Home",
    [304] = "Button A", [305] = "Button B", [307] = "Button X", [308] = "Button Y",
    [310] = "L", [311] = "R", [312] = "L2", [313] = "R2", [314] = "Select", [315] = "Start",
}

function Input.keyName(code)
    local n = Input.KEY_NAMES[code]
    return n and string.format("%s (%d)", n, code) or string.format("Key %d", code)
end

return Input
