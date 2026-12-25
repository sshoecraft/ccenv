#!/bin/bash
# ccenv — install the Claude Code env/harness + overlay system
#
# Core components (installed in this order):
#   settings    — harness knobs in ~/.claude/settings.json
#                 (CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK=1, switchModelsOnFlag=false,
#                  autoCompactEnabled=false, autoMemoryEnabled=false, attribution off)
#   ccproject   — three-layer project awareness skill + global CLAUDE.md snippet
#   gitsync     — SessionStart hook that warns when the repo is out of sync with GitHub
#   ccenvmcp    — stdlib-only MCP shim (foundation; lets the MCP servers run on Python 3.9)
#   ccmemory    — persistent memory MCP server + hooks  (MCP name: ccmemory)
#   ccusage     — context/rate-limit usage MCP + statusline  (MCP name: ccusage)
#   ccloop      — relay-loop wrapper that hands work between sessions
#   ccdirector  — a project-manager session that plans a project's work and
#                 steers worker sessions through it (needs ccloop + ccproject)
#
# Retired in v0.13.0 — no longer part of this bundle:
#   ccprospect, ccinsight
#
# uninstall.sh still knows how to remove both, so a machine carrying an
# older install can be cleaned with the current script.
#
# Overlay system — additional MCP servers and CLAUDE.md fragments are picked up
# from these directories (lowest precedence first):
#
#   /usr/local/ccenv        — system-wide overlay
#   ~/.config/ccenv         — per-user overlay
#   <this script's dir>     — bundled (here)
#
# In any overlay dir, the installer looks for:
#   - CLAUDE.md             → appended to ~/.claude/CLAUDE.md inside a marker
#                             block (re-runs replace the block in place)
#   - <subdir>/pyproject.toml → pip-installed (--user) and registered as an
#                             MCP server (user scope). MCP name defaults to
#                             the subdir name; override via .ccenv-mcp.json:
#                                 {"name": "myname", "command": "bin",
#                                  "args": ["arg1"], "scope": "user"}
#
# Usage:
#   ./install.sh                       # install everything (core + overlays)
#   ./install.sh --skip ccloop         # skip a core component (repeatable)
#   ./install.sh --only ccmemory       # install only listed core components
#   ./install.sh --no-overlays         # skip overlay scanning
#   ./install.sh --check-retired       # report retired-component residue, change nothing
#   ./install.sh --no-retired-cleanup  # leave retired-component residue in place
#   ./install.sh --purge-retired-state # also delete .ccprospect/.ccinsight
#                                        project state dirs (archived first)
#   ./install.sh -h                    # show this help
#
# Retired components (ccprospect, ccinsight) are detected and removed
# automatically when residue is found — see "Retired-component cleanup" below.
# The full uninstall+install dance is not needed for an ordinary upgrade.
#
# Idempotent — re-running is safe. Components with their own installers
# (ccproject/install.sh, ccusage/install.py) are delegated to.

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GLOBAL_CLAUDE_MD="$HOME/.claude/CLAUDE.md"
SKIP=()
ONLY=()
DO_OVERLAYS=1
CHECK_RETIRED_ONLY=0
DO_RETIRED_CLEANUP=1
PURGE_RETIRED_STATE=0

# Components ccenv used to ship and no longer does (retired in v0.13.0). They
# are NOT installed by this script, but a box installed before that release is
# still carrying their wiring — MCP registrations, hooks, skills, packages —
# with nothing in the install path to clean it up. See the retired-cleanup
# section below.
RETIRED_COMPONENTS=(ccprospect ccinsight)

# Dirs scanned for MCP server subdirs (anywhere a subdir with pyproject.toml lives).
MCP_OVERLAY_DIRS=(
    "/usr/local/ccenv"
    "$HOME/.config/ccenv"
    "$SCRIPT_DIR"
)

# Dirs whose CLAUDE.md is merged into ~/.claude/CLAUDE.md as an override.
# Intentionally excludes $SCRIPT_DIR — the bundled CLAUDE.md is the *project*
# doc for working on ccenv itself, not a system-wide directive.
CLAUDE_MD_OVERLAY_DIRS=(
    "/usr/local/ccenv"
    "$HOME/.config/ccenv"
)

# Core subdirs in $SCRIPT_DIR — skipped during overlay scan of the script dir
# (they're already handled explicitly above).
CORE_SUBDIRS=(ccenvmcp ccloop ccmemory ccusage ccproject ccdirector)

while [ $# -gt 0 ]; do
    case "$1" in
        --skip) SKIP+=("$2"); shift 2 ;;
        --only) ONLY+=("$2"); shift 2 ;;
        --no-overlays) DO_OVERLAYS=0; shift ;;
        --check-retired) CHECK_RETIRED_ONLY=1; shift ;;
        --no-retired-cleanup) DO_RETIRED_CLEANUP=0; shift ;;
        --purge-retired-state) PURGE_RETIRED_STATE=1; shift ;;
        -h|--help) sed -n '2,48p' "$0"; exit 0 ;;
        *) echo "unknown flag: $1" >&2; exit 1 ;;
    esac
done

should_install() {
    local name="$1"
    if [ ${#ONLY[@]} -gt 0 ]; then
        for x in "${ONLY[@]}"; do [ "$x" = "$name" ] && return 0; done
        return 1
    fi
    for x in "${SKIP[@]}"; do [ "$x" = "$name" ] && return 1; done
    return 0
}

is_core_subdir() {
    local name="$1"
    for c in "${CORE_SUBDIRS[@]}"; do
        [ "$c" = "$name" ] && return 0
    done
    return 1
}

step() { echo ""; echo "=== [$1] $2 ==="; }
info() { echo "  $*"; }
warn() { echo "  WARNING: $*" >&2; }

# Resolve a bare command name to an absolute path.
#
# `command -v` only finds things on PATH. We temporarily add $USER_BIN
# (~/.local/bin, pinned via PYTHONUSERBASE) to PATH for the duration of
# this script, so this normally succeeds. The fallback to $USER_BIN/$cmd
# covers the edge case where a binary was installed but is not on PATH
# (e.g. another shell with a stale PATH), and registering a bare name is
# the last resort.
resolve_cmd() {
    local cmd="$1"
    local resolved
    resolved=$(command -v "$cmd" 2>/dev/null)
    if [ -n "$resolved" ]; then
        echo "$resolved"
        return
    fi
    if [ -n "$USER_BIN" ] && [ -x "$USER_BIN/$cmd" ]; then
        echo "$USER_BIN/$cmd"
        return
    fi
    warn "command '$cmd' not on PATH and not found in $USER_BIN — registering bare name"
    echo "$cmd"
}

# Check whether an MCP server is already registered (any scope).
mcp_registered() {
    local name="$1"
    claude mcp get "$name" >/dev/null 2>&1
}

# Return the registered "command + args" line for an MCP server, normalized
# so it can be string-compared against the same shape we'd register now.
# `claude mcp get` prints Command: and Args: on separate lines; we glue them
# back together (skipping a blank Args line) to recover the original cmdline.
mcp_current_command() {
    local name="$1"
    claude mcp get "$name" 2>/dev/null | awk -F': *' '
        tolower($1) ~ /^[[:space:]]*command/ { c = $2 }
        tolower($1) ~ /^[[:space:]]*args/    { a = $2 }
        END {
            if (a == "") print c
            else         print c " " a
        }
    '
}

# Register an MCP server at user scope. If it is already registered with a
# command that DIFFERS from what we want, heal the registration by removing
# and re-adding it — otherwise stale bare-name entries stick forever and the
# server never connects.
# Args: name command [args...]
register_mcp() {
    local name="$1"; shift
    if [ "$HAS_CLAUDE" != "1" ]; then
        warn "skipping MCP register for '$name' (claude CLI not on PATH)"
        return
    fi
    local want="$*"
    if mcp_registered "$name"; then
        local have
        have=$(mcp_current_command "$name")
        if [ -n "$have" ] && [ "$have" = "$want" ]; then
            info "MCP $name already registered (command up to date)"
            return
        fi
        info "MCP $name registered with stale command — re-registering"
        info "  was:  ${have:-<unknown>}"
        info "  now:  $want"
        claude mcp remove -s user "$name" >/dev/null 2>&1 || true
    fi
    if claude mcp add -s user "$name" "$@"; then
        info "registered MCP $name"
    else
        warn "failed to register MCP $name — run manually: claude mcp add -s user $name $*"
    fi
}

# Strip alwaysLoad from a user-scoped MCP server's ~/.claude.json entry.
#
# ccenv used to SET this flag on ccmemory (v0.6.0 - v0.13.1). It is removed
# because it was never worth what it cost:
#
# - It does not do what its name says. Decompiled from 2.1.219, alwaysLoad
#   splits servers into two tiers launched in one Promise.all; the flagged
#   tier gets a shared 5000ms deadline and on expiry Claude Code STARTS THE
#   SESSION ANYWAY ("proceeding; background connection continues"). It is a
#   deadline, not a barrier, so it never actually guaranteed the tools were
#   there — which was the entire reason for setting it.
# - On Claude Code driving a NON-Anthropic model through an OpenAI-compatible
#   proxy, the flagged tier's tools do not reach the model's tool surface at
#   all. Measured on a gemma-4-26B trading box: ccmemory (the only flagged
#   server) had 0 successful memory_list calls across 172 sessions spanning
#   three weeks, while ccusage — same bundle, same installer, same box, flag
#   unset — was called in 16 sessions and never once rejected. The tools were
#   not deferred behind ToolSearch either; no deferred-tool reminder ever
#   named them. They were simply absent.
#
# So the flag's upside is a best-effort 5s wait, and its downside is total
# tool loss on an entire class of setup. Not a trade worth making.
#
# This function must STRIP the flag rather than merely stop setting it: every
# box installed since v0.6.0 already carries "alwaysLoad": true in
# ~/.claude.json, and dropping the call alone would leave them all broken.
# Reads ~/.claude.json directly because `claude mcp get` does not surface the
# field. Rewrites through `claude mcp add-json` (claude's own atomic writer,
# safe under concurrent sessions) carrying command/args/env untouched.
# Idempotent: a no-op once the flag is gone.
# Args: name
strip_always_load() {
    local name="$1"
    [ "$HAS_CLAUDE" = "1" ] || return 0
    local merged rc=0
    merged=$(CCENV_MCP_NAME="$name" python3 - <<'PY'
import json, os, sys

name = os.environ["CCENV_MCP_NAME"]
try:
    with open(os.path.expanduser("~/.claude.json"), encoding="utf-8") as fh:
        data = json.load(fh)
except (OSError, ValueError):
    sys.exit(3)                       # unreadable / malformed config
entry = (data.get("mcpServers") or {}).get(name)
if not isinstance(entry, dict):
    sys.exit(4)                       # not registered at user scope
if "alwaysLoad" not in entry:
    sys.exit(0)                       # already clean — nothing to do
out = {k: v for k, v in entry.items() if k != "alwaysLoad"}
print(json.dumps(out))
sys.exit(10)                          # needs update; merged JSON on stdout
PY
    ) || rc=$?
    case "$rc" in
        0)  ;;                        # already clean — stay quiet
        10) # add-json refuses to overwrite an existing entry, so drop and
            # re-add without the flag — the same heal pattern register_mcp
            # uses. claude's JSONC editor keeps the rest of the file intact.
            claude mcp remove -s user "$name" >/dev/null 2>&1 || true
            if claude mcp add-json -s user "$name" "$merged" >/dev/null 2>&1; then
                info "MCP $name: removed legacy alwaysLoad flag"
            else
                warn "failed to strip alwaysLoad from MCP $name (re-run install, or delete the \"alwaysLoad\" key from its ~/.claude.json entry)"
            fi ;;
        4)  ;;                        # not registered — nothing to strip
        *)  warn "could not read ~/.claude.json to check alwaysLoad on $name" ;;
    esac
}

# ----------------------------------------------------------------------------
# Retired-component cleanup
#
# ccprospect and ccinsight were retired in v0.13.0. install.sh no
# longer installs them, but "no longer installs" is not "removes": a box set
# up before that release still has their MCP registrations in ~/.claude.json,
# their hooks in settings.json, their skills and their pip dists. Nothing in
# the install path ever cleaned that up, so the documented upgrade was
# "uninstall everything, then install" — a full teardown of a working box to
# fix residue that, on 99% of upgrades, is not even present.
#
# So: detect the residue, and run the uninstaller ONLY for the components that
# actually have some, ONLY when some exists. A clean box does zero work here.
#
# Detection is read-only and cheap (two JSON reads plus a few stat calls) and
# is exposed on its own as `--check-retired` so the question "do I need to run
# the uninstaller?" can be answered without running anything.
#
# Scope discipline: this NEVER touches a component ccenv currently ships. It
# passes --only for each detected retired component, so the uninstaller can
# only remove those. Project state dirs (.ccprospect/ .ccinsight/)
# are KEPT unless --purge-retired-state is given — deleting a user's data as a
# side effect of an upgrade is not the installer's call, even though the
# uninstaller archives before deleting.
# ----------------------------------------------------------------------------

# Print one "<component><TAB><reasons>" line per retired component that still
# has residue on this box. Empty output = nothing to clean.
retired_residue() {
    CCENV_USER_BIN="$USER_BIN" python3 - "${RETIRED_COMPONENTS[@]}" <<'PYEOF'
import json, os, sys
from pathlib import Path

home = Path.home()
user_bin = Path(os.environ.get("CCENV_USER_BIN") or (home / ".local" / "bin"))
skills_dir = home / ".claude" / "skills"

# component -> (console scripts, skill dirs, MCP server names)
KNOWN = {
    "ccprospect": (["ccprospect"],            ["prospect-integrate"],  ["ccprospect"]),
    "ccinsight":  (["ccinsight"],             ["ccinsight-integrate"], ["ccinsight"]),
}


def load(path):
    try:
        return json.loads(path.read_text())
    except Exception:
        return {}


settings = load(home / ".claude" / "settings.json")
claude_json = load(home / ".claude.json")

hook_exes = set()
for entries in (settings.get("hooks") or {}).values():
    if not isinstance(entries, list):
        continue
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        for hook in entry.get("hooks") or []:
            cmd = hook.get("command") if isinstance(hook, dict) else None
            if isinstance(cmd, str) and cmd.split():
                hook_exes.add(os.path.basename(cmd.split()[0]))

# MCP servers can be registered at user scope or per project; either one is
# residue that keeps a dead server in the tool surface.
mcp_names = set((claude_json.get("mcpServers") or {}).keys())
for project in (claude_json.get("projects") or {}).values():
    if isinstance(project, dict):
        mcp_names.update((project.get("mcpServers") or {}).keys())

try:
    import site
    user_site = Path(site.getusersitepackages())
except Exception:
    user_site = None

for comp in sys.argv[1:]:
    scripts, skills, mcps = KNOWN.get(comp, ([comp], [], [comp]))
    reasons = []
    for script in scripts:
        if (user_bin / script).exists():
            reasons.append("binary " + script)
        if script in hook_exes:
            reasons.append("hook " + script)
    for skill in skills:
        if (skills_dir / skill).is_dir():
            reasons.append("skill " + skill)
    for name in mcps:
        if name in mcp_names:
            reasons.append("MCP " + name)
    if user_site is not None:
        try:
            if any(user_site.glob(comp + "-*.dist-info")):
                reasons.append("pip dist " + comp)
        except Exception:
            pass
    if reasons:
        print(comp + "\t" + ", ".join(sorted(set(reasons))))
PYEOF
}

# Run the uninstaller, scoped to exactly the retired components passed in.
run_retired_cleanup() {
    local residue="$1"
    local args=() comp reasons
    while IFS=$'\t' read -r comp reasons; do
        [ -n "$comp" ] || continue
        info "$comp: $reasons"
        args+=(--only "$comp")
    done <<< "$residue"

    if [ ${#args[@]} -eq 0 ]; then
        return 0
    fi
    if [ ! -f "$SCRIPT_DIR/uninstall.sh" ]; then
        warn "uninstall.sh not found beside install.sh — leaving retired residue in place"
        return 0
    fi

    if [ "$PURGE_RETIRED_STATE" = "1" ]; then
        info "including per-project state dirs (archived to ~/ccenv-uninstall-<stamp>/ first)"
    else
        args+=(--keep-project-data)
    fi

    # -y: this is a scoped, automatic step inside an install the user already
    # invoked; prompting here would stall an otherwise unattended run. The
    # scope is what makes it safe, not the prompt.
    if bash "$SCRIPT_DIR/uninstall.sh" "${args[@]}" -y; then
        info "retired-component cleanup complete"
    else
        warn "retired-component cleanup reported errors — run ./uninstall.sh --only <comp> by hand"
    fi
}

# ----------------------------------------------------------------------------
# Prerequisites
# ----------------------------------------------------------------------------
echo "=== ccenv installer ==="
command -v python3 >/dev/null || { echo "ERROR: python3 required"; exit 1; }
command -v pip3    >/dev/null || { echo "ERROR: pip3 required"; exit 1; }
info "python3: $(python3 --version 2>&1)"
info "pip3:    $(pip3 --version 2>&1 | awk '{print $1, $2}')"

# PEP 668 (Debian 12+, Ubuntu 23.04+, Fedora 38+, Arch, Homebrew Python): these
# ship an EXTERNALLY-MANAGED marker beside the stdlib that makes pip refuse to
# install — INCLUDING `pip install --user` — with
# "error: externally-managed-environment", which trips this script's `set -e`
# before anything installs. Overriding it is safe HERE: ccenv installs
# exclusively with --user into ~/.local and never touches the system
# site-packages the marker protects. We do NOT fall back to pipx (the usual
# PEP 668 answer) because all five components share ONE --user site so the
# ccenvmcp shim is importable across them — pipx's per-app venvs would break
# that. Enable the override only when the marker is actually present AND this
# pip knows the flag (added in the same pip 23.x that enforces PEP 668), so an
# older pip is never handed an option it doesn't understand. Exported here so
# EVERY `pip install --user` below inherits it (component installs, the PEP 621
# toolchain upgrade, native-ext force-reinstalls) with no per-call edits.
EXTERNALLY_MANAGED=$(python3 -c 'import os, sysconfig; print(os.path.join(sysconfig.get_path("stdlib"), "EXTERNALLY-MANAGED"))' 2>/dev/null || true)
if [ -n "$EXTERNALLY_MANAGED" ] && [ -f "$EXTERNALLY_MANAGED" ] \
   && python3 -m pip install --help 2>/dev/null | grep -q -- '--break-system-packages'; then
    export PIP_BREAK_SYSTEM_PACKAGES=1
    info "PEP 668 externally-managed environment — enabling --break-system-packages for --user installs"
fi

# Force pip's `--user` installs to land under ~/.local on every platform.
#
# Without this, pip obeys Python's `sysconfig` user scheme, which on macOS
# with Homebrew Python picks `osx_framework_user` and writes scripts to
# `~/Library/Python/<ver>/bin/` — a path that isn't on default macOS PATH,
# splits the install between Mac and Linux, and breaks every time the user
# upgrades Python (3.14/bin/ -> 3.15/bin/ -> ...). PYTHONUSERBASE overrides
# the scheme and pins `--user` scripts to $PYTHONUSERBASE/bin, so on both
# OSes ccenv binaries end up in ~/.local/bin — which is already on the
# user's PATH (every component creates it as a side effect of `--user` use
# and most distros put it on PATH by default).
#
# This also redirects user-site packages to ~/.local/lib/pythonX.Y/site-packages/
# instead of the platform default, but only commands that run with this env
# variable see them — which is exactly the components we install here.
# Capture whether the user's shell environment already has PYTHONUSERBASE set
# to what we want, BEFORE we override it for this script's subshell. We use
# this at the end to decide whether to print the copy-paste rc snippet.
ORIGINAL_PYTHONUSERBASE="${PYTHONUSERBASE:-}"

# Detect the PLATFORM DEFAULT user-base (what Python's site.py picks when
# PYTHONUSERBASE is unset). On Linux this is already $HOME/.local — so the
# PYTHONUSERBASE override below is a no-op there, and we won't tell the user
# to set anything. On macOS with Homebrew Python it's ~/Library/Python/<ver>,
# which is where our override actually matters and where the runtime needs
# the env var to find packages.
PLATFORM_USER_BASE=$(env -u PYTHONUSERBASE python3 -c 'import site; print(site.USER_BASE)' 2>/dev/null)
PLATFORM_DEFAULTS_TO_LOCAL=0
if [ "$PLATFORM_USER_BASE" = "$HOME/.local" ]; then
    PLATFORM_DEFAULTS_TO_LOCAL=1
fi

export PYTHONUSERBASE="$HOME/.local"
USER_BIN="$PYTHONUSERBASE/bin"
info "user-base: $PYTHONUSERBASE  (PYTHONUSERBASE forced for consistency)"

# --check-retired: answer "do I need to run the uninstaller?" and stop. Placed
# here because it needs USER_BIN and nothing above this point writes anything.
if [ "$CHECK_RETIRED_ONLY" = "1" ]; then
    step "retired components" "checking for residue (read-only)"
    RETIRED_FOUND=$(retired_residue)
    if [ -z "$RETIRED_FOUND" ]; then
        info "none — no uninstall needed"
        exit 0
    fi
    while IFS=$'\t' read -r comp reasons; do
        [ -n "$comp" ] && info "$comp: $reasons"
    done <<< "$RETIRED_FOUND"
    info ""
    info "a normal ./install.sh run will remove these automatically"
    exit 0
fi

# Snapshot the user's real PATH before we augment it, so the verify step
# at the bottom can tell the user accurately whether THEIR shell sees the
# bin dir — not the temporarily-augmented one this script is running in.
ORIGINAL_PATH="$PATH"

# Augment PATH for the duration of this script so `command -v` finds the
# scripts we just installed. We do NOT modify the user's shell rc — that is
# their decision. We warn at the end if $USER_BIN is not on their PATH.
case ":$PATH:" in
    *":$USER_BIN:"*) ;;
    *) export PATH="$USER_BIN:$PATH" ;;
esac

HAS_CLAUDE=0
if command -v claude >/dev/null; then
    HAS_CLAUDE=1
    CLAUDE_PATH=$(command -v claude)
    info "claude:  $CLAUDE_PATH"
    # If claude lives outside the user's home (typically /usr/local/bin or
    # /opt/homebrew/bin), it was installed system-wide — we can't write to
    # that prefix as a regular user, so ccenv components still install into
    # $HOME/.local. Surface the asymmetry so the user isn't surprised that
    # `claude` and `ccloop` live in different directories.
    case "$CLAUDE_PATH" in
        "$HOME"/*) ;;
        *) warn "claude is installed system-wide ($CLAUDE_PATH);"
           warn "  ccenv components will install to \$HOME/.local (user scope)." ;;
    esac
else
    warn "'claude' CLI not found on PATH — MCP registrations will be skipped"
fi

# ----------------------------------------------------------------------------
# pip_install_local SRC_DIR -- install a local pip package from a CLEAN copy.
#
# This repo may live on a filesystem that cannot store macOS extended
# attributes natively (e.g. some bind mounts / network volumes). On such a
# volume the OS materializes AppleDouble "._*" sidecar files next to anything
# written here, INCLUDING the "<name>.dist-info" directory setuptools emits
# during a wheel build. bdist_wheel then zips both "<name>.dist-info" and the
# junk "._<name>.dist-info" into the wheel, and pip rejects it with
# "multiple .dist-info directories found". COPYFILE_DISABLE does not help —
# that only governs tar/cp, not the FS-level sidecar creation.
#
# Fix: stage the source to /tmp (native APFS, no sidecars), stripping all
# build cruft and "._*" files, and build/install from there. The wheel then
# contains exactly one dist-info and installs cleanly.
pip_install_local() {
    local src="$1"
    local name; name=$(basename "$src")
    local stage; stage=$(mktemp -d "/tmp/ccenv-${name}.XXXXXX")

    # Copy source minus build cruft and AppleDouble sidecars. rsync is present
    # on macOS by default; fall back to cp + prune if it is ever missing.
    if command -v rsync >/dev/null 2>&1; then
        rsync -a \
            --exclude='._*' --exclude='build' --exclude='dist' \
            --exclude='*.egg-info' --exclude='__pycache__' \
            "$src"/ "$stage"/
    else
        cp -R "$src"/ "$stage"/
        find "$stage" \( -name '._*' -o -name '__pycache__' \
            -o -name '*.egg-info' -o -name 'build' -o -name 'dist' \) \
            -prune -exec rm -rf {} + 2>/dev/null || true
    fi

    # Use `python3 -m pip` (not the `pip3` script) so an upgraded user-site pip
    # — see ensure_build_toolchain — is actually used: ~/.local is ahead of the
    # system dist-packages on sys.path, but the `pip3` entry-point script stays
    # pinned to the old system pip.
    COPYFILE_DISABLE=1 python3 -m pip install --user "$stage"
    local rc=$?
    rm -rf "$stage"
    return $rc
}

# ----------------------------------------------------------------------------
# ensure_build_toolchain -- guarantee a PEP 621-capable build toolchain.
#
# Old distro toolchains (Debian 11 / Raspberry Pi OS: pip 20.3.4 + setuptools
# 52, RHEL/Alma/Rocky 9 similar) predate PEP 621: they cannot parse a
# [project] table, so each ccenv package builds as "UNKNOWN" and then trips
# Debian's `install_layout` wheel-build bug. Every package in this repo
# (ccenvmcp included) uses [project], so without a modern setuptools the very
# first pip build fails — which is exactly the failure seen on `solardirector`.
#
# Fix: upgrade pip/setuptools/wheel into the --user site (~/.local) only when
# the current setuptools is too old (major < 61). This never touches the
# system interpreter that the distro's own apt/dnf tooling depends on, and is
# a no-op on machines that already have a recent setuptools.
# ----------------------------------------------------------------------------
ensure_build_toolchain() {
    local sv
    sv=$(python3 -c 'import setuptools,sys; sys.stdout.write(setuptools.__version__.split(".")[0])' 2>/dev/null || echo 0)
    if [ "${sv:-0}" -ge 61 ] 2>/dev/null; then
        info "build toolchain: setuptools $(python3 -c 'import setuptools;print(setuptools.__version__)' 2>/dev/null) (PEP 621 ok)"
        return 0
    fi
    info "build toolchain: setuptools ${sv:-?} is too old for PEP 621 — upgrading pip/setuptools/wheel into $PYTHONUSERBASE"
    python3 -m pip install --user --upgrade pip setuptools wheel 2>&1 | sed 's/^/  /' \
        || warn "toolchain upgrade failed — pip builds may still fail on this box"
}

# ----------------------------------------------------------------------------
# heal_stale_compiled_exts -- force-reinstall native deps stranded by a Python
# version bump.
#
# Why this is needed: with PYTHONUSERBASE set, Homebrew's osx_framework_user
# scheme collapses the --user site to a SINGLE version-agnostic directory,
# $PYTHONUSERBASE/lib/python/site-packages — shared verbatim by python3.13,
# python3.14, ... (verify: `python3 -c 'import site;print(site.getusersitepackages())'`
# returns the same path for every minor version). Pure-Python packages survive
# a Python upgrade there, but COMPILED extensions are ABI-tagged
# (e.g. watchfiles' _rust_notify.cpython-314-darwin.so) and only load under the
# matching interpreter. After a Python bump the old tagged .so lingers, the new
# interpreter cannot import it, and pip — seeing the distribution already
# "present" in the shared dir — never refetches the right-ABI wheel. The
# observed symptom was an MCP server failing to connect with
# `ModuleNotFoundError: No module named 'watchfiles._rust_notify'`.
#
# Fix: after everything is installed, walk the shared user-site for native
# extension files whose ABI tag does not match the running interpreter, map each
# stale file back to its owning pip distribution (via that dist's RECORD), and
# `pip install --force-reinstall --no-deps` it so the correct-ABI wheel lands.
# Generic by construction — it heals ANY compiled dep, self-heals an
# already-broken box, and is a near-instant no-op when every extension already
# matches. The shared user-site is shared with the user's own --user installs,
# so the hazard does not depend on which packages ccenv itself ships.
# ----------------------------------------------------------------------------
heal_stale_compiled_exts() {
    step "native deps" "checking for stale-ABI compiled extensions in the shared user-site"

    local site
    site=$(python3 -c 'import site; print(site.getusersitepackages())' 2>/dev/null)
    if [ -z "$site" ] || [ ! -d "$site" ]; then
        info "no user-site directory yet — nothing to check"
        return 0
    fi

    local cur_ext
    cur_ext=$(python3 -c 'import sysconfig; print(sysconfig.get_config_var("EXT_SUFFIX") or "")' 2>/dev/null)
    info "current interpreter ABI: ${cur_ext:-<unknown>}  ($(python3 --version 2>&1))"

    # Detect a Python bump since the last install for an informative message.
    # The actual fix below is keyed off the on-disk .so files, not this marker,
    # so it still heals a fresh checkout (no marker) or a box where the bump
    # predates this feature. The marker is (re)written at the end of install.
    local cur_tag prev_tag
    cur_tag=$(python3 -c 'import sys; print(sys.implementation.cache_tag)' 2>/dev/null)
    PYTHON_TAG_MARKER="$HOME/.config/ccenv/python-tag"
    prev_tag=$(cat "$PYTHON_TAG_MARKER" 2>/dev/null | head -1)
    if [ -n "$prev_tag" ] && [ "$prev_tag" != "$cur_tag" ]; then
        info "Python changed since last install: $prev_tag -> $cur_tag (compiled deps may need rebuilding)"
    fi

    # Emit one distribution name per line for each stale extension found; emit
    # "ORPHAN<TAB><relpath>" on stderr for stale files no dist-info claims.
    local stale_dists
    stale_dists=$(CCENV_SITE="$site" python3 - <<'PY'
import os, re, sys, sysconfig

site = os.environ["CCENV_SITE"]
cur = sysconfig.get_config_var("EXT_SUFFIX") or ""

# A compiled extension is loadable by THIS interpreter only if its filename ends
# in the interpreter's exact EXT_SUFFIX, the stable-ABI ".abi3.so", or carries
# no interpreter tag at all. A different "cpythonNN"/"cpNN"/"pypy" tag is stale.
def is_stale(fn):
    if fn.endswith(".abi3.so"):
        return False
    if not re.search(r"\.(?:cpython-|cp|pypy)\d", fn):
        return False  # untagged or non-CPython-tagged — leave it alone
    return not fn.endswith(cur)

stale = []
for root, dirs, files in os.walk(site):
    for f in files:
        if f.endswith((".so", ".pyd", ".dylib")) and is_stale(f):
            stale.append(os.path.normpath(os.path.relpath(os.path.join(root, f), site)))

if not stale:
    sys.exit(0)

# Map every RECORD-listed path to its owning *.dist-info directory.
owner = {}
for entry in os.listdir(site):
    if not entry.endswith(".dist-info"):
        continue
    record = os.path.join(site, entry, "RECORD")
    try:
        with open(record, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                path = line.split(",", 1)[0].strip()
                if path:
                    owner[os.path.normpath(path)] = entry
    except OSError:
        continue

# Pin the EXACT installed version (name==version) so the reinstall rebuilds the
# right-ABI wheel of the SAME release — never a surprise upgrade of a package
# ccenv does not own (the --user site is shared with the user's own installs).
def name_version(distinfo):
    name = ver = ""
    meta = os.path.join(site, distinfo, "METADATA")
    try:
        with open(meta, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                if line.startswith("Name:") and not name:
                    name = line.split(":", 1)[1].strip()
                elif line.startswith("Version:") and not ver:
                    ver = line.split(":", 1)[1].strip()
                if name and ver:
                    break
    except OSError:
        pass
    if not name or not ver:
        base = distinfo[: -len(".dist-info")]
        m = re.match(r"(.+?)-(\d.*)$", base)
        if m:
            name, ver = name or m.group(1), ver or m.group(2)
    return name, ver

seen = set()
for rel in stale:
    di = owner.get(rel)
    if di:
        name, ver = name_version(di)
        if name and ver and name.lower() not in seen:
            seen.add(name.lower())
            print("%s==%s" % (name, ver))
        elif not (name and ver):
            print("ORPHAN\t" + rel, file=sys.stderr)
    else:
        print("ORPHAN\t" + rel, file=sys.stderr)
PY
)

    if [ -z "$stale_dists" ]; then
        info "no stale-ABI compiled extensions found"
        return 0
    fi

    warn "stale-ABI compiled extensions detected (Python changed since they were built) — force-reinstalling the same versions for the current ABI:"
    local d
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        info "  force-reinstall $d"
        python3 -m pip install --user --force-reinstall --no-deps "$d" 2>&1 | sed 's/^/    /' \
            || warn "  force-reinstall of $d failed — its native extension may still be stale"
    done <<EOF
$stale_dists
EOF
}

# ----------------------------------------------------------------------------
# Assemble the BASE ~/.claude/CLAUDE.md — FIRST, before any component runs.
#
# The top-level installer owns ONLY the base (this repo's bundled rules) plus
# any user/system overlay blocks. It writes that into a delimited
# [CCENV MANAGED] region and preserves everything outside it. Component
# installers (ccproject, etc.) own and append their OWN sections afterward
# (e.g. [AWARENESS PROTOCOL]); the top-level never installs a component's
# CLAUDE.md content. Re-runs refresh only the managed region, leaving each
# component's appended section intact.
# ----------------------------------------------------------------------------
assemble_ccenv_base_claude_md() {
    step "global CLAUDE.md" "installing base ~/.claude/CLAUDE.md (components add their own sections)"
    mkdir -p "$HOME/.claude"
    local tmp; tmp=$(mktemp)
    {
        printf '# [CCENV MANAGED]\n'
        printf '# Managed by ccenv install.sh — do not edit between these markers.\n\n'
        cat "$SCRIPT_DIR/CLAUDE.md"
        if [ "$DO_OVERLAYS" = "1" ]; then
            for d in "${CLAUDE_MD_OVERLAY_DIRS[@]}"; do
                [ -f "$d/CLAUDE.md" ] || continue
                printf '\n# [CCENV OVERLAY: %s]\n' "$d"
                cat "$d/CLAUDE.md"
                printf '# [/CCENV OVERLAY: %s]\n' "$d"
            done
        fi
        printf '# [/CCENV MANAGED]\n'
        # Preserve component-owned sections that live outside our markers.
        # (Skipped for a legacy file with no markers — that is backed up and
        # rebuilt, then components re-append their sections.)
        if [ -f "$GLOBAL_CLAUDE_MD" ] && grep -q '^# \[CCENV MANAGED\]' "$GLOBAL_CLAUDE_MD"; then
            awk '
                /^# \[CCENV MANAGED\]/   { skip=1; next }
                /^# \[\/CCENV MANAGED\]/ { skip=0; next }
                !skip { print }
            ' "$GLOBAL_CLAUDE_MD"
        fi
    } > "$tmp"

    if [ -f "$GLOBAL_CLAUDE_MD" ] && cmp -s "$tmp" "$GLOBAL_CLAUDE_MD"; then
        rm -f "$tmp"
        info "$GLOBAL_CLAUDE_MD already up to date"
        return
    fi
    if [ -f "$GLOBAL_CLAUDE_MD" ]; then
        local backup; backup="$GLOBAL_CLAUDE_MD.$(date +%Y%m%d%H%M%S)"
        mv "$GLOBAL_CLAUDE_MD" "$backup"
        echo "  existing $GLOBAL_CLAUDE_MD renamed to $backup"
    fi
    mv "$tmp" "$GLOBAL_CLAUDE_MD"
    info "installed base $GLOBAL_CLAUDE_MD"
}

# ----------------------------------------------------------------------------
# Core: settings — the harness-level knobs ccenv owns in ~/.claude/settings.json
#
# Both of these exist to stop Claude Code silently swapping the model out from
# under a session:
#
#   env.CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK = "1"
#       The harness's refusal fallback re-runs a turn on a different model when
#       the selected one refuses. That is a silent model switch mid-session —
#       the session you started is not the session you are talking to, and
#       nothing in the transcript says so. Disabled.
#
#   switchModelsOnFlag = false
#       Belt and braces for the same failure: if the env var ever fails to
#       propagate (a launcher that scrubs env, a context that does not inherit
#       the shell), this setting still prevents the switch — at the cost of a
#       dialog instead of a silent swap.
#
# Two more keep Claude Code's built-in versions of jobs ccenv does itself from
# running alongside ccenv's:
#
#   autoCompactEnabled = false
#       Auto-compaction replaces the conversation with a summary when the
#       context fills. ccloop handles a full context by relaying the work to a
#       fresh session; a compacted session keeps going on a lossy summary
#       instead, and nothing it does afterwards can tell what was dropped.
#
#   autoMemoryEnabled = false
#       Claude Code's built-in auto memory writes its own notes and edits
#       MEMORY.md by hand. ccmemory replaces it: MEMORY.md is generated from the
#       notes' descriptions, so the built-in writer's edits are overwritten and
#       its notes bypass ccmemory's tools.
#
# Attribution is TWO independent controls, and turning off the co-author
# trailer does NOT turn off the session link — that was measured, not assumed:
#
#   includeCoAuthoredBy = false
#       Suppresses the `Co-Authored-By: Claude …` trailer on commits. The
#       settings schema marks it deprecated in favour of `attribution`, but it
#       is still the only key that turns the trailer off: CLI 2.1.267 rejects
#       the shorter `coAuthoredBy` spelling as an unrecognized field.
#
#   attribution.sessionUrl = false, attribution.commit = "", attribution.pr = ""
#       sessionUrl DEFAULTS TO TRUE and is what appends
#       `Claude-Session: https://claude.ai/code/session_…` to commit messages
#       and a link to PR bodies. That writes a session identifier into git
#       history, where it is permanent and travels to whatever remote the repo
#       pushes to — public ones included. Nothing identifying a session belongs
#       in a published commit. The two text keys blank the attribution bodies.
#
# These are SEEDED, not owned: each key is written only when it is absent. A
# key that is already present — whatever its value — is the user's deliberate
# choice and is left exactly as it is (reported, not overwritten). Everything
# else in settings.json is likewise untouched (the file also carries hook
# registrations written by the component steps below).
# ----------------------------------------------------------------------------
install_ccenv_settings() {
    step settings "enforcing model-stability, compaction, memory and attribution knobs in ~/.claude/settings.json"
    python3 - <<'PY'
import json
from pathlib import Path

sp = Path.home() / ".claude" / "settings.json"
sp.parent.mkdir(parents=True, exist_ok=True)

data = {}
if sp.exists():
    try:
        data = json.loads(sp.read_text() or "{}")
    except json.JSONDecodeError:
        data = {}

changed = []
kept = []

env = data.setdefault("env", {})
if "CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK" in env:
    kept.append("env.CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK=%s"
                % json.dumps(env["CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK"]))
else:
    env["CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK"] = "1"
    changed.append("env.CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK=1")

for key in ("switchModelsOnFlag", "autoCompactEnabled", "autoMemoryEnabled",
            "includeCoAuthoredBy"):
    if key in data:
        kept.append("%s=%s" % (key, json.dumps(data[key])))
    else:
        data[key] = False
        changed.append("%s=false" % key)

attribution = data.setdefault("attribution", {})
for key, value in (("commit", ""), ("pr", ""), ("sessionUrl", False)):
    if key in attribution:
        kept.append("attribution.%s=%s" % (key, json.dumps(attribution[key])))
    else:
        attribution[key] = value
        changed.append("attribution.%s=%s" % (key, json.dumps(value)))

if changed:
    sp.write_text(json.dumps(data, indent=2) + "\n")
    for c in changed:
        print("  set " + c)
for k in kept:
    print("  already set, left alone: " + k)
PY
}

# Retired-component residue is cleared BEFORE the CLAUDE.md region is
# reassembled and before anything is installed: the uninstaller strips the
# retired components' own CLAUDE.md sections, so doing it after would leave
# their text in a file we just rebuilt.
if [ "$DO_RETIRED_CLEANUP" = "1" ]; then
    RETIRED_FOUND=$(retired_residue)
    if [ -n "$RETIRED_FOUND" ]; then
        step "retired components" "residue found — removing ccprospect/ccinsight leftovers"
        run_retired_cleanup "$RETIRED_FOUND"
    fi
fi

assemble_ccenv_base_claude_md

if should_install settings; then
    install_ccenv_settings
fi

# Make sure pip can build PEP 621 packages before we install any of them.
ensure_build_toolchain

# ----------------------------------------------------------------------------
# Foundation: ccenvmcp — the stdlib-only MCP shim that ccmemory and ccusage
# import in place of the official `mcp` SDK
# (which requires Python 3.10+). It MUST be installed before them. It is
# deliberately NOT a declared dependency of those packages (this repo installs
# from local source, never PyPI, so a declared dep would trigger a failing
# PyPI lookup) — install ordering is what guarantees it is importable from the
# shared --user site.
# ----------------------------------------------------------------------------
if should_install ccmemory || should_install ccusage; then
    step ccenvmcp "pip install --user (MCP shim for ccmemory/ccusage)"
    pip_install_local "$SCRIPT_DIR/ccenvmcp"
fi

# ----------------------------------------------------------------------------
# Core: agents — the user-level subagent roster in ~/.claude/agents/
#
# Claude Code reads subagent definitions from ~/.claude/agents/ (user level,
# every project) as well as <project>/.claude/agents/. ccenv ships three
# generic sonnet workers — grind (multi-step shell), scout (locate things),
# miner (parse bulk structured data) — so that every project has somewhere to
# delegate mechanical work to.
#
# This exists because of a measured problem: across five audited loop sessions
# (721 requests) 65% of requests were purely mechanical and the Agent tool was
# called zero times, partly because a session that WANTED to delegate had no
# named agent to delegate to. `ccloop delegate` (PreToolUse) names these in
# its nudge, so they must exist before it starts pointing at them.
#
# Project-owned agents in <project>/.claude/agents/ take precedence and are
# never touched. A user file here that has been hand-edited is left alone:
# these are SEEDED like the settings knobs, not owned.
#
# "Hand-edited" means different from what this installer last put there, NOT
# different from the source. Comparing against the source made every shipped
# update look like a user edit, so an agent, once installed, could never be
# updated again: memory-compactor stayed on its pre-0.35.0 definition across
# installs. A copy of each installed file is kept in
# ~/.config/ccenv/agents-installed/ to compare against. That lives in the
# user's home, never the source tree, which installs must not write to. An
# existing file with no recorded copy (installed before the record existed) is
# saved as <name>.backup and then replaced, so a genuine edit is recoverable.
# ----------------------------------------------------------------------------
if should_install agents; then
    step agents "installing subagent roster in ~/.claude/agents/"
    AGENT_DIR="$HOME/.claude/agents"
    AGENT_RECORD_DIR="$HOME/.config/ccenv/agents-installed"
    mkdir -p "$AGENT_DIR" "$AGENT_RECORD_DIR"
    for src in "$SCRIPT_DIR"/agents/*.md; do
        [ -f "$src" ] || continue
        name=$(basename "$src")
        dst="$AGENT_DIR/$name"
        record="$AGENT_RECORD_DIR/$name"
        if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
            cp "$src" "$record"
            echo "  up to date: $name"
            continue
        fi
        if [ -f "$dst" ]; then
            if [ -f "$record" ]; then
                if ! cmp -s "$dst" "$record"; then
                    echo "  hand-edited since last install, left alone: $name"
                    continue
                fi
            else
                cp "$dst" "$dst.backup"
                echo "  no install record for $name; previous copy saved as $name.backup"
            fi
        fi
        cp "$src" "$dst"
        cp "$src" "$record"
        echo "  installed $name"
    done
fi

# ----------------------------------------------------------------------------
# Core: ccproject (its own installer owns the awareness skill + its
# [AWARENESS PROTOCOL] section in ~/.claude/CLAUDE.md)
# ----------------------------------------------------------------------------
if should_install ccproject; then
    step ccproject "running ccproject/install.sh"
    bash "$SCRIPT_DIR/ccproject/install.sh"
fi

# ----------------------------------------------------------------------------
# Core: gitsync — global SessionStart hook that warns (in-session) when the
# current repo is out of sync with its GitHub/origin remote. Pure-bash,
# self-gating (silent outside git repos / offline / when in sync), read-only
# (git ls-remote, no fetch). Catches the "another machine pushed and this one
# never pulled" trap.
# ----------------------------------------------------------------------------
if should_install gitsync; then
    step gitsync "installing git-sync SessionStart hook"
    HOOK_DIR="$HOME/.claude/hooks"
    mkdir -p "$HOOK_DIR"
    if command -v install >/dev/null 2>&1; then
        install -m 0755 "$SCRIPT_DIR/check_sync_status.sh" "$HOOK_DIR/check_sync_status.sh"
    else
        cp "$SCRIPT_DIR/check_sync_status.sh" "$HOOK_DIR/check_sync_status.sh"
        chmod +x "$HOOK_DIR/check_sync_status.sh"
    fi
    info "installed $HOOK_DIR/check_sync_status.sh"

    # Register (and heal stale path) the SessionStart hook entry. Idempotent.
    CCENV_SYNC_HOOK_CMD="$HOOK_DIR/check_sync_status.sh" python3 - <<'PY'
import json, os
from pathlib import Path

cmd = os.environ["CCENV_SYNC_HOOK_CMD"]
sp = Path.home() / ".claude" / "settings.json"
sp.parent.mkdir(parents=True, exist_ok=True)

data = {}
if sp.exists():
    try:
        data = json.loads(sp.read_text() or "{}")
    except json.JSONDecodeError:
        data = {}

ss = data.setdefault("hooks", {}).setdefault("SessionStart", [])

def is_ours(c):
    return isinstance(c, str) and c.rstrip().endswith("check_sync_status.sh")

present = changed = False
for item in ss:
    for h in item.get("hooks", []):
        if h.get("type") == "command" and is_ours(h.get("command", "")):
            present = True
            if h["command"] != cmd:
                h["command"] = cmd
                changed = True

if not present:
    ss.append({"hooks": [{"type": "command", "command": cmd}]})
    changed = True

if changed:
    sp.write_text(json.dumps(data, indent=2) + "\n")
    print("  registered/healed SessionStart hook check_sync_status.sh")
else:
    print("  SessionStart hook check_sync_status.sh already registered")
PY

    # Pin the ccenv source path so the hook can ALSO check whether the
    # installed ccenv harness is in sync with its GitHub remote — even when
    # the user is sitting in some other project's working directory.
    # ~/.config/ccenv/source.path is a one-line text file holding the
    # absolute path of the ccenv checkout that ran ./install.sh; the hook
    # uses it as the second target of its git-sync check. Rewritten on every
    # install so it tracks the most recent install location.
    SRC_MARKER="$HOME/.config/ccenv/source.path"
    mkdir -p "$(dirname "$SRC_MARKER")"
    if [ ! -f "$SRC_MARKER" ] || [ "$(cat "$SRC_MARKER" 2>/dev/null)" != "$SCRIPT_DIR" ]; then
        printf '%s\n' "$SCRIPT_DIR" > "$SRC_MARKER"
        info "recorded ccenv source path in $SRC_MARKER"
    else
        info "ccenv source path in $SRC_MARKER is up to date"
    fi
fi

# ----------------------------------------------------------------------------
# Core: ccmemory — MCP name: ccmemory
# ----------------------------------------------------------------------------
if should_install ccmemory; then
    step ccmemory "pip install --user + register MCP 'ccmemory'"
    pip_install_local "$SCRIPT_DIR/ccmemory"
    register_mcp ccmemory "$(resolve_cmd ccmemory)" mcp
    # Heal boxes installed between v0.6.0 and v0.13.1, which carry a legacy
    # "alwaysLoad": true on this entry. See strip_always_load for why it goes.
    strip_always_load ccmemory

    # Install the compile-memories skill: the inline compaction procedure, for
    # when the background memory-compactor agent is unavailable or the user
    # asks for compaction in-session.
    CCMEM_SKILL_DIR="$HOME/.claude/skills/compile-memories"
    mkdir -p "$CCMEM_SKILL_DIR"
    cp "$SCRIPT_DIR/ccmemory/skills/compile-memories/SKILL.md" "$CCMEM_SKILL_DIR/SKILL.md"
    info "installed $CCMEM_SKILL_DIR/SKILL.md"
fi

# ----------------------------------------------------------------------------
# Core: ccusage — its own installer (UID-aware); MCP name: ccusage
# ----------------------------------------------------------------------------
if should_install ccusage; then
    step ccusage "running ccusage/install.py"
    (cd "$SCRIPT_DIR/ccusage" && python3 install.py)
fi

# ----------------------------------------------------------------------------
# Core: ccloop — pip install, then re-register its three hooks
# (PostToolUse→guard, Stop→keepgoing, PreToolUse→delegate)
# ----------------------------------------------------------------------------
if should_install ccloop; then
    step ccloop "pip install --user"
    pip_install_local "$SCRIPT_DIR/ccloop"
    # ccloop registers its own PostToolUse/Stop hooks (the keepgoing /
    # context-guard pair). When the ccloop binary moves — e.g. from a
    # legacy ~/.venvs/ccloop install to ~/.local/bin/ccloop — those
    # registrations stay pinned to the old absolute path until something
    # tells ccloop to re-register. `ccloop install` does exactly that
    # (its registration logic uses a loose `_is_ours` matcher so it
    # rewrites any stale ccloop entry rather than duplicating).
    if command -v ccloop >/dev/null 2>&1; then
        info "refreshing ccloop hook registrations (heals stale paths)"
        ccloop install 2>&1 | sed 's/^/  /' || warn "ccloop install failed (non-fatal)"
    fi
fi

# ----------------------------------------------------------------------------
# Core: ccdirector — pip install. A plain console script: no MCP server, no
# global hooks. It is listed in CORE_SUBDIRS so the overlay scan below does not
# also pick it up as a subdir with a pyproject.toml and register it as an MCP
# server. Every session it starts is a ccloop run, and it reads the project's
# board and queue through the ccproject tools, so it comes after both.
# ----------------------------------------------------------------------------
if should_install ccdirector; then
    step ccdirector "pip install --user"
    pip_install_local "$SCRIPT_DIR/ccdirector"
fi

# ----------------------------------------------------------------------------
# Overlay scan: additional MCP subdirs
# ----------------------------------------------------------------------------

install_overlay_mcp_subdir() {
    local subdir="$1"
    local name; name=$(basename "$subdir")
    [ -f "$subdir/pyproject.toml" ] || return 0

    info "overlay MCP package: $name ($subdir)"
    pip_install_local "$subdir"

    # Sidecar config (optional): .ccenv-mcp.json overrides defaults.
    local mcp_name="$name"
    local mcp_command="$name"
    local mcp_args_json="[]"
    local sidecar="$subdir/.ccenv-mcp.json"
    if [ -f "$sidecar" ]; then
        mcp_name=$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('name','$name'))" "$sidecar")
        mcp_command=$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('command','$name'))" "$sidecar")
        mcp_args_json=$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d.get('args',[])))" "$sidecar")
    fi

    # Resolve command to absolute path for robust execution regardless of
    # how Claude Code is launched (desktop launcher, headless cron, etc.).
    # Skip resolution for commands containing slashes — those are already
    # explicit paths.
    case "$mcp_command" in
        */*) ;;  # already a path
        *)   mcp_command=$(resolve_cmd "$mcp_command") ;;
    esac

    # Convert JSON args array to positional shell args
    local mcp_args=()
    if [ "$mcp_args_json" != "[]" ]; then
        # shellcheck disable=SC2207
        IFS=$'\n' read -d '' -r -a mcp_args < <(
            python3 -c "import json,sys; [print(a) for a in json.loads(sys.argv[1])]" "$mcp_args_json"
            printf '\0'
        )
    fi

    register_mcp "$mcp_name" "$mcp_command" "${mcp_args[@]}"
}

scan_mcp_overlay() {
    local overlay="$1"
    [ -d "$overlay" ] || return 0

    step "overlay" "scanning $overlay for MCP subdirs"
    for subdir in "$overlay"/*/; do
        [ -d "$subdir" ] || continue
        local name; name=$(basename "$subdir")
        # Skip core subdirs when scanning the script's own dir
        if [ "$overlay" = "$SCRIPT_DIR" ] && is_core_subdir "$name"; then
            continue
        fi
        install_overlay_mcp_subdir "$subdir"
    done
}

if [ "$DO_OVERLAYS" = "1" ]; then
    # MCP discovery across all overlay dirs (script dir included)
    for d in "${MCP_OVERLAY_DIRS[@]}"; do
        scan_mcp_overlay "$d"
    done
fi

# Heal native deps stranded by a Python version bump. Runs AFTER every install:
# components/overlays satisfy their compiled deps from the shared user-site, so
# pip leaves a stale-ABI .so in place on a Python bump — this re-fetches the
# right-ABI wheel. Self-heals an already-broken box even with no version change.
heal_stale_compiled_exts

# NOTE: the base ~/.claude/CLAUDE.md is assembled BEFORE the components run
# (see assemble_ccenv_base_claude_md, invoked above). Each component installer
# owns and appends its own section (e.g. ccproject's [AWARENESS PROTOCOL]); the
# top-level installer never reaches into a component's CLAUDE.md content.

# ----------------------------------------------------------------------------
# Verify
# ----------------------------------------------------------------------------
echo ""
echo "=== verifying installed commands ==="
# We auto-augmented PATH with $USER_BIN above so `command -v` works here too.
# Report the bin dir we computed, and warn if the *user's* permanent PATH
# does not include it — we don't edit their shell rc, so MCP launches by
# Claude Code will still work (we registered absolute paths) but the user
# won't see the commands in an interactive shell until they fix their rc.
if [ -n "$USER_BIN" ]; then
    info "user-bin: $USER_BIN"
fi

for cmd in ccmemory ccusage-mcp ccusage-statusline ccloop ccdirector; do
    resolved=$(command -v "$cmd" 2>/dev/null)
    if [ -n "$resolved" ]; then
        info "OK       $cmd -> $resolved"
    elif [ -n "$USER_BIN" ] && [ -x "$USER_BIN/$cmd" ]; then
        info "OK       $cmd -> $USER_BIN/$cmd"
    else
        info "MISSING  $cmd"
    fi
done

if [ "$HAS_CLAUDE" = "1" ]; then
    echo ""
    echo "Registered MCP servers (claude mcp list):"
    claude mcp list 2>&1 | sed 's/^/  /' || true
fi

# ----------------------------------------------------------------------------
# Shell environment setup — auto-write to the env file sourced for EVERY
# shell invocation, interactive or not.
# ----------------------------------------------------------------------------
# Claude Code spawns hooks, MCP servers, and the statusLine in
# NON-INTERACTIVE shells. The user's interactive rc file (~/.bashrc,
# ~/.zshrc) is NOT sourced in those contexts, so env vars we need have
# to live in the file sourced on every invocation:
#
#   zsh  → ~/.zshenv  (sourced for ALL zsh invocations)
#   bash → ~/.bashrc  (no bash equivalent of zshenv; works for terminal-
#                      launched claude since env inherits to subprocesses)
#
# Per the [pythonuserbase-in-zshenv] memory: Windsurf writes to ~/.zshrc
# (the wrong file), Claude hooks fail with ModuleNotFoundError. We don't
# repeat that mistake.
#
# Idempotent: each ensure_* call checks the file before appending. PATH
# additions use the runtime case-guard idiom so even when the env file is
# sourced repeatedly (nested subshells, fresh terminals over time)
# ~/.local/bin doesn't accumulate in PATH.

case "${SHELL##*/}" in
    zsh)  CCENV_ENV_FILE="$HOME/.zshenv" ;;
    bash) CCENV_ENV_FILE="$HOME/.bashrc" ;;
    *)    CCENV_ENV_FILE="$HOME/.profile" ;;
esac

step env "ensuring exports in $CCENV_ENV_FILE"
[ -f "$CCENV_ENV_FILE" ] || touch "$CCENV_ENV_FILE"

# Ensure VAR=VALUE is exported. If the file already exports VAR (to ANY
# value — we don't override the user's own setting), leave it alone.
ensure_env_var() {
    local var="$1" value="$2"
    if grep -qE "^[[:space:]]*export[[:space:]]+${var}=" "$CCENV_ENV_FILE" 2>/dev/null; then
        info "$var already exported in $CCENV_ENV_FILE — leaving alone"
        return
    fi
    {
        printf '\n# [ccenv]\n'
        printf 'export %s=%s\n' "$var" "$value"
    } >> "$CCENV_ENV_FILE"
    info "appended: export $var=$value"
}

# Ensure $dir is prepended to PATH via a runtime-guarded export. The case
# guard makes the line a no-op when PATH already contains $dir, so nested
# subshells / repeated sourcing don't keep adding duplicate entries. The
# check for presence in the file just looks for the dir literal anywhere —
# that catches the user's existing entries regardless of how they wrote
# the export.
ensure_env_path() {
    local dir="$1"  # e.g. '$HOME/.local/bin'
    local esc
    esc=$(printf '%s' "$dir" | sed -e 's/[][\\.^$*/]/\\&/g')
    if grep -qE "$esc" "$CCENV_ENV_FILE" 2>/dev/null; then
        info "$dir already referenced in $CCENV_ENV_FILE — leaving alone"
        return
    fi
    {
        printf '\n# [ccenv]\n'
        printf 'case ":$PATH:" in\n'
        printf '    *":%s:"*) ;;\n' "$dir"
        printf '    *) export PATH="%s:$PATH" ;;\n' "$dir"
        printf 'esac\n'
    } >> "$CCENV_ENV_FILE"
    info "appended PATH guard for $dir"
}

# PATH always gets ~/.local/bin (pip --user lands binaries there).
ensure_env_path '$HOME/.local/bin'

# PYTHONUSERBASE only when the platform default isn't already ~/.local.
# Linux's posix_user scheme already defaults there; macOS with Homebrew
# Python uses osx_framework_user (points at ~/Library/Python/<ver>), and
# that's when this matters.
if [ "$PLATFORM_DEFAULTS_TO_LOCAL" != "1" ]; then
    ensure_env_var PYTHONUSERBASE '"$HOME/.local"'
fi

info "open a new terminal or run: . $CCENV_ENV_FILE"

# ----------------------------------------------------------------------------
# Record what we just installed.
#
# install.sh runs to completion above (set -e exits early on any failure), so
# at this point the install IS complete on THIS machine. Write the bundle
# version we just installed to ~/.config/ccenv/installed-version so the
# cross-machine `instenv.prompt` can tell "what's actually installed here"
# from "what source code happens to be on disk."
#
# Critical when /src is NFS-shared across machines: every machine sees the
# same /src/ccenv/VERSION the instant any one of them git-pulls or someone
# edits it on the share, but each machine's actual install state is its own.
# Without this marker, the prompt would falsely report every NFS-mounted
# system as "current" the moment ONE of them got installed.
# ----------------------------------------------------------------------------
INSTALL_MARKER="$HOME/.config/ccenv/installed-version"
mkdir -p "$(dirname "$INSTALL_MARKER")"
if [ -f "$SCRIPT_DIR/VERSION" ]; then
    cp "$SCRIPT_DIR/VERSION" "$INSTALL_MARKER"
    info "recorded installed version $(cat "$INSTALL_MARKER" 2>/dev/null | head -1) in $INSTALL_MARKER"
fi

# Record the Python ABI tag this install ran under, so the NEXT install can
# detect (and announce) a Python version bump and heal stale-ABI native deps.
# heal_stale_compiled_exts sets PYTHON_TAG_MARKER and reads the prior value.
if [ -n "${PYTHON_TAG_MARKER:-}" ]; then
    CUR_TAG=$(python3 -c 'import sys; print(sys.implementation.cache_tag)' 2>/dev/null)
    if [ -n "$CUR_TAG" ]; then
        printf '%s\n' "$CUR_TAG" > "$PYTHON_TAG_MARKER"
        info "recorded Python ABI tag $CUR_TAG in $PYTHON_TAG_MARKER"
    fi
fi

echo ""
echo "=== ccenv install complete ==="
