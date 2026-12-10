#!/usr/bin/env bash
# One-shot setup: patched SLSsteam + me3 + source ticket + .me3 launcher.
#
#   curl -fsSL https://raw.githubusercontent.com/sausrau82hj/slsteam-moon/bootstrap-setup/install-all.sh | bash
#   ... | bash -s -- --dry-run        # show the plan
#   ... | bash -s -- --with-lumen     # also install Lumen + the LuaTools plugin
#
# The SLSsteam payload comes straight from this fork's release asset, so no
# GitHub API call is involved. The upstream installer resolves assets through
# api.github.com, which allows 60 requests/hour per IP and silently falls back to
# upstream bytes once that budget is gone -- that fallback is what installs a
# stock library and makes the patch look like it "did nothing".
set -uo pipefail

FORK_REPO="sausrau82hj/slsteam-moon"
RELEASE_TAG="${RELEASE_TAG:-v3.1.1-lumen}"
ASSET="slsteam-moon-linux-${RELEASE_TAG#v}.zip"
ASSET_URL="https://github.com/${FORK_REPO}/releases/download/${RELEASE_TAG}/${ASSET}"
UPSTREAM_INSTALLER="https://raw.githubusercontent.com/swwayps/luatools-moon/main/install.sh"
ME3_TARBALL="https://github.com/garyttierney/me3/releases/latest/download/me3-linux-amd64.tar.gz"

DRY=0
WITH_LUMEN=0
for a in "$@"; do
    case "$a" in
        --dry-run)    DRY=1 ;;
        --with-lumen) WITH_LUMEN=1 ;;
        *) printf 'unknown option: %s\n' "$a" >&2; exit 2 ;;
    esac
done

say()  { printf '\033[36m→\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '\033[33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY" = 1 ]; then printf '  [dry-run] %s\n' "$*"; else "$@"; fi; }

# ── preflight ───────────────────────────────────────────────────────────────
[ "$(uname -m)" = x86_64 ] || die "x86_64 only"
for t in curl python3 tar; do command -v "$t" >/dev/null || die "$t is required"; done

glibc_minor=$(ldd --version 2>/dev/null | head -1 | sed -n 's/.* //p' | cut -d. -f2)
glibc_minor=${glibc_minor:-0}
NEED_SOURCE=0
if [ "$glibc_minor" -lt 38 ] 2>/dev/null; then
    NEED_SOURCE=1
    warn "glibc 2.$glibc_minor < 2.38: the prebuilt asset cannot load here; building from source instead"
fi

# ── 1. SLSsteam ─────────────────────────────────────────────────────────────
pkg=""
if [ "$NEED_SOURCE" = 1 ]; then
    for t in g++ make pkg-config git; do command -v "$t" >/dev/null || die "missing build tool: $t"; done
    say "building SLSsteam from source"
    bdir=$(mktemp -d)
    run git clone --depth 1 -b ticket-source-appid-0 "https://github.com/$FORK_REPO" "$bdir/slsm"
    run make -C "$bdir/slsm" -j"$(nproc)"
    run mkdir -p "$HOME/.local/share/SLSsteam"
    run cp "$bdir/slsm/bin/SLSsteam.so" "$HOME/.local/share/SLSsteam/SLSsteam.so"
    ok "SLSsteam.so built from source and installed"
else
    command -v unzip >/dev/null || die "unzip is required"
    say "downloading ${ASSET} (direct asset URL, no API)"
    tdir=$(mktemp -d)
    if [ "$DRY" = 1 ]; then
        printf '  [dry-run] curl -o %s/%s %s\n' "$tdir" "$ASSET" "$ASSET_URL"
        printf '  [dry-run] sha256sum -c, unzip, then bash setup.sh install\n'
    else
        curl -fsSL -o "$tdir/$ASSET" "$ASSET_URL" || die "download failed: $ASSET_URL"
        if curl -fsSL -o "$tdir/$ASSET.sha256" "$ASSET_URL.sha256" 2>/dev/null; then
            ( cd "$tdir" && sha256sum -c "$ASSET.sha256" >/dev/null 2>&1 ) \
                && ok "checksum ok" || die "checksum mismatch"
        else
            warn "no .sha256 sidecar published; continuing unverified"
        fi
        ( cd "$tdir" && unzip -q "$ASSET" ) || die "unzip failed"
        pkg=$(find "$tdir" -maxdepth 1 -type d -name 'slsteam-moon-*' | head -1)
        [ -n "$pkg" ] || die "unexpected archive layout"
        say "running the packaged installer (setup.sh install)"
        ( cd "$pkg" && bash ./setup.sh install ) || die "setup.sh install failed"
        ok "SLSsteam installed ($(stat -c %s "$HOME/.local/share/SLSsteam/SLSsteam.so") bytes)"
    fi
fi

# ── 2. optional upstream stack (Lumen + LuaTools plugin) ────────────────────
if [ "$WITH_LUMEN" = 1 ]; then
    say "installing Lumen + LuaTools via the upstream installer"
    warn "that installer needs api.github.com (60 req/h per IP); it may fall back to upstream bytes"
    if [ "$DRY" = 1 ]; then
        printf '  [dry-run] curl -fsSL %s | bash  (then re-apply our setup.sh install)\n' "$UPSTREAM_INSTALLER"
    else
        curl -fsSL "$UPSTREAM_INSTALLER" | bash \
            || warn "upstream installer returned non-zero; SLSsteam stays as installed above"
        if [ "$NEED_SOURCE" = 0 ] && [ -n "$pkg" ]; then
            ( cd "$pkg" && bash ./setup.sh install ) >/dev/null 2>&1 || true
            ok "re-applied the patched SLSsteam.so after the upstream installer"
        fi
    fi
else
    say "skipping Lumen/LuaTools (pass --with-lumen to include them)"
fi

# ── 3. me3 ──────────────────────────────────────────────────────────────────
if command -v me3 >/dev/null 2>&1; then
    ok "me3 already present: $(command -v me3)"
else
    say "installing me3"
    mdir=$(mktemp -d)
    run curl -fsSL -o "$mdir/me3.tgz" "$ME3_TARBALL"
    run tar xf "$mdir/me3.tgz" -C "$mdir"
    if [ "$DRY" = 0 ]; then
        ( cd "$mdir" && ./install-user.sh ) || warn "me3 install-user.sh returned non-zero"
    fi
fi

# ── 4. source ticket ────────────────────────────────────────────────────────
write_ticket() {
    local vdf
    vdf=$(ls -t "$HOME"/.local/share/Steam/userdata/*/config/localconfig.vdf 2>/dev/null | head -1)
    [ -n "$vdf" ] || { warn "no localconfig.vdf yet — log in to Steam once, then re-run"; return 1; }
    python3 - "$vdf" <<'PY'
import base64, os, re, sys
t = open(sys.argv[1], "r", errors="ignore").read()
m = re.search(r'"apptickets"\s*\{(.*?)\n\t\}', t, re.S)
if not m:
    sys.exit("no apptickets block yet (Steam has not completed a login)")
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
open(out, "w").write(f"steamId: {steam_id}\nticket: " + base64.b64encode(src).decode() + "\n")
print(f"wrote {out} ({len(src)} bytes, steamId={steam_id}, appid@16={int.from_bytes(src[16:20],'little')})")
PY
}
say "writing the SLSsteam source ticket (appid 0)"
run write_ticket || warn "ticket not written — launches will report 'no usable ownership ticket'"

# ── 5. launcher ─────────────────────────────────────────────────────────────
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

Remaining manual steps:
  1. Restart Steam:   steam -shutdown; sleep 5; steam &
  2. Log in once (the app-0 ticket only exists after a login), then re-run this
     script if the ticket step warned above.
  3. Add the game via LuaTools, then install it from Steam.
  4. Drop a profile next to the game and double-click it, or:
       me3 launch -p /path/to/game.me3

Verify a launch:
  grep -a 'ownership ticket' ~/.SLSsteam.log | tail -2
  expected: served local-cache-derived ownership ticket for app=<id> physical=S+4 logical=S
EOF
