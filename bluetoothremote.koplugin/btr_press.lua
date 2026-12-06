--[[--
Press-type detector for remote buttons: short / long / double press.

Pure Lua, no KOReader dependencies, so it can be unit tested anywhere.
Times are plain numbers in seconds (any clock, as long as it's the same one
for events and for `tick`).

Usage:
    local det = PressDetector.new{
        long_time = 0.8,       -- hold at least this long for a long press
        double_window = 0.35,  -- max gap between release and next press for a double
        has_action = function(code, kind) return true/false end,
        on_action  = function(code, kind) ... end,  -- kind = "short"|"long"|"double"
    }
    det:feed(code, value, t)   -- value: 1 = press, 0 = release, 2 = autorepeat
    det:tick(now)              -- call periodically (e.g. every 0.1 s)

Rules:
  * If a key has neither a long nor a double action, "short" fires right on
    press (no delay at all).
  * Long press fires as soon as the hold time is reached (while still held),
    so you don't have to guess when to let go.
  * If a double action exists, a short press waits `double_window` after the
    release to see if a second press follows.
  * Autorepeat events (value 2) are ignored: one physical press = one action.
--]]

local PressDetector = {}
PressDetector.__index = PressDetector

function PressDetector.new(opts)
    local self = setmetatable({}, PressDetector)
    self.long_time = opts.long_time or 0.8
    self.double_window = opts.double_window or 0.35
    self.has_action = opts.has_action or function() return true end
    self.on_action = opts.on_action or function() end
    -- per-key state: { down_t, consumed, pending_until }
    self.keys = {}
    return self
end

function PressDetector:_state(code)
    local st = self.keys[code]
    if not st then
        st = {}
        self.keys[code] = st
    end
    return st
end

function PressDetector:_fire(code, kind)
    self.on_action(code, kind)
end

--- Forget all in-flight state (e.g. when the device disconnects).
function PressDetector:reset()
    self.keys = {}
end

--- Whether some key is waiting for a timeout (hold or double window),
--- i.e. whether tick() needs to be called soon.
function PressDetector:isBusy()
    for _, st in pairs(self.keys) do
        if st.down_t or st.pending_until then return true end
    end
    return false
end

function PressDetector:feed(code, value, t)
    if value == 2 then return end -- autorepeat: ignore
    local st = self:_state(code)
    local has_long = self.has_action(code, "long")
    local has_double = self.has_action(code, "double")

    if value == 1 then
        -- A second press inside the double window -> double press.
        if st.pending_until then
            if t <= st.pending_until then
                st.pending_until = nil
                st.down_t = t
                st.consumed = true -- the release of this press does nothing
                self:_fire(code, "double")
                return
            end
            -- Window already over (tick wasn't called in time): flush the short first.
            st.pending_until = nil
            self:_fire(code, "short")
        end
        st.down_t = t
        st.consumed = false
        if not has_long and not has_double then
            -- Nothing to disambiguate: act immediately on press.
            st.consumed = true
            self:_fire(code, "short")
        end
    elseif value == 0 then
        if not st.down_t then return end -- release without press (e.g. after reconnect)
        local held = t - st.down_t
        st.down_t = nil
        if st.consumed then
            st.consumed = false
            return
        end
        if has_long and held >= self.long_time then
            self:_fire(code, "long")
            return
        end
        if has_double then
            st.pending_until = t + self.double_window
        else
            self:_fire(code, "short")
        end
    end
end

function PressDetector:tick(now)
    for code, st in pairs(self.keys) do
        if st.down_t and not st.consumed and self.has_action(code, "long")
                and now - st.down_t >= self.long_time then
            st.consumed = true
            self:_fire(code, "long")
        end
        if st.pending_until and now > st.pending_until then
            st.pending_until = nil
            self:_fire(code, "short")
        end
    end
end

return PressDetector
