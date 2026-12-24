#!/bin/sh
# Syntax-checks every plugin file and runs the unit tests on a Kobo's own LuaJIT,
# over KOReader's SSH server. Nothing is written on the device: the code is piped on stdin.
#
# Usage: tools/test-on-kobo.sh <kobo-ip> [port]
#   or:  tools/test-on-kobo.sh --bundle > bundle.lua   (just print the bundle)
set -eu
PLUGIN_DIR="$(cd "$(dirname "$0")/../bluetoothremote.koplugin" && pwd)"

bundle() {
    cd "$PLUGIN_DIR"
    echo 'local files = {}'
    for f in *.lua spec/*.lua; do
        printf 'files["%s"] = [==========[' "$f"; cat "$f"; echo ']==========]'
    done
    cat <<'EOF'
local bad = 0
for name, src in pairs(files) do
    local ok, err = loadstring(src, "=" .. name)
    if not ok then bad = bad + 1; print("SYNTAX: " .. err) end
end
print("syntax check:", bad == 0 and "all OK" or (bad .. " file(s) with errors"))
package.preload["btr_press"] = function() return assert(loadstring(files["btr_press.lua"], "=btr_press.lua"))() end
package.preload["btr_bluez"] = function() return assert(loadstring(files["btr_bluez.lua"], "=btr_bluez.lua"))() end
package.preload["btr_popup"] = function() return assert(loadstring(files["btr_popup.lua"], "=btr_popup.lua"))() end
assert(loadstring(files["spec/run_tests.lua"], "=run_tests.lua"))()
EOF
}

if [ "${1:-}" = "--bundle" ]; then bundle; exit 0; fi
[ $# -ge 1 ] || { echo "usage: $0 <kobo-ip> [port] | --bundle" >&2; exit 2; }
bundle | ssh -p "${2:-2222}" "root@$1" /mnt/onboard/.adds/koreader/luajit -
