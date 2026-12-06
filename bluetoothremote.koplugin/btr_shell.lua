--[[--
Small shell helpers.

* Shell.run(cmd)          -> output, exit_code   (blocking; only for fast commands)
* Shell.runAsync(script, cb, timeout)
      Runs a shell script in the background so KOReader's UI never freezes,
      and calls cb(ok, output, exit_code) when it ends (or times out).

Background jobs live in /tmp (RAM), never on the onboard partition, and close
every inherited file descriptor first, so a daemon started by a job can't keep
the onboard partition busy (that would break USB mass storage).
--]]

local logger = require("logger")

local Shell = {}

Shell.JOB_DIR = "/tmp/bluetoothremote"

local job_counter = 0

--- Quote a string for /bin/sh.
function Shell.quote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

function Shell.run(cmd)
    local handle = io.popen(cmd .. " 2>&1; echo \"__rc=$?\"")
    if not handle then return "", -1 end
    local out = handle:read("*a") or ""
    handle:close()
    local rc = tonumber(out:match("__rc=(%d+)%s*$")) or -1
    out = out:gsub("__rc=%d+%s*$", "")
    return out, rc
end

local function readFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function writeFile(path, content)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(content)
    f:close()
    return true
end

-- Closes every fd > 2 inherited from KOReader (same idea as KOReader's enable-wifi.sh),
-- except the one the shell reads this very script from.
local FD_CLEANUP = [[
__self=$(readlink -f "$0")
for __fd in /proc/$$/fd/*; do
    __id=${__fd##*/}
    [ "$__id" -gt 2 ] 2>/dev/null || continue
    [ -e "$__fd" ] || continue
    __target=$(readlink "$__fd")
    [ "$__target" = "$__self" ] && continue
    case "$__target" in /dev/tty*) continue ;; esac
    eval "exec $__id>&-" 2>/dev/null
done
cd /tmp
]]

--- Run `script` (shell code) in the background.
--- @param script string shell code
--- @param callback function(ok, output, rc) ok = (rc == 0)
--- @param timeout number seconds before giving up (default 30)
--- @param poll number polling interval in seconds (default 0.25)
function Shell.runAsync(script, callback, timeout, poll)
    local UIManager = require("ui/uimanager")
    timeout = timeout or 30
    poll = poll or 0.25
    os.execute("mkdir -p " .. Shell.JOB_DIR)
    job_counter = job_counter + 1
    local base = string.format("%s/job%d_%d", Shell.JOB_DIR, os.time() % 100000, job_counter)
    local sh_file, out_file, rc_file = base .. ".sh", base .. ".out", base .. ".rc"
    local body = FD_CLEANUP .. "(\n" .. script .. "\n)\n" ..
        string.format("echo $? > %s.tmp && mv %s.tmp %s\n", rc_file, rc_file, rc_file)
    if not writeFile(sh_file, body) then
        logger.warn("BTRemote: cannot write job script", sh_file)
        if callback then callback(false, "cannot write job script", -1) end
        return
    end
    os.execute(string.format("sh %s > %s 2>&1 < /dev/null &", sh_file, out_file))

    local waited = 0
    local function check()
        local rc_s = readFile(rc_file)
        if rc_s or waited >= timeout then
            local out = readFile(out_file) or ""
            local rc = tonumber(rc_s and rc_s:match("%d+")) or -1
            os.remove(sh_file); os.remove(out_file); os.remove(rc_file)
            if not rc_s then
                logger.warn("BTRemote: background job timed out after", timeout, "s")
                out = out .. "\n(timed out)"
            end
            if callback then callback(rc == 0, out, rc) end
            return
        end
        waited = waited + poll
        UIManager:scheduleIn(poll, check)
    end
    UIManager:scheduleIn(poll, check)
end

return Shell
