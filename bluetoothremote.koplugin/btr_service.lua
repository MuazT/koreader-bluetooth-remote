--[[--
Bluetooth Remote service: one shared instance for the whole KOReader session.

KOReader creates a new plugin instance every time you switch between the file
browser and a book, so all real state (Bluetooth on/off, open input devices,
button mappings) lives here instead of in the plugin instance.
--]]

local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local Bluez = require("btr_bluez")
local Input = require("btr_input")
local Popup = require("btr_popup")
local PressDetector = require("btr_press")
local Shell = require("btr_shell")
local Stack = require("btr_stack")

local WATCH_INTERVAL = 2     -- s, looking for the remote's input node
local POLL_INTERVAL = 0.1    -- s, reading key presses while connected
local LOG_SIZE = 60

local Service = {
    initialized = false,
    state = "off",            -- off | turning_on | on | turning_off
    readers = {},             -- path -> Input
    listeners = {},
    log_lines = {},
    updated = false,          -- set by Dispatcher menus when a mapping changes
    resume_wanted = false,
    standby_prevented = false,
    learn = nil,              -- { callback, deadline }
    last_key = nil,
}

-- Logging -----------------------------------------------------------------

function Service:log(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    local line = os.date("%H:%M:%S ") .. table.concat(parts, " ")
    logger.info("BTRemote:", line)
    table.insert(self.log_lines, line)
    if #self.log_lines > LOG_SIZE then table.remove(self.log_lines, 1) end
end

-- Settings ------------------------------------------------------------------

function Service:init()
    if self.initialized then return end
    self.initialized = true
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/bluetoothremote.lua")
    self.detector = PressDetector.new{
        long_time = self:getLongTime(),
        double_window = self:getDoubleWindow(),
        has_action = function(code, kind) return self:hasAction(code, kind) end,
        on_action = function(code, kind) self:runAction(code, kind) end,
    }
    -- KOReader may have been restarted while Bluetooth stayed on.
    if Stack.isSupportedDevice() and Stack.isLoaded() then
        local out = Shell.run(Bluez.cmd.get_powered)
        if Bluez.parseBoolean(out) then
            self:log("Bluetooth already on at startup")
            self:_setState("on")
            self:_preventStandby(true)
            self:_schedule(0.5)
        end
    end
end

function Service:flush()
    if self.settings then self.settings:flush() end
    self.updated = false
end

function Service:flushIfUpdated()
    if self.updated then self:flush() end
end

function Service:getRemote()
    return self.settings:readSetting("remote") -- { address, name } or nil
end

function Service:setRemote(address, name)
    self.settings:saveSetting("remote", { address = address, name = name })
    self:flush()
    self:closeAllReaders()
end

function Service:forgetRemote()
    self.settings:delSetting("remote")
    self:flush()
    self:closeAllReaders()
end

function Service:getKeys()
    local keys = self.settings:readSetting("keys")
    if not keys then
        keys = {}
        self.settings:saveSetting("keys", keys)
    end
    return keys
end

function Service:getLongTime() return self.settings:readSetting("long_time") or 0.8 end
function Service:getDoubleWindow() return self.settings:readSetting("double_window") or 0.35 end

function Service:setLongTime(v)
    self.settings:saveSetting("long_time", v)
    self.detector.long_time = v
    self:flush()
end

function Service:setDoubleWindow(v)
    self.settings:saveSetting("double_window", v)
    self.detector.double_window = v
    self:flush()
end

-- Off by default (issue #1).
function Service:isDismissPopups() return self.settings:isTrue("dismiss_popups") end
function Service:toggleDismissPopups()
    self.settings:saveSetting("dismiss_popups", not self:isDismissPopups())
    self:flush()
end

-- Which pop-up kinds are closed (see btr_popup.lua Popup.KINDS). Missing = kind's default.
function Service:isDismissKind(id)
    local kinds = self.settings:readSetting("dismiss_kinds") or {}
    if kinds[id] ~= nil then return kinds[id] == true end
    for _, k in ipairs(Popup.KINDS) do
        if k.id == id then return k.default end
    end
    return false
end

function Service:toggleDismissKind(id)
    local kinds = self.settings:readSetting("dismiss_kinds") or {}
    kinds[id] = not self:isDismissKind(id)
    self.settings:saveSetting("dismiss_kinds", kinds)
    self:flush()
end

-- KOReader classes are required lazily and only once.
function Service:_popupMatchers()
    if not self._popup_matchers then
        local function opt(path)
            local ok, mod = pcall(require, path)
            return ok and mod or nil
        end
        self._popup_matchers = Popup.makeMatchers({
            InfoMessage = InfoMessage,
            DictQuickLookup = opt("ui/widget/dictquicklookup"),
            FootnoteWidget = opt("ui/widget/footnotewidget"),
            TouchMenu = opt("ui/widget/touchmenu"),
        }, function()
            local ReaderUI = package.loaded["apps/reader/readerui"]
            local ui = ReaderUI and ReaderUI.instance
            return ui and ui.highlight and ui.highlight.highlight_dialog
        end)
    end
    return self._popup_matchers
end

function Service:isAutoResume() return self.settings:nilOrTrue("auto_resume") end
function Service:toggleAutoResume()
    self.settings:saveSetting("auto_resume", not self:isAutoResume())
    self:flush()
end

-- Key mappings ------------------------------------------------------------------

local function countActions(t)
    if type(t) ~= "table" then return 0 end
    local n = 0
    for k in pairs(t) do
        if k ~= "settings" then n = n + 1 end
    end
    return n
end
Service.countActions = countActions

function Service:hasAction(code, kind)
    local k = self:getKeys()[code]
    return k ~= nil and countActions(k[kind]) > 0
end

--- Add a newly learned button with sensible defaults:
--- short = next page, long = previous page, double = nothing.
function Service:addKey(code)
    local keys = self:getKeys()
    if keys[code] then return false end
    keys[code] = {
        short = { page_jmp = 1, settings = { order = { "page_jmp" } } },
        long = { page_jmp = -1, settings = { order = { "page_jmp" } } },
        double = {},
    }
    self:flush()
    return true
end

function Service:removeKey(code)
    self:getKeys()[code] = nil
    self.detector:reset()
    self:flush()
end

function Service:runAction(code, kind)
    self.last_key = { code = code, kind = kind, time = os.time() }
    local k = self:getKeys()[code]
    local actions = k and k[kind]
    self:log("button", Input.keyName(code), kind, "->", countActions(actions) > 0 and Dispatcher:menuTextFunc(actions) or "nothing")
    if countActions(actions) == 0 then return end
    local ok, err = pcall(Dispatcher.execute, Dispatcher, actions, {})
    if not ok then self:log("action error:", err) end
end

-- Learn mode -----------------------------------------------------------------

--- Wait for the next button press on the remote; callback(code) or callback(nil) on timeout.
function Service:startLearning(callback, timeout)
    self.learn = { callback = callback, deadline = os.time() + (timeout or 20) }
    self:_schedule(POLL_INTERVAL)
end

function Service:cancelLearning()
    self.learn = nil
end

-- State / listeners -------------------------------------------------------------

function Service:addListener(fn) self.listeners[fn] = true end
function Service:removeListener(fn) self.listeners[fn] = nil end

function Service:_setState(s)
    if self.state == s then return end
    self.state = s
    for fn in pairs(self.listeners) do pcall(fn, s) end
end

function Service:isOn() return self.state == "on" end
function Service:isBusy() return self.state == "turning_on" or self.state == "turning_off" end

function Service:isConnected()
    return next(self.readers) ~= nil
end

function Service:_preventStandby(on)
    if on and not self.standby_prevented then
        UIManager:preventStandby()
        self.standby_prevented = true
    elseif not on and self.standby_prevented then
        UIManager:allowStandby()
        self.standby_prevented = false
    end
end

function Service:statusText()
    if self.state == "turning_on" then return "Turning on…" end
    if self.state == "turning_off" then return "Turning off…" end
    if self.state == "off" then return "Off" end
    local paths = {}
    for p in pairs(self.readers) do paths[#paths + 1] = p:match("event%d+") end
    local remote = self:getRemote()
    local name = remote and (remote.name ~= "" and remote.name or remote.address) or "remote"
    if #paths > 0 then
        return string.format("On, %s connected", name)
    end
    return string.format("On, waiting for %s", name)
end

-- Bluetooth on / off --------------------------------------------------------------

function Service:turnOn(callback)
    if self.state ~= "off" then
        if callback then callback(self.state == "on") end
        return
    end
    local cold = not Stack.isLoaded()
    self:log("turning on", cold and "(loading radio drivers first)" or "")
    self:_setState("turning_on")
    Shell.runAsync(Stack.turnOnScript(cold), function(ok, out)
        for line in out:gmatch("[^\n]+") do self:log(line) end
        if self.state ~= "turning_on" then return end -- cancelled (e.g. suspend)
        if ok then
            self:_setState("on")
            self:_preventStandby(true)
            self:connectRemote()
            self:_schedule(0.5)
        else
            self:log("turn on failed")
            self:_setState("off")
        end
        if callback then callback(ok, out) end
    end, cold and 60 or 30)
end

function Service:turnOff(callback)
    if self.state == "off" or self.state == "turning_off" then
        if callback then callback(true) end
        return
    end
    self:log("turning off")
    self:closeAllReaders()
    self:_setState("turning_off")
    Shell.runAsync(Stack.turnOffScript(), function(ok, out)
        self:_setState("off")
        self:_preventStandby(false)
        if callback then callback(ok, out) end
    end, 15)
end

function Service:toggle(callback)
    if self.state == "on" then
        self:turnOff(callback)
    elseif self.state == "off" then
        self:turnOn(callback)
    end
end

--- Turn off right now, synchronously (used before suspend: async jobs
--- wouldn't get to run once the device is asleep).
function Service:turnOffNow()
    self:closeAllReaders()
    if Stack.isLoaded() then
        Shell.run(Bluez.cmd.power_off)
        Shell.run(Bluez.cmd.off)
    end
    self:_setState("off")
    self:_preventStandby(false)
end

-- Remote connection ---------------------------------------------------------------

--- Ask the saved remote to connect (most remotes also reconnect by themselves
--- as soon as you press a button).
function Service:connectRemote(callback)
    local remote = self:getRemote()
    local path = remote and Bluez.pathFromAddress(remote.address)
    if not path or self.state ~= "on" then
        if callback then callback(false, "no remote") end
        return
    end
    self:log("connecting to", remote.name or remote.address)
    Shell.runAsync(Bluez.cmdConnect(path), function(ok, out)
        local err = Bluez.parseError(out)
        if ok or err == "AlreadyConnected" then
            self:log("connect: ok", err or "")
            self:_schedule(0.3)
            if callback then callback(true) end
        else
            self:log("connect failed:", err or out)
            if callback then callback(false, err or out) end
        end
    end, 25)
end

function Service:closeAllReaders()
    for path, r in pairs(self.readers) do
        r:close()
        self.readers[path] = nil
    end
    if self.detector then self.detector:reset() end
end

function Service:_openNewReaders()
    local remote = self:getRemote()
    local found = Input.findDevices(remote and remote.address, remote and remote.name)
    for _, d in ipairs(found) do
        if not self.readers[d.path] then
            local r, err = Input.open(d.path)
            if r then
                self.readers[d.path] = r
                self:log("remote input opened:", d.path, d.name)
                for fn in pairs(self.listeners) do pcall(fn, self.state) end
            else
                self:log("cannot open", d.path, err)
            end
        end
    end
end

function Service:_onKey(code, value, t)
    if self.learn then
        if value == 1 then
            local cb = self.learn.callback
            self.learn = nil
            self.swallow_release = code
            self:log("learned", Input.keyName(code))
            UIManager:nextTick(function() cb(code) end)
        end
        return
    end
    -- Issue #1: a press while a pop-up is open closes it, like a tap outside it
    -- (or a hardware key) does in KOReader. Checked on press, so the pop-up closes
    -- instantly and the press can't also count towards a long/double press.
    if value == 1 and self:isDismissPopups() then
        local popup, matcher = Popup.find(UIManager._window_stack, self:_popupMatchers(),
            function(id) return self:isDismissKind(id) end)
        if popup then
            local consumed, err = Popup.close(popup, matcher)
            self:log("button", Input.keyName(code), "closed a pop-up:", matcher.id, err and ("error " .. tostring(err)) or "")
            if consumed then
                self.swallow_release = code
                return
            end
        end
    end
    if value == 0 and self.swallow_release == code then
        self.swallow_release = nil
        return
    end
    self.detector:feed(code, value, t)
end

-- Main loop: polls key events while connected, looks for the remote otherwise.
function Service:_tick()
    self._scheduled = false
    if self.learn and os.time() > self.learn.deadline then
        local cb = self.learn.callback
        self.learn = nil
        pcall(cb, nil)
    end
    if self.state ~= "on" then
        self:closeAllReaders()
        return
    end
    -- Look for (new) input nodes: always while not connected, else every few seconds.
    local now_s = os.time()
    if not next(self.readers) or now_s - (self._last_scan or 0) >= WATCH_INTERVAL then
        self._last_scan = now_s
        self:_openNewReaders()
    end
    local lost = false
    for path, r in pairs(self.readers) do
        local alive = r:drain(function(code, value, t) self:_onKey(code, value, t) end)
        if not alive then
            r:close()
            self.readers[path] = nil
            lost = true
            self:log("remote disconnected:", path)
        end
    end
    if lost then
        self.detector:reset()
        for fn in pairs(self.listeners) do pcall(fn, self.state) end
    end
    self.detector:tick(Input.now())
    self:_schedule(next(self.readers) and POLL_INTERVAL or WATCH_INTERVAL)
end

function Service:_schedule(delay)
    if not self._tick_fn then
        self._tick_fn = function() self:_tick() end
    end
    UIManager:unschedule(self._tick_fn)
    self._scheduled = true
    UIManager:scheduleIn(delay, self._tick_fn)
end

-- Suspend / resume ------------------------------------------------------------------

function Service:onSuspend()
    if self.suspended then return end -- may be delivered more than once
    self.suspended = true
    self:flushIfUpdated()
    self.learn = nil
    if self.state == "on" or self.state == "turning_on" then
        self.resume_wanted = true
        self:log("suspend: turning Bluetooth off")
        self:turnOffNow()
    else
        self.resume_wanted = false
    end
end

function Service:onResume()
    if not self.suspended then return end
    self.suspended = false
    if not self.resume_wanted then return end
    self.resume_wanted = false
    if not self:isAutoResume() then return end
    self:log("resume: turning Bluetooth back on")
    -- If KOReader is restoring Wi-Fi after wake, let it finish first (both use the same chip).
    local NetworkMgr = require("ui/network/manager")
    local waited = 0
    local function go()
        if (NetworkMgr.pending_connection or NetworkMgr.pending_connectivity_check) and waited < 20 then
            waited = waited + 1
            UIManager:scheduleIn(1, go)
            return
        end
        self:turnOn()
    end
    UIManager:scheduleIn(1, go)
end

-- Scanning / pairing ----------------------------------------------------------------

function Service:getDevices()
    if self.state ~= "on" then return {} end
    local out = Shell.run(Bluez.cmd.managed_objects)
    return Bluez.parseManagedObjects(out)
end

--- Scan for `seconds`, then callback(devices).
function Service:scan(seconds, callback)
    if self.state ~= "on" then callback({}) return end
    self:log("scan start")
    Shell.run(Bluez.cmd.start_discovery)
    UIManager:scheduleIn(seconds, function()
        Shell.run(Bluez.cmd.stop_discovery)
        local devices = self:getDevices()
        self:log("scan done,", #devices, "devices")
        callback(devices)
    end)
end

--- Pair + trust + connect a device, and save it as the remote.
function Service:pairAndUse(dev, callback)
    local path = dev.path
    self:log("pairing", dev.name, dev.address)
    local function finish()
        Shell.run(Bluez.cmdTrust(path))
        self:setRemote(dev.address, dev.name)
        self:connectRemote(function(ok, err) callback(ok, err) end)
    end
    if dev.paired then
        finish()
        return
    end
    Shell.runAsync(Bluez.cmdPair(path), function(ok, out)
        local err = Bluez.parseError(out)
        if ok or err == "AlreadyExists" then
            self:log("paired")
            finish()
        else
            self:log("pair failed:", err or out)
            callback(false, err or out)
        end
    end, 45)
end

function Service:disconnectDevice(dev, callback)
    Shell.runAsync(Bluez.cmdDisconnect(dev.path), function(ok, out)
        callback(ok, Bluez.parseError(out))
    end, 15)
end

function Service:removeDevice(dev, callback)
    local remote = self:getRemote()
    if remote and remote.address == dev.address then self:forgetRemote() end
    Shell.runAsync(Bluez.cmdRemove(dev.path), function(ok, out)
        callback(ok, Bluez.parseError(out))
    end, 15)
end

return Service
