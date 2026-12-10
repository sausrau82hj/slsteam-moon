#!/usr/bin/env bash
# One-screen report for a Linux + SLSsteam + me3 setup. Nothing secret is printed:
# the ticket is summarised by size/steamId/appid only, never dumped.
#
#   curl -fsSL https://raw.githubusercontent.com/sausrau82hj/slsteam-moon/bootstrap-setup/diagnose.sh | bash
#   ... | bash -s -- /path/to/game.exe      # also checks that exe for SteamStub
set -uo pipefail

STOCK_SHA="2d91eaf8180afa88a69565923189efd8cdd6f9e3d106a4adcd85b0902a87e6d8"
SHA_311="eecb4a35ecd02f0e55c09f21d4905d41276e2aeceba46351f738b56935472c24"
SHA_312="54947f939b2640032a9e0577d5dadde49770bb03fbc422518e4f870b89158a57"
SLS_DIR="$HOME/.local/share/SLSsteam"
SO="$SLS_DIR/SLSsteam.so"

echo "== system"
echo "distro : $(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME")"
echo "kernel : $(uname -r) / $(uname -m)"
echo "glibc  : $(ldd --version 2>/dev/null | head -1 | awk '{print $NF}')   (prebuilt asset needs >= 2.38)"
command -v steam >/dev/null && echo "steam  : $(command -v steam)" || echo "steam  : NOT in PATH"
command -v me3   >/dev/null && echo "me3    : $(me3 --version 2>&1 | head -1)" || echo "me3    : NOT installed"

echo
echo "== SLSsteam library"
if [ -f "$SO" ]; then
    sz=$(stat -c %s "$SO"); sh=$(sha256sum "$SO" | cut -d' ' -f1)
    echo "size   : $sz"
    echo "sha256 : $sh"
    case "$sh" in
        "$SHA_312")   echo "verdict: PATCHED build v3.1.2 (multi-source ticket derivation)" ;;
        "$SHA_311")   echo "verdict: PATCHED build v3.1.1 (appid-0 only; upgrade recommended)" ;;
        "$STOCK_SHA") echo "verdict: STOCK upstream build -- the patch is NOT installed" ;;
        *)            echo "verdict: unknown build (neither patched nor stock)" ;;
    esac
    echo "date   : $(stat -c %y "$SO")"
else
    echo "missing: $SO"
fi

echo
echo "== is SLSsteam actually injected into Steam?"
found=0
for p in $(pgrep -x steam 2>/dev/null); do
    n=$(grep -c SLSsteam "/proc/$p/maps" 2>/dev/null || echo 0)
    if [ "${n:-0}" -gt 0 ]; then found=1; echo "pid $p: SLSsteam mapped ($n regions)"; fi
done
[ "$found" = 0 ] && echo "no running Steam process has SLSsteam mapped (Steam not started via the SLSsteam wrapper, or not restarted since the install)"

echo
echo "== source ticket"
T="$HOME/.config/SLSsteam/cache/ticket_0.yaml"
if [ -f "$T" ]; then
    echo "file   : $T ($(stat -c %s "$T") bytes, $(stat -c %y "$T"))"
    python3 - "$T" <<'PY'
import base64, sys
raw = dict(l.split(": ", 1) for l in open(sys.argv[1]).read().strip().splitlines() if ": " in l)
try:
    b = base64.b64decode(raw["ticket"])
    print(f"decoded: {len(b)} bytes, steamId={int.from_bytes(b[8:16],'little')}, appid@16={int.from_bytes(b[16:20],'little')}")
except Exception as e:
    print("decode failed:", e)
PY
else
    echo "missing: $T  -> launches will log 'no usable ownership ticket'"
fi

echo
echo "== client ConfigStore (apptickets keys)"
vdf=$(ls -t "$HOME"/.local/share/Steam/userdata/*/config/localconfig.vdf 2>/dev/null | head -1)
if [ -n "$vdf" ]; then
    echo "vdf    : $vdf"
    python3 - "$vdf" <<'PY'
import re, sys
t = open(sys.argv[1], errors="ignore").read()
m = re.search(r'"apptickets"\s*\{(.*?)\n\t\}', t, re.S)
if not m:
    print("apptickets: block absent (Steam has never completed a login here)")
else:
    keys = [a.group(1) for a in re.finditer(r'"(\d+)"\s+"[0-9a-fA-F]+"', m.group(1))]
    print("apptickets: keys =", ", ".join(keys) or "(empty)")
PY
else
    echo "no localconfig.vdf found (Steam never logged in as this user)"
fi

echo
echo "== last ticket events (SLSsteam log)"
if [ -f "$HOME/.SLSsteam.log" ]; then
    grep -aE 'Reading ticket|ownership ticket|no usable|unusable local source' "$HOME/.SLSsteam.log" | tail -6
else
    echo "no ~/.SLSsteam.log (LogLevel must be >= 1 and Steam started via the wrapper)"
fi

echo
echo "== managed apps (stplug-in)"
ls -1 "$HOME/.local/share/Steam/config/stplug-in" 2>/dev/null | sed 's/\.lua$//' | paste -sd' ' - || echo "(none)"

if [ "${1:-}" != "" ] && [ -f "$1" ]; then
    echo
    echo "== SteamStub check: $1"
    python3 - "$1" <<'PY'
import struct, sys
p = sys.argv[1]
h = open(p, "rb").read(4096)
e = struct.unpack_from("<I", h, 0x3C)[0]
n = struct.unpack_from("<H", h, e + 6)[0]
o = struct.unpack_from("<H", h, e + 0x14)[0]
b = e + 0x18 + o
names = [h[b + i*40: b + i*40 + 8].rstrip(b"\0").decode("latin1") for i in range(n)]
print("sections:", " ".join(names))
print("verdict :", "SteamStub present (.bind)" if ".bind" in names else
      ("SteamStub v2 (VLV)" if h[0x40:0x44] == b"VLV\0" else "no SteamStub"))
PY
fi
