--[[--
Bluetooth Remote for KOReader on MediaTek Kobos (Clara BW / Colour, Libra Colour, Elipsa 2E).

* Bluetooth on/off without touching Wi-Fi
* Scan / pair / connect / forget devices
* Learn a remote button, then map short / long / double press to any KOReader action
* Turns Bluetooth off when the device sleeps and back on (reconnecting) on wake
* Adds a Bluetooth toggle to SimpleUI's quick-settings bar (if SimpleUI is installed)

@module koplugin.bluetoothremote
--]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local SpinWidget = require("ui/widget/spinwidget")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local Input = require("btr_input")
local Service = require("btr_service")
local Stack = require("btr_stack")

local SIMPLEUI_ACTION_ID = "bluetoothremote_toggle"
local SCAN_SECONDS = 15

local BluetoothRemote = WidgetContainer:extend{
    name = "bluetoothremote",
    is_doc_only = false,
}

-- Helpers -----------------------------------------------------------------------

local function toast(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout or 2 })
end

local function deviceLabel(dev)
    local name = dev.name ~= "" and dev.name or _("(no name)")
    return string.format("%s  [%s]", name, dev.address)
end

-- Refresh SimpleUI's widgets after the Bluetooth state changed.
local function refreshSimpleUI()
    local fm = require("apps/filemanager/filemanager").instance
    local sui = fm and fm.simpleui
    if sui and sui._rebuildAllNavbars then pcall(sui._rebuildAllNavbars, sui) end
    local ScreenEngine = package.loaded["engines/sui_screen_engine"]
    if ScreenEngine and ScreenEngine.refreshAllLiveImmediate then
        pcall(ScreenEngine.refreshAllLiveImmediate, false)
    end
end

--- Toggle Bluetooth with on-screen feedback. `done` is called when finished.
local function toggleBluetooth(done)
    if Service:isBusy() then
        toast(_("Bluetooth is busy, please wait…"))
        return
    end
    if Service:isOn() then
        Service:turnOff(function()
            toast(_("Bluetooth off"), 1)
            if done then done() end
        end)
    else
        local msg = InfoMessage:new{
            text = Stack.isLoaded() and _("Turning Bluetooth on…")
                or _("Turning Bluetooth on…\n(first time since boot: loading radio drivers, this takes ~10 s)"),
        }
        UIManager:show(msg)
        Service:turnOn(function(ok)
            UIManager:close(msg)
            if ok then
                local remote = Service:getRemote()
                toast(remote and T(_("Bluetooth on. Waiting for %1…"), remote.name ~= "" and remote.name or remote.address)
                    or _("Bluetooth on. Pair a remote in Devices."), 2)
            else
                UIManager:show(InfoMessage:new{
                    text = _("Could not turn Bluetooth on.\nSee Bluetooth → Diagnostics → Recent log."),
                })
            end
            if done then done() end
        end)
    end
end

-- Plugin lifecycle -------------------------------------------------------------------

function BluetoothRemote:init()
    if not Stack.isSupportedDevice() then
        logger.info("BTRemote: not a MediaTek Kobo, plugin inactive")
        return
    end
    self.supported = true
    Service:init()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    self:registerSimpleUI()
    self.state_listener = function()
        refreshSimpleUI()
    end
    Service:addListener(self.state_listener)
end

function BluetoothRemote:onDispatcherRegisterActions()
    Dispatcher:registerAction("bluetoothremote_toggle",
        { category = "none", event = "BluetoothRemoteToggle", title = _("Toggle Bluetooth"), general = true })
    Dispatcher:registerAction("bluetoothremote_on",
        { category = "none", event = "BluetoothRemoteOn", title = _("Bluetooth on"), general = true })
    Dispatcher:registerAction("bluetoothremote_off",
        { category = "none", event = "BluetoothRemoteOff", title = _("Bluetooth off"), general = true })
end

function BluetoothRemote:onBluetoothRemoteToggle() toggleBluetooth() return true end
function BluetoothRemote:onBluetoothRemoteOn() if not Service:isOn() then toggleBluetooth() end return true end
function BluetoothRemote:onBluetoothRemoteOff() if Service:isOn() then toggleBluetooth() end return true end

function BluetoothRemote:onSuspend()
    if self.supported then Service:onSuspend() end
end

function BluetoothRemote:onResume()
    if self.supported then Service:onResume() end
end

function BluetoothRemote:onFlushSettings()
    if self.supported then Service:flushIfUpdated() end
end

function BluetoothRemote:onCloseWidget()
    if not self.supported then return end
    Service:flushIfUpdated()
    if self.state_listener then Service:removeListener(self.state_listener) end
end

-- SimpleUI integration ---------------------------------------------------------

function BluetoothRemote:registerSimpleUI()
    local QA = package.loaded["features/sui_quickactions"]
    if not QA then
        local ok, mod = pcall(require, "features/sui_quickactions")
        QA = ok and type(mod) == "table" and mod or nil
    end
    if not QA or type(QA.register) ~= "function" then return end
    local ok, err = pcall(QA.register, {
        id = SIMPLEUI_ACTION_ID,
        label = _("Bluetooth"),
        icon = self.path .. "/icons/bluetooth.svg",
        is_active = function()
            return Service.state == "on" or Service.state == "turning_on"
        end,
        is_in_place = true,
        execute = function()
            toggleBluetooth(refreshSimpleUI)
            refreshSimpleUI()
        end,
    })
    if not ok then logger.warn("BTRemote: SimpleUI registration failed:", err) end
end

-- Menu ------------------------------------------------------------------------------

function BluetoothRemote:addToMainMenu(menu_items)
    menu_items.bluetooth_remote = {
        text = _("Bluetooth"),
        sorting_hint = "network",
        sub_item_table_func = function() return self:getMainMenu() end,
    }
end

function BluetoothRemote:getMainMenu()
    return {
        {
            text_func = function()
                return T(_("Bluetooth: %1"), Service:statusText())
            end,
            checked_func = function() return Service:isOn() end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                toggleBluetooth(function()
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end)
            end,
        },
        {
            text = _("Connect remote now"),
            enabled_func = function() return Service:isOn() and Service:getRemote() ~= nil end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                if Service:isConnected() then
                    toast(_("The remote is already connected."))
                    return
                end
                toast(_("Connecting… (pressing the remote's button also wakes it up)"), 3)
                Service:connectRemote(function(ok, err)
                    if not ok then
                        toast(T(_("Could not connect: %1"), err or "?"), 4)
                    end
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end)
            end,
            separator = true,
        },
        {
            text = _("Devices"),
            sub_item_table_func = function() return self:getDevicesMenu() end,
        },
        {
            text = _("Buttons"),
            sub_item_table_func = function() return self:getButtonsMenu() end,
            separator = true,
        },
        {
            text = _("Turn Bluetooth back on after sleep"),
            help_text = _("Bluetooth is always turned off when the device goes to sleep. With this on, it's turned back on at wake and the remote reconnects."),
            checked_func = function() return Service:isAutoResume() end,
            callback = function() Service:toggleAutoResume() end,
        },
        {
            text = _("Diagnostics"),
            sub_item_table_func = function() return self:getDiagnosticsMenu() end,
        },
    }
end

-- Devices -----------------------------------------------------------------------------

function BluetoothRemote:getDevicesMenu()
    local items = {}
    local remote = Service:getRemote()
    table.insert(items, {
        text_func = function()
            local r = Service:getRemote()
            return r and T(_("Remote: %1"), r.name ~= "" and r.name or r.address) or _("Remote: none")
        end,
        enabled = false,
    })
    table.insert(items, {
        text = T(_("Scan for new devices (%1 s)"), SCAN_SECONDS),
        enabled_func = function() return Service:isOn() end,
        callback = function() self:scanAndPair() end,
        separator = true,
    })
    if not Service:isOn() then
        table.insert(items, { text = _("Turn Bluetooth on to see paired devices"), enabled = false })
        return items
    end
    local devices = Service:getDevices()
    local any = false
    for __, dev in ipairs(devices) do
        if dev.paired then
            any = true
            local is_remote = remote and remote.address == dev.address
            table.insert(items, {
                text = deviceLabel(dev) .. (dev.connected and "  ✓" or ""),
                checked_func = function()
                    local r = Service:getRemote()
                    return r ~= nil and r.address == dev.address
                end,
                sub_item_table = self:getDeviceMenu(dev, is_remote),
            })
        end
    end
    if not any then
        table.insert(items, { text = _("No paired devices"), enabled = false })
    end
    return items
end

function BluetoothRemote:getDeviceMenu(dev)
    return {
        {
            text = _("Use as my remote"),
            checked_func = function()
                local r = Service:getRemote()
                return r ~= nil and r.address == dev.address
            end,
            callback = function()
                Service:setRemote(dev.address, dev.name)
                Service:connectRemote()
                toast(T(_("%1 is now your remote."), dev.name ~= "" and dev.name or dev.address))
            end,
        },
        {
            text = _("Connect"),
            callback = function()
                Service:setRemote(dev.address, dev.name)
                Service:connectRemote(function(ok, err)
                    toast(ok and _("Connected.") or T(_("Could not connect: %1"), err or "?"))
                end)
            end,
        },
        {
            text = _("Disconnect"),
            callback = function()
                Service:disconnectDevice(dev, function(ok, err)
                    toast(ok and _("Disconnected.") or T(_("Could not disconnect: %1"), err or "?"))
                end)
            end,
        },
        {
            text = _("Forget (unpair)"),
            callback = function()
                UIManager:show(ConfirmBox:new{
                    text = T(_("Forget %1?\nYou'll need to pair it again to use it."), deviceLabel(dev)),
                    ok_text = _("Forget"),
                    ok_callback = function()
                        Service:removeDevice(dev, function(ok, err)
                            toast(ok and _("Device forgotten.") or T(_("Could not remove: %1"), err or "?"))
                        end)
                    end,
                })
            end,
        },
    }
end

function BluetoothRemote:scanAndPair()
    local msg = InfoMessage:new{
        text = T(_("Scanning for %1 seconds…\nPut your remote in pairing mode now."), SCAN_SECONDS),
        dismissable = false,
    }
    UIManager:show(msg)
    Service:scan(SCAN_SECONDS, function(devices)
        UIManager:close(msg)
        -- Named devices first, then by signal strength.
        table.sort(devices, function(a, b)
            if (a.name ~= "") ~= (b.name ~= "") then return a.name ~= "" end
            return (a.rssi or -127) > (b.rssi or -127)
        end)
        if #devices == 0 then
            toast(_("No devices found. Make sure the remote is in pairing mode and try again."), 4)
            return
        end
        local buttons = {}
        local dialog
        for i, dev in ipairs(devices) do
            if i > 12 then break end
            local label = deviceLabel(dev) .. (dev.paired and _("  (paired)") or "")
            table.insert(buttons, { {
                text = label,
                align = "left",
                callback = function()
                    UIManager:close(dialog)
                    self:confirmPair(dev)
                end,
            } })
        end
        table.insert(buttons, { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } })
        dialog = ButtonDialog:new{
            title = _("Select your remote"),
            buttons = buttons,
        }
        UIManager:show(dialog)
    end)
end

function BluetoothRemote:confirmPair(dev)
    UIManager:show(ConfirmBox:new{
        text = T(_("Pair with %1 and use it as your remote?"), deviceLabel(dev)),
        ok_text = _("Pair"),
        ok_callback = function()
            local msg = InfoMessage:new{ text = _("Pairing…"), dismissable = false }
            UIManager:show(msg)
            Service:pairAndUse(dev, function(ok, err)
                UIManager:close(msg)
                if ok then
                    toast(_("Paired and connected.\nNext: Bluetooth → Buttons → Learn a new button."), 4)
                else
                    UIManager:show(InfoMessage:new{
                        text = T(_("Pairing or connecting failed: %1\nIf the device was paired, it may connect when you press its button."), err or "?"),
                    })
                end
            end)
        end,
    })
end

-- Buttons ------------------------------------------------------------------------------

local KIND_TITLES = {
    short = _("Short press"),
    long = _("Long press"),
    double = _("Double press"),
}

function BluetoothRemote:getButtonsMenu()
    local items = {
        {
            text = _("Learn a new button…"),
            keep_menu_open = true,
            callback = function(touchmenu_instance) self:learnButton(touchmenu_instance) end,
            separator = true,
        },
    }
    local keys = Service:getKeys()
    local codes = {}
    for code in pairs(keys) do table.insert(codes, code) end
    table.sort(codes)
    for __, code in ipairs(codes) do
        table.insert(items, {
            text = Input.keyName(code),
            sub_item_table_func = function() return self:getKeyMenu(code) end,
        })
    end
    if #codes == 0 then
        table.insert(items, { text = _("No buttons learned yet"), enabled = false })
    end
    items[#items].separator = true
    table.insert(items, {
        text = _("Remote button closes pop-ups"),
        checked_func = function() return Service:isDismissPopups() end,
        sub_item_table_func = function() return self:getPopupsMenu() end,
    })
    table.insert(items, {
        text_func = function()
            return T(_("Long-press time: %1 s"), string.format("%.2f", Service:getLongTime()))
        end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            UIManager:show(SpinWidget:new{
                title_text = _("Long-press time"),
                info_text = _("Hold the button at least this long for a long press."),
                value = Service:getLongTime(),
                value_min = 0.3, value_max = 3, value_step = 0.05, value_hold_step = 0.25,
                precision = "%.2f", unit = "s",
                default_value = 0.8,
                callback = function(spin)
                    Service:setLongTime(spin.value)
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
            })
        end,
    })
    table.insert(items, {
        text_func = function()
            return T(_("Double-press window: %1 s"), string.format("%.2f", Service:getDoubleWindow()))
        end,
        help_text = _("Max time between two presses to count as a double press. Only used when a double-press action is set; a single press then waits this long before acting."),
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            UIManager:show(SpinWidget:new{
                title_text = _("Double-press window"),
                value = Service:getDoubleWindow(),
                value_min = 0.15, value_max = 1, value_step = 0.05, value_hold_step = 0.1,
                precision = "%.2f", unit = "s",
                default_value = 0.35,
                callback = function(spin)
                    Service:setDoubleWindow(spin.value)
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
            })
        end,
    })
    return items
end

local POPUP_KIND_TITLES = {
    info = _("Message pop-ups"),
    dict = _("Dictionary and Wikipedia"),
    footnote = _("Footnotes"),
    menu = _("Top menu"),
    highlight = _("Highlight menu"),
}

function BluetoothRemote:getPopupsMenu()
    local Popup = require("btr_popup")
    local items = {
        {
            text = _("Enabled"),
            help_text = _("When one of the pop-ups below is on screen, a remote press closes it (like tapping outside it) instead of running the button's action. Yes/No questions are never answered by the remote."),
            checked_func = function() return Service:isDismissPopups() end,
            callback = function() Service:toggleDismissPopups() end,
            separator = true,
        },
    }
    for __, kind in ipairs(Popup.KINDS) do
        local id = kind.id
        table.insert(items, {
            text = POPUP_KIND_TITLES[id] or id,
            enabled_func = function() return Service:isDismissPopups() end,
            checked_func = function() return Service:isDismissKind(id) end,
            callback = function() Service:toggleDismissKind(id) end,
        })
    end
    return items
end

function BluetoothRemote:getKeyMenu(code)
    local keys = Service:getKeys()
    local items = {}
    for __, kind in ipairs({ "short", "long", "double" }) do
        table.insert(items, {
            text_func = function()
                local k = Service:getKeys()[code]
                local actions = k and k[kind]
                return T("%1: %2", KIND_TITLES[kind],
                    Service.countActions(actions) > 0 and Dispatcher:menuTextFunc(actions) or _("nothing"))
            end,
            sub_item_table_func = function()
                local sub = {}
                local k = Service:getKeys()[code]
                if not k then return sub end
                k[kind] = k[kind] or {}
                Dispatcher:addSubMenu(Service, sub, k, kind)
                return sub
            end,
        })
    end
    items[#items].separator = true
    table.insert(items, {
        text = _("Remove this button"),
        callback = function(touchmenu_instance)
            UIManager:show(ConfirmBox:new{
                text = T(_("Remove %1 and its actions?"), Input.keyName(code)),
                ok_text = _("Remove"),
                ok_callback = function()
                    Service:removeKey(code)
                    if touchmenu_instance then touchmenu_instance:backToUpperMenu() end
                end,
            })
        end,
    })
    if keys[code] == nil then return {} end
    return items
end

function BluetoothRemote:learnButton(touchmenu_instance)
    if not Service:isOn() then
        toast(_("Turn Bluetooth on first."))
        return
    end
    if not Service:isConnected() then
        toast(_("The remote isn't connected yet. Press its button once to wake it, then try again."), 4)
        return
    end
    local msg
    msg = InfoMessage:new{
        text = _("Press the remote button you want to set up…\n(waiting 20 s)"),
        dismiss_callback = function() Service:cancelLearning() end,
    }
    UIManager:show(msg)
    Service:startLearning(function(code)
        UIManager:close(msg)
        if not code then
            toast(_("No button press received."))
            return
        end
        local is_new = Service:addKey(code)
        if is_new then
            UIManager:show(InfoMessage:new{
                text = T(_("Learned: %1\n\nDefaults: short press = next page, long press = previous page.\nChange them in Buttons → %1."), Input.keyName(code)),
            })
        else
            toast(T(_("%1 is already set up."), Input.keyName(code)))
        end
        if touchmenu_instance then touchmenu_instance:updateItems() end
    end, 20)
end

-- Diagnostics ---------------------------------------------------------------------------

function BluetoothRemote:getDiagnosticsMenu()
    return {
        {
            text = _("Status details"),
            callback = function()
                local lines = {
                    T(_("Bluetooth: %1"), Service:statusText()),
                    "",
                    _("Radio driver stack:"),
                    Stack.describe(),
                    "",
                    _("Bluetooth input devices:"),
                }
                local devs = Input.listBluetoothDevices()
                if #devs == 0 then table.insert(lines, "  " .. _("none")) end
                for __, d in ipairs(devs) do
                    local open = Service.readers[d.path]
                    table.insert(lines, string.format("  %s  %s  %s%s", d.path, d.name, d.uniq,
                        open and (open.grabbed and "  [in use, exclusive]" or "  [in use]") or ""))
                end
                local remote = Service:getRemote()
                table.insert(lines, "")
                table.insert(lines, T(_("Saved remote: %1"), remote and (remote.name .. " " .. remote.address) or _("none")))
                if Service.last_key then
                    table.insert(lines, T(_("Last button: %1 (%2)"), Input.keyName(Service.last_key.code), Service.last_key.kind))
                end
                UIManager:show(TextViewer:new{
                    title = _("Bluetooth status"),
                    text = table.concat(lines, "\n"),
                })
            end,
        },
        {
            text = _("Recent log"),
            callback = function()
                UIManager:show(TextViewer:new{
                    title = _("Bluetooth log"),
                    text = #Service.log_lines > 0 and table.concat(Service.log_lines, "\n") or _("(empty)"),
                })
            end,
        },
    }
end

return BluetoothRemote
