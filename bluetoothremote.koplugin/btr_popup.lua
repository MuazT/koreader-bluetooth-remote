--[[--
"Remote button closes pop-ups" (issue #1).

The remote is read exclusively by this plugin, so KOReader never sees its
presses and none of its "a key press closes this" behaviour applies. This
module re-creates it for a fixed, user-selectable list of pop-up kinds.

Yes/No boxes (ConfirmBox, MultiConfirmBox) and other button dialogs are never
in that list on purpose: decisions must not be made by a stray remote press.

The matching logic is pure Lua; KOReader classes are passed in, so it can be
unit tested.
--]]

local Popup = {}

--- Pop-up kinds, in menu order. `default` = on when the feature is enabled.
Popup.KINDS = {
    { id = "info",      default = true }, -- InfoMessage ("Saved", errors, …)
    { id = "dict",      default = true }, -- dictionary and Wikipedia look-up
    { id = "footnote",  default = true }, -- footnote pop-up
    { id = "menu",      default = true }, -- the top menu (☰)
    { id = "highlight", default = true }, -- highlight / text-selection menu
}

--- Whether `obj` is an instance of `class` or of a subclass.
--- KOReader widgets use metatable inheritance (Widget:extend/new).
function Popup.isInstanceOf(obj, class)
    if type(obj) ~= "table" or type(class) ~= "table" then return false end
    local mt = getmetatable(obj)
    local guard = 0
    while mt and guard < 50 do
        if mt == class then return true end
        mt = getmetatable(mt)
        guard = guard + 1
    end
    return false
end

--- Build the kind matchers.
--- @param classes table { InfoMessage, DictQuickLookup, FootnoteWidget, TouchMenu } (any may be nil)
--- @param get_highlight_dialog function returning the reader's current highlight menu (or nil)
--- @return table list of { id, match(w), close(w) -> consumed }
function Popup.makeMatchers(classes, get_highlight_dialog)
    local function inst(cls) return function(w) return Popup.isInstanceOf(w, cls) end end
    return {
        {
            id = "info",
            match = function(w) return Popup.isInstanceOf(w, classes.InfoMessage) and w.dismissable ~= false end,
            close = function(w)
                -- Same as a hardware key in KOReader (InfoMessage.onAnyKeyPressed == onTapClose).
                -- A `readonly` InfoMessage closes but lets the press through.
                local fn = w.onAnyKeyPressed or w.onTapClose
                return fn(w) == true
            end,
        },
        {
            id = "dict",
            match = inst(classes.DictQuickLookup),
            close = function(w) w:onClose() return true end,
        },
        {
            id = "footnote",
            match = inst(classes.FootnoteWidget),
            close = function(w) w:onClose() return true end,
        },
        {
            id = "menu",
            -- The reader/file-browser menu is a container window holding a TouchMenu.
            match = function(w)
                return Popup.isInstanceOf(w, classes.TouchMenu)
                    or (type(w[1]) == "table" and Popup.isInstanceOf(w[1], classes.TouchMenu))
            end,
            close = function(w)
                local menu = Popup.isInstanceOf(w, classes.TouchMenu) and w or w[1]
                menu:closeMenu() -- same as tapping outside the menu
                return true
            end,
        },
        {
            id = "highlight",
            -- Only the reader's own highlight menu, not every ButtonDialog.
            match = function(w)
                local hd = get_highlight_dialog and get_highlight_dialog()
                return hd ~= nil and w == hd
            end,
            close = function(w) w:onClose() return true end, -- runs tap_close_callback (clears selection)
        },
    }
end

--- Find the pop-up a remote press should close.
--- Only the topmost real window counts (invisible widgets and toasts are looked
--- through, as KOReader never lets those consume input).
--- @param window_stack table UIManager._window_stack (entries { widget = ... })
--- @param matchers table from makeMatchers
--- @param enabled table|function kind id -> boolean
--- @return widget, matcher  or nil
function Popup.find(window_stack, matchers, enabled)
    if type(window_stack) ~= "table" then return nil end
    local is_on = type(enabled) == "function" and enabled or function(id) return enabled and enabled[id] end
    for i = #window_stack, 1, -1 do
        local entry = window_stack[i]
        local w = type(entry) == "table" and entry.widget
        if type(w) == "table" and not w.invisible and not w.toast then
            for _, m in ipairs(matchers) do
                if is_on(m.id) and m.match(w) then return w, m end
            end
            return nil
        end
    end
    return nil
end

--- Close it. Returns true if the press was consumed.
function Popup.close(w, matcher)
    local ok, consumed = pcall(matcher.close, w)
    if not ok then return false, consumed end
    return consumed
end

return Popup
