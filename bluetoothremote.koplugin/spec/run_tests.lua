-- Unit tests for the pure modules (btr_press, btr_bluez, btr_popup).
-- Run with:  luajit spec/run_tests.lua   (from the plugin folder)
package.path = "./?.lua;" .. package.path

local PressDetector = require("btr_press")
local Bluez = require("btr_bluez")

local passed, failed = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL: " .. name .. "\n   " .. tostring(err))
    end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. " expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
end
local function same(list, expected)
    eq(#list, #expected, "length")
    for i = 1, #expected do eq(list[i], expected[i], "item " .. i) end
end

-- helper: detector with a given set of assigned kinds for key 115
local function mk(kinds)
    local fired = {}
    local det = PressDetector.new{
        long_time = 0.8, double_window = 0.35,
        has_action = function(code, kind) return code == 115 and kinds[kind] == true end,
        on_action = function(code, kind) table.insert(fired, kind) end,
    }
    return det, fired
end

-- Press detector -------------------------------------------------------------

test("short only: fires on press, release does nothing", function()
    local det, fired = mk{ short = true }
    det:feed(115, 1, 10.0)
    same(fired, { "short" })
    det:feed(115, 0, 10.15)
    det:tick(11)
    same(fired, { "short" })
end)

test("autorepeat is ignored", function()
    local det, fired = mk{ short = true }
    det:feed(115, 1, 10.0)
    det:feed(115, 2, 10.3)
    det:feed(115, 2, 10.4)
    det:feed(115, 0, 10.5)
    same(fired, { "short" })
end)

test("two separate presses = two actions (no doubling)", function()
    local det, fired = mk{ short = true }
    det:feed(115, 1, 0); det:feed(115, 0, 0.15)
    det:feed(115, 1, 2.39); det:feed(115, 0, 2.53)
    same(fired, { "short", "short" })
end)

test("short+long: quick press fires short on release", function()
    local det, fired = mk{ short = true, long = true }
    det:feed(115, 1, 0)
    det:tick(0.1)
    same(fired, {})
    det:feed(115, 0, 0.15)
    same(fired, { "short" })
end)

test("short+long: hold fires long while held, release ignored", function()
    local det, fired = mk{ short = true, long = true }
    det:feed(115, 1, 0)
    det:tick(0.5); same(fired, {})
    det:tick(0.85); same(fired, { "long" })
    det:tick(1.5); same(fired, { "long" })
    det:feed(115, 0, 1.95)
    same(fired, { "long" })
end)

test("short+long: long detected on release if tick was late", function()
    local det, fired = mk{ short = true, long = true }
    det:feed(115, 1, 0)
    det:feed(115, 0, 1.2)
    same(fired, { "long" })
end)

test("short+double: single press waits for window then short", function()
    local det, fired = mk{ short = true, double = true }
    det:feed(115, 1, 0); det:feed(115, 0, 0.15)
    det:tick(0.3); same(fired, {})
    det:tick(0.55); same(fired, { "short" })
end)

test("short+double: two quick presses = one double", function()
    local det, fired = mk{ short = true, double = true }
    det:feed(115, 1, 0); det:feed(115, 0, 0.12)
    det:feed(115, 1, 0.3)
    same(fired, { "double" })
    det:feed(115, 0, 0.42)
    det:tick(1.0)
    same(fired, { "double" })
end)

test("short+double: second press after window = two shorts", function()
    local det, fired = mk{ short = true, double = true }
    det:feed(115, 1, 0); det:feed(115, 0, 0.12)
    det:feed(115, 1, 0.6) -- tick never ran: window (ends 0.47) expired
    same(fired, { "short" })
    det:feed(115, 0, 0.7)
    det:tick(1.2)
    same(fired, { "short", "short" })
end)

test("all three kinds", function()
    local det, fired = mk{ short = true, long = true, double = true }
    -- long
    det:feed(115, 1, 0); det:tick(0.9); det:feed(115, 0, 1.0)
    -- double
    det:feed(115, 1, 3); det:feed(115, 0, 3.1); det:feed(115, 1, 3.3); det:feed(115, 0, 3.4)
    -- short
    det:feed(115, 1, 6); det:feed(115, 0, 6.1); det:tick(6.5)
    same(fired, { "long", "double", "short" })
end)

test("release without press is ignored", function()
    local det, fired = mk{ short = true, long = true }
    det:feed(115, 0, 1)
    det:tick(5)
    same(fired, {})
end)

test("unmapped key does nothing", function()
    local det, fired = mk{}
    det:feed(28, 1, 0); det:feed(28, 0, 0.1); det:tick(2)
    -- key 28 has no action at all -> detector still reports "short" (caller ignores it)
    same(fired, { "short" })
end)

test("isBusy while waiting", function()
    local det = mk{ short = true, double = true }
    eq(det:isBusy(), false)
    det:feed(115, 1, 0)
    eq(det:isBusy(), true)
    det:feed(115, 0, 0.1)
    eq(det:isBusy(), true)
    det:tick(1)
    eq(det:isBusy(), false)
end)

-- Bluez parsing -----------------------------------------------------------------

local MANAGED = [[
method return time=1733520000.1 sender=:1.1 -> destination=:1.33 serial=5 reply_serial=2
   array [
      dict entry(
         object path "/org/bluez/hci0"
         array [
            dict entry(
               string "org.bluez.Adapter1"
               array [
                  dict entry(
                     string "Name"
                     variant                         string "Kobo Clara BW"
                  )
                  dict entry(
                     string "Powered"
                     variant                         boolean true
                  )
               ]
            )
         ]
      )
      dict entry(
         object path "/org/bluez/hci0/dev_13_17_20_00_D9_88"
         array [
            dict entry(
               string "org.bluez.Device1"
               array [
                  dict entry(
                     string "Adapter"
                     variant                         object path "/org/bluez/hci0"
                  )
                  dict entry(
                     string "Address"
                     variant                         string "13:17:20:00:D9:88"
                  )
                  dict entry(
                     string "Paired"
                     variant                         boolean true
                  )
                  dict entry(
                     string "Name"
                     variant                         string "Selfie"
                  )
                  dict entry(
                     string "Connected"
                     variant                         boolean true
                  )
                  dict entry(
                     string "RSSI"
                     variant                         int16 -61
                  )
                  dict entry(
                     string "UUIDs"
                     variant                         array [
                           string "00001124-0000-1000-8000-00805f9b34fb"
                        ]
                  )
                  dict entry(
                     string "Trusted"
                     variant                         boolean false
                  )
               ]
            )
         ]
      )
      dict entry(
         object path "/org/bluez/hci0/dev_5E_39_45_53_93_7D"
         array [
            dict entry(
               string "org.bluez.Device1"
               array [
                  dict entry(
                     string "Name"
                     variant                         string ""
                  )
                  dict entry(
                     string "Paired"
                     variant                         boolean false
                  )
               ]
            )
         ]
      )
   ]
]]

test("parseManagedObjects: devices and properties", function()
    local devs = Bluez.parseManagedObjects(MANAGED)
    eq(#devs, 2, "device count")
    local d = devs[1]
    eq(d.path, "/org/bluez/hci0/dev_13_17_20_00_D9_88")
    eq(d.address, "13:17:20:00:D9:88")
    eq(d.name, "Selfie")
    eq(d.paired, true)
    eq(d.connected, true)
    eq(d.trusted, false)
    eq(d.rssi, -61)
    local e = devs[2]
    eq(e.address, "5E:39:45:53:93:7D")
    eq(e.name, "")
    eq(e.paired, false)
end)

test("parseManagedObjects: empty/nil input", function()
    eq(#Bluez.parseManagedObjects(nil), 0)
    eq(#Bluez.parseManagedObjects(""), 0)
end)

test("parseBoolean", function()
    eq(Bluez.parseBoolean("method return ...\n   variant       boolean true\n"), true)
    eq(Bluez.parseBoolean("   variant       boolean false"), false)
    eq(Bluez.parseBoolean("Error org.freedesktop.DBus.Error.ServiceUnknown: x"), nil)
end)

test("parseError", function()
    eq(Bluez.parseError("Error org.bluez.Error.AlreadyConnected: already connected"), "AlreadyConnected")
    eq(Bluez.parseError("Error org.freedesktop.DBus.Error.NoReply: timeout"), "org.freedesktop.DBus.Error.NoReply")
    eq(Bluez.parseError("method return"), nil)
end)

test("pathFromAddress / validation", function()
    eq(Bluez.pathFromAddress("13:17:20:00:d9:88"), "/org/bluez/hci0/dev_13_17_20_00_D9_88")
    eq(Bluez.pathFromAddress("13:17:20:00:D9"), nil)
    eq(Bluez.pathFromAddress("13:17:20:00:D9:88; rm -rf /"), nil)
    eq(Bluez.isValidDevicePath("/org/bluez/hci0/dev_13_17_20_00_D9_88"), true)
    eq(Bluez.isValidDevicePath("/org/bluez/hci0/dev_13; reboot"), false)
end)

test("addressMatchesUniq (reversed on this kernel)", function()
    eq(Bluez.addressMatchesUniq("13:17:20:00:D9:88", "88:D9:00:20:17:13"), true)
    eq(Bluez.addressMatchesUniq("13:17:20:00:D9:88", "13:17:20:00:d9:88"), true)
    eq(Bluez.addressMatchesUniq("13:17:20:00:D9:88", "88:D9:00:20:17:14"), false)
    eq(Bluez.addressMatchesUniq("13:17:20:00:D9:88", ""), false)
end)

-- Pop-up dismissal (issue #1) ----------------------------------------------------

local Popup = require("btr_popup")

-- Minimal copy of KOReader's Widget:extend / new metatable scheme.
local Widget = {}
function Widget:extend(o) o = o or {}; setmetatable(o, self); self.__index = self; return o end
function Widget:new(o) return self:extend(o) end

local InfoMessage = Widget:extend{ dismissable = true }
function InfoMessage:onAnyKeyPressed()
    self.closed = true
    if self.readonly ~= true then return true end
end
local DictQuickLookup = Widget:extend{}
function DictQuickLookup:onClose() self.closed = true return true end
local FootnoteWidget = Widget:extend{}
function FootnoteWidget:onClose() self.closed = true return true end
local TouchMenu = Widget:extend{}
function TouchMenu:closeMenu() self.closed = true end
local ButtonDialog = Widget:extend{}
function ButtonDialog:onClose() self.closed = true return true end
local ConfirmBox = Widget:extend{}
local SubInfo = InfoMessage:extend{}

local current_highlight_dialog
local M = Popup.makeMatchers({
    InfoMessage = InfoMessage, DictQuickLookup = DictQuickLookup,
    FootnoteWidget = FootnoteWidget, TouchMenu = TouchMenu,
}, function() return current_highlight_dialog end)
local ALL = { info = true, dict = true, footnote = true, menu = true, highlight = true }

local function stack(...)
    local s = {}
    for i, w in ipairs({ ... }) do s[i] = { widget = w } end
    return s
end
local function kindOf(st, enabled)
    local w, m = Popup.find(st, M, enabled or ALL)
    return w, m and m.id
end

test("popup: info message on top", function()
    local msg = InfoMessage:new{}
    local w, id = kindOf(stack(Widget:new{}, msg))
    eq(w, msg); eq(id, "info")
end)

test("popup: subclass of InfoMessage counts", function()
    local msg = SubInfo:new{}
    eq(kindOf(stack(Widget:new{}, msg)), msg)
end)

test("popup: dictionary, footnote", function()
    local d, f = DictQuickLookup:new{}, FootnoteWidget:new{}
    local _, id1 = kindOf(stack(Widget:new{}, d)); eq(id1, "dict")
    local _, id2 = kindOf(stack(Widget:new{}, f)); eq(id2, "footnote")
end)

test("popup: top menu inside its container", function()
    local menu = TouchMenu:new{}
    local container = Widget:new{ [1] = menu }
    local w, id = kindOf(stack(Widget:new{}, container))
    eq(w, container); eq(id, "menu")
    local m; w, m = Popup.find(stack(container), M, ALL)
    eq(Popup.close(w, m), true); eq(menu.closed, true)
end)

test("popup: only the reader's own highlight menu", function()
    local hd, other = ButtonDialog:new{}, ButtonDialog:new{}
    current_highlight_dialog = hd
    local _, id = kindOf(stack(Widget:new{}, hd)); eq(id, "highlight")
    eq(kindOf(stack(Widget:new{}, other)), nil)
    current_highlight_dialog = nil
    eq(kindOf(stack(Widget:new{}, hd)), nil)
end)

test("popup: ConfirmBox on top is never closed", function()
    eq(kindOf(stack(Widget:new{}, InfoMessage:new{}, ConfirmBox:new{})), nil)
end)

test("popup: plain reader on top -> nothing", function()
    eq(kindOf(stack(Widget:new{})), nil)
end)

test("popup: non-dismissable InfoMessage is skipped", function()
    eq(kindOf(stack(Widget:new{}, InfoMessage:new{ dismissable = false })), nil)
end)

test("popup: disabled kind is not closed", function()
    local d = DictQuickLookup:new{}
    eq(kindOf(stack(Widget:new{}, d), { info = true }), nil)
    eq(kindOf(stack(Widget:new{}, d), function(id) return id == "dict" end), d)
end)

test("popup: toasts and invisible widgets are looked through", function()
    local msg = InfoMessage:new{}
    local toast = Widget:new{ toast = true }
    local invisible = InfoMessage:new{ invisible = true }
    eq(kindOf(stack(Widget:new{}, msg, invisible, toast)), msg)
end)

test("popup: empty/nil stack", function()
    eq(Popup.find({}, M, ALL), nil)
    eq(Popup.find(nil, M, ALL), nil)
end)

test("popup: close consumes press, readonly lets it through", function()
    local a = InfoMessage:new{}
    local _, m = Popup.find(stack(a), M, ALL)
    eq(Popup.close(a, m), true); eq(a.closed, true)
    local b = InfoMessage:new{ readonly = true }
    eq(Popup.close(b, m), false); eq(b.closed, true)
end)

test("popup: a failing close is reported, not raised", function()
    local broken = { id = "x", close = function() error("boom") end }
    local consumed, err = Popup.close({}, broken)
    eq(consumed, false); eq(err ~= nil, true)
end)

test("popup: missing KOReader class never matches", function()
    local m2 = Popup.makeMatchers({ InfoMessage = InfoMessage }, nil)
    eq(Popup.find(stack(DictQuickLookup:new{}), m2, ALL), nil)
end)

print(string.format("%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
