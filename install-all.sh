#!/usr/bin/env bash
# One-shot setup: patched SLSsteam + me3 + ticket + launcher.
#
#   curl -fsSL https://raw.githubusercontent.com/sausrau82hj/slsteam-moon/bootstrap-setup/install-all.sh | bash
#
# What it automates
#   1. SLSsteam from this fork's release (upstream luatools-moon installer, source
#      repo swapped) -- including Lumen and the LuaTools plugin.
#   2. me3, if it is not already on PATH.
#   3. ~/.config/SLSsteam/cache/ticket_0.yaml, derived from the logged-in client.
#   4. Launcher: ~/.local/bin/me3-profile + an application/x-me3 handler.
#
# What still needs a human
#   * A Steam login (the client ticket only exists afterwards).
#   * Adding games to the library and installing them (LuaTools / Steam UI).
#   * Restarting Steam after the install (the script offers to do it).
set -uo pipefail

FORK_REPO="sausrau82hj/slsteam-moon"
INSTALLER_URL="https://raw.githubusercontent.com/swwayps/luatools-moon/main/install.sh"
ME3_TARBALL="https://github.com/garyttierney/me3/releases/latest/download/me3-linux-amd64.tar.gz"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

say()  { printf '\033[36m→\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '\033[33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY" = 1 ]; then printf '  [dry-run] %s\n' "$*"; else "$@"; fi; }

# ── preflight ───────────────────────────────────────────────────────────────
[ "$(uname -m)" = x86_64 ] || die "x86_64 only"
command -v curl >/dev/null || die "curl is required"
command -v python3 >/dev/null || die "python3 is required"

glibc_minor=$(ldd --version 2>/dev/null | head -1 | sed -n 's/.* //p' | cut -d. -f2)
glibc_minor=${glibc_minor:-0}
NEED_SOURCE=0
if [ "$glibc_minor" -lt 38 ] 2>/dev/null; then
    NEED_SOURCE=1
    warn "glibc 2.$glibc_minor < 2.38: the prebuilt asset will not load on this host."
fi

# ── 1. SLSsteam stack ───────────────────────────────────────────────────────
if [ "$NEED_SOURCE" = 1 ]; then
    say "building SLSsteam from source (needs gcc/make/pkgconf/curl/openssl dev headers)"
    for t in g++ make pkg-config; do command -v "$t" >/dev/null || die "missing build tool: $t"; done
    build_dir=$(mktemp -d)
    run git clone --depth 1 -b ticket-source-appid-0 "https://github.com/$FORK_REPO" "$build_dir/slsm"
    run make -C "$build_dir/slsm" -j"$(nproc)"
    run mkdir -p "$HOME/.local/share/SLSsteam"
    run cp "$build_dir/slsm/bin/SLSsteam.so" "$HOME/.local/share/SLSsteam/SLSsteam.so"
    ok "SLSsteam.so built and installed (source build)"
else
    say "installing the stack via the upstream luatools-moon installer (SLS_REPO -> $FORK_REPO)"
    if [ "$DRY" = 1 ]; then
        printf '  [dry-run] curl -fsSL %s | sed s/SLS_REPO=.../ | bash\n' "$INSTALLER_URL"
    else
        curl -fsSL "$INSTALLER_URL" \
          | sed "s#^SLS_REPO=\"swwayps/slsteam-moon\"#SLS_REPO=\"$FORK_REPO\"#" \
          | bash
    fi
fi

# ── 2. me3 ──────────────────────────────────────────────────────────────────
if command -v me3 >/dev/null 2>&1; then
    ok "me3 already present: $(command -v me3)"
else
    say "installing me3"
    tmp=$(mktemp -d)
    run curl -fsSL -o "$tmp/me3.tgz" "$ME3_TARBALL"
    run tar xf "$tmp/me3.tgz" -C "$tmp"
    ( cd "$tmp" && [ -x ./install-user.sh ] && run ./install-user.sh ) || warn "me3 installer returned non-zero"
fi

# ── 3. client ticket ────────────────────────────────────────────────────────
write_ticket() {
    local vdf
    vdf=$(ls -t "$HOME"/.local/share/Steam/userdata/*/config/localconfig.vdf 2>/dev/null | head -1)
    [ -n "$vdf" ] || { warn "no localconfig.vdf yet — log in to Steam once, then re-run this step"; return 1; }
    python3 - "$vdf" <<'PY'
import base64, os, re, sys
t = open(sys.argv[1], "r", errors="ignore").read()
m = re.search(r'"apptickets"\s*\{(.*?)\n\t\}', t, re.S)
if not m:
    sys.exit("no apptickets block yet (Steam has not finished a login)")
tk = {int(a.group(1)): bytes.fromhex(a.group(2))
      for a in re.finditer(r'"(\d+)"\s+"([0-9a-fA-F]+)"', m.group(1))}
if 0 not in tk:
    sys.exit("no appid-0 ticket yet (log in to Steam, then retry)")
src = tk[0]
steam_id = int.from_bytes(src[8:16], "little")   # kSteamIdOffset
if not steam_id:
    sys.exit("ticket carries no steamId")
out = os.path.expanduser("~/.config/SLSsteam/cache/ticket_0.yaml")
os.makedirs(os.path.dirname(out), exist_ok=True)
open(out, "w").write(f"steamId: {steam_id}\n" + "ticket: " + base64.b64encode(src).decode() + "\n")
print(f"wrote {out} ({len(src)} bytes, steamId={steam_id}, appid@16={int.from_bytes(src[16:20],'little')})")
PY
}
say "writing the SLSsteam source ticket"
run write_ticket || warn "ticket not written — the patched derivation will report 'no usable ownership ticket'"

# ── 4. launcher ─────────────────────────────────────────────────────────────
say "installing the .me3 launcher"
run mkdir -p "$HOME/.local/bin" "$HOME/.local/share/applications"
if [ "$DRY" = 0 ]; then
    cat > "$HOME/.local/bin/me3-profile" <<'SH'
#!/bin/bash
set -uo pipefail
PROFILE="${1:-}"
[ -n "$PROFILE" ] && [ -f "$PROFILE" ] || { echo "usage: me3-profile <profile.me3>" >&2; exit 1; }
exec me3 launch -p "$(readlink -f "$PROFILE")"
SH
    chmod +x "$HOME/.local/bin/me3-profile"
    cat > "$HOME/.local/share/applications/me3-profile.desktop" <<SH
[Desktop Entry]
Type=Application
Version=1.0
Name=me3 profile
Comment=Launch a game with this me3 profile
Exec=$HOME/.local/bin/me3-profile %f
Icon=applications-games
Terminal=false
MimeType=application/x-me3;
Categories=Game;
SH
    update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
    gio mime application/x-me3 me3-profile.desktop >/dev/null 2>&1 || true
fi

echo
ok "done"
cat <<EOF

Next steps (the parts that need you):
  1. Restart Steam so it loads the new SLSsteam:
       steam -shutdown ; sleep 5 ; steam &
  2. Log in once, then re-run just this script if the ticket step was skipped.
  3. Add the game via LuaTools, install it from Steam.
  4. Write a profile (profileVersion = "v1", [[supports]] game = "ds3", [[packages]] ...)
     and double-click it, or:  me3 launch -p /path/to/game.me3

Check a launch:
  grep -a 'ownership ticket' ~/.SLSsteam.log | tail -2
  expected: "served local-cache-derived ownership ticket for app=<id> physical=S+4 logical=S"
EOF
