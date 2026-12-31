#!/usr/bin/env bash
# Claude Code Token Monitor - Install v3 (Unix)
# - Budget: 200k tokens
# - Thresholds: 70%, 85%, 95% of the auto-compact trigger by default, configurable (saves CONTEXT.md at each)
# - Status line: tokens used, 5h window stats, weekly stats
# - Installs /save-context slash command locally
# - Pre-compact hook saves before compaction

set -euo pipefail

ROOT="$(pwd)"
CLAUDE_DIR="$ROOT/.claude"
HOOKS_DIR="$CLAUDE_DIR/hooks"
CMDS_DIR="$CLAUDE_DIR/commands"
SETTINGS="$CLAUDE_DIR/settings.json"

# Flags: --no-hooks (monitor-only, skips the prompt); NO_CLAUDE_MD_PROMPT=1 env var
# skips the CLAUDE.md pointer prompt (unattended installs).
NO_HOOKS=false
for arg in "$@"; do
    case "$arg" in
        --no-hooks) NO_HOOKS=true ;;
        *) echo "Unknown option: $arg"; echo "Usage: install-v3.sh [--no-hooks]"; exit 1 ;;
    esac
done

echo ""
echo "Claude Code Token Monitor v3 (Unix)"
echo "===================================="
echo "Project: $ROOT"
echo ""

# -----------------------------------------------------------------------
# STEP 0: Install mode - full (status bar + CONTEXT.md hooks) or monitor-only
# -----------------------------------------------------------------------
# Some projects only want the status bar. Without the hooks there is no
# save-context.sh to spawn and no Stop hook to relay alerts, so the mode also
# decides the save_on_* flags written to monitor-config.json below.
INSTALL_HOOKS=true
if [ "$NO_HOOKS" = true ]; then
    INSTALL_HOOKS=false
elif [ -t 0 ]; then
    echo "The monitor can run as a status bar only, or also install the CONTEXT.md hooks"
    echo "(auto-save at the context thresholds, PreCompact, Stop, /save-context, rate-limit alerts)."
    printf "Install the CONTEXT.md hooks? [Y/n] "
    read -r ANSWER || ANSWER=""    # Ctrl-D under set -e must not abort the install
    case "$ANSWER" in
        n|N|no|NO|nao|NAO) INSTALL_HOOKS=false ;;
    esac
    echo ""
fi
if [ "$INSTALL_HOOKS" = true ]; then
    MODE_LABEL="full (status bar + CONTEXT.md hooks)"
    TOTAL_STEPS=7
else
    MODE_LABEL="monitor-only (status bar)"
    TOTAL_STEPS=5
fi
echo "Mode: $MODE_LABEL"
echo ""

STEP_NO=0
step() { STEP_NO=$((STEP_NO + 1)); echo "[$STEP_NO/$TOTAL_STEPS] $1"; }

# Files that only exist in a full install; a monitor-only install removes them.
# post-worktree-sync.sh is NOT in this list: it copies the status bar into new
# EnterWorktree worktrees, which a monitor-only install wants just as much.
CONTEXT_HOOK_FILES=(save-context.sh pre-compact.sh stop-hook.sh)

# -----------------------------------------------------------------------
# STEP 1: Clean up previous install
# -----------------------------------------------------------------------
step "Cleaning up previous install..."
cleaned=false

# v1 used a separate .claude-code/ directory
if [ -d "$ROOT/.claude-code" ]; then
    rm -rf "$ROOT/.claude-code"
    echo "      Removed .claude-code/"; cleaned=true
fi

# Remove old hook file names used in previous versions
for old_hook in monitor.sh token-monitor.sh threshold-monitor.sh context-monitor.sh; do
    if [ -f "$HOOKS_DIR/$old_hook" ]; then
        rm -f "$HOOKS_DIR/$old_hook"
        echo "      Removed old hook: $old_hook"; cleaned=true
    fi
done

# Monitor-only: a previous full install leaves hooks that would now be orphaned
if [ "$INSTALL_HOOKS" = false ]; then
    for h in "${CONTEXT_HOOK_FILES[@]}"; do
        if [ -f "$HOOKS_DIR/$h" ]; then
            rm -f "$HOOKS_DIR/$h"
            echo "      Removed context hook: $h"; cleaned=true
        fi
    done
    if [ -f "$CMDS_DIR/save-context.md" ]; then
        rm -f "$CMDS_DIR/save-context.md"
        echo "      Removed /save-context slash command"; cleaned=true
    fi
    rmdir "$CMDS_DIR" 2>/dev/null || true
    for m in pending-context-save.json pending-5h-alert.json pending-weekly-alert.json; do
        [ -f "$CLAUDE_DIR/$m" ] && rm -f "$CLAUDE_DIR/$m" && cleaned=true
    done
fi

# Reset threshold state so all thresholds fire fresh after reinstall
if [ -f "$CLAUDE_DIR/threshold-state.json" ]; then
    rm -f "$CLAUDE_DIR/threshold-state.json"
    echo "      Reset threshold-state.json"; cleaned=true
fi

[ "$cleaned" = false ] && echo "      Nothing to clean"
echo "[OK] Cleanup done"

# -----------------------------------------------------------------------
# STEP 2: Create directories
# -----------------------------------------------------------------------
if [ "$INSTALL_HOOKS" = true ]; then
    step "Creating .claude/hooks/ and .claude/commands/..."
    mkdir -p "$HOOKS_DIR" "$CMDS_DIR"
else
    step "Creating .claude/hooks/..."
    mkdir -p "$HOOKS_DIR"
fi
echo "[OK] Directories ready"

# -----------------------------------------------------------------------
# STEP 2b: monitor-config.json (create with defaults, or merge missing
# fields into an existing file so reinstalls pick up new config keys
# without wiping the user's existing customizations)
# -----------------------------------------------------------------------
CFG_FILE_INSTALL="$CLAUDE_DIR/monitor-config.json"
# The install mode owns the three save_on_* keys: they are rewritten on every
# install so a monitor-only project never spawns hooks it does not have, and a
# later full install turns the features back on. Every other key is the user's.
SAVE_FLAG=$([ "$INSTALL_HOOKS" = true ] && echo true || echo false)
if [ ! -f "$CFG_FILE_INSTALL" ]; then
    cat > "$CFG_FILE_INSTALL" << CFG_EOF
{
  "show_repo":    true,
  "show_branch":  true,
  "show_context": true,
  "show_5h":      true,
  "show_reset":   true,
  "show_week":    true,
  "show_cost":    true,
  "show_model":   true,
  "save_on_context_threshold":       $SAVE_FLAG,
  "save_on_5h_threshold":            $SAVE_FLAG,
  "rate_limit_5h_threshold_pct":     96,
  "save_on_weekly_threshold":        $SAVE_FLAG,
  "rate_limit_weekly_threshold_pct": 96,
  "autocompact_buffer_tokens":       33000,
  "context_thresholds_pct":          [70, 85, 95]
}
CFG_EOF
    echo "[OK] .claude/monitor-config.json created with defaults"
elif command -v python3 &>/dev/null; then
    python3 - "$CFG_FILE_INSTALL" "$SAVE_FLAG" <<'PY'
import json, sys
path = sys.argv[1]
mode_flag = (sys.argv[2] == "true")
defaults = {
    "show_repo": True, "show_branch": True, "show_context": True,
    "show_5h": True, "show_reset": True, "show_week": True,
    "show_cost": True, "show_model": True,
    "save_on_context_threshold": mode_flag,
    "save_on_5h_threshold": mode_flag, "rate_limit_5h_threshold_pct": 96,
    "save_on_weekly_threshold": mode_flag, "rate_limit_weekly_threshold_pct": 96,
    "autocompact_buffer_tokens": 33000, "context_thresholds_pct": [70, 85, 95],
}
mode_keys = ["save_on_context_threshold", "save_on_5h_threshold", "save_on_weekly_threshold"]
try:
    with open(path) as f:
        cfg = json.load(f)
except Exception:
    print("[WARN] .claude/monitor-config.json exists but could not be parsed - left untouched")
    sys.exit(0)
missing = [k for k in defaults if k not in cfg]
for k in missing:
    cfg[k] = defaults[k]
flipped = [k for k in mode_keys if bool(cfg.get(k)) != mode_flag]
for k in flipped:
    cfg[k] = mode_flag
if missing or flipped:
    with open(path, "w") as f:
        json.dump(cfg, f, indent=2)
    if missing:
        print(f"[OK] .claude/monitor-config.json updated with new fields: {', '.join(missing)}")
    if flipped:
        print(f"[OK] .claude/monitor-config.json set {', '.join(flipped)} = {str(mode_flag).lower()} for this install mode")
else:
    print("[OK] .claude/monitor-config.json kept (already up to date)")
PY
else
    echo "[OK] .claude/monitor-config.json kept (already exists, python3 unavailable to check for new fields)"
fi

# -----------------------------------------------------------------------
# STEP 3: Hook scripts
# -----------------------------------------------------------------------
step "Writing hook scripts..."

# ---- statusline-monitor.sh ----
cat > "$HOOKS_DIR/statusline-monitor.sh" << 'HOOK_EOF'
#!/usr/bin/env bash
# Reads JSON from stdin, prints one status line.
# All usage data (5h, weekly, reset time) comes directly from rate_limits in the payload.

raw=$(cat)
[ -z "$raw" ] && exit 0

# Piping into `python3 - <<'PY' ... PY` doesn't work: the heredoc IS the
# process's stdin (that's how `-` reads the script), so it always wins over
# a preceding pipe and sys.stdin.read() inside the script sees EOF, not the
# payload. Write the payload to a temp file and pass its path via argv instead.
RAW_TMP=$(mktemp 2>/dev/null || echo "/tmp/.tm_raw_$$")
printf '%s' "$raw" > "$RAW_TMP"
trap 'rm -f "$RAW_TMP"' EXIT

# Parse all fields in one python3 pass (avoids multiple subshells)
if command -v python3 &>/dev/null; then
    eval "$(python3 - "$RAW_TMP" <<'PY'
import sys, json, datetime

try:
    with open(sys.argv[1]) as f:
        d = json.load(f)
except Exception:
    sys.exit(0)

import math, os, re
cw      = d.get("context_window", {})
rl      = d.get("rate_limits", {})
fh      = rl.get("five_hour", {})
sd      = rl.get("seven_day", {})
ws      = d.get("workspace", {})
cost_d  = d.get("cost", {})
model_d = d.get("model", {})

cost        = float(cost_d.get("total_cost_usd", 0))
model       = model_d.get("display_name", "Claude")
project_dir = ws.get("project_dir", ws.get("current_dir", d.get("cwd", "")))

# "claude-haiku-5-5" -> "Haiku 5.5", "haiku" -> "Haiku", "claude-opus-4-6[1m]" -> "Opus 4.6"
def model_label(value):
    words, nums = [], []
    for p in re.sub(r"\[.*\]$", "", re.sub(r"^claude-", "", value)).split("-"):
        if not p or re.fullmatch(r"\d{8}", p): continue   # 8 digits = release date
        (nums if p.isdigit() else words).append(p)
    name = " ".join(words)
    if name: name = name[0].upper() + name[1:]
    return " ".join(x for x in (name, ".".join(nums)) if x)

# Models of the subagents still running in this session, as " + Haiku 5.5 + 2x Opus 5.6".
# The payload only describes the main session. Each subagent writes
# <transcript minus .jsonl>/subagents/agent-<id>.meta.json with its model, and gets
# finished=true there when it ends. That layout is Claude Code internals, not a
# documented contract - so any surprise here means "no suffix", never a broken bar.
def subagent_suffix(transcript_path):
    try:
        if not transcript_path: return ""
        sub_dir = os.path.join(re.sub(r"\.jsonl$", "", transcript_path), "subagents")
        if not os.path.isdir(sub_dir): return ""
        with os.scandir(sub_dir) as it:
            times = {e.name: e.stat().st_mtime for e in it if e.name.startswith("agent-") and e.is_file()}
        # An interrupted subagent never gets finished=true, so one whose meta and transcript
        # have both been untouched for 15 minutes counts as gone. Timestamps first: old
        # metas are never opened.
        import time
        cutoff = time.time() - 15 * 60
        counts = {}
        for name, mtime in times.items():
            if not name.endswith(".meta.json"): continue
            if max(mtime, times.get(name[:-len(".meta.json")] + ".jsonl", 0)) < cutoff: continue
            try:
                with open(os.path.join(sub_dir, name), encoding="utf-8-sig") as f: m = json.load(f)
            except Exception:
                continue
            if not isinstance(m, dict) or m.get("finished") is True or not isinstance(m.get("model"), str): continue
            label = model_label(m["model"])
            if label: counts[label] = counts.get(label, 0) + 1
        if not counts: return ""
        return " + " + " + ".join(f"{counts[n]}x {n}" if counts[n] > 1 else n for n in sorted(counts))
    except Exception:
        return ""

model = str(model) + subagent_suffix(str(d.get("transcript_path") or ""))

# -- monitor-config.json keys this block needs --
# 1 to 3 whole percentages (1-100), ascending; of more than 3 the highest win.
# Anything unusable falls back to 70/85/95.
def threshold_list(value):
    out = set()
    for x in (value if isinstance(value, list) else [value]):
        if x is None or isinstance(x, bool): continue
        if isinstance(x, float) and x.is_integer(): x = int(x)
        try: n = int(str(x))
        except ValueError: continue
        if 1 <= n <= 100: out.add(n)
    return sorted(out)[-3:] or [70, 85, 95]

buffer_tokens = 33000
thresholds    = [70, 85, 95]
try:
    with open(os.path.join(project_dir, ".claude", "monitor-config.json"), encoding="utf-8-sig") as f:
        mc = json.load(f)
    if mc.get("autocompact_buffer_tokens") is not None: buffer_tokens = int(mc["autocompact_buffer_tokens"])
    if mc.get("context_thresholds_pct") is not None:    thresholds = threshold_list(mc["context_thresholds_pct"])
except Exception:
    pass

# -- Auto-compact trigger --
# The payload only carries the model's full window (context_window_size). Claude Code
# compacts earlier, at its auto-compact window minus a margin, and does not expose
# that window to the status line - so it is resolved here the way Claude Code does:
# env var, then managed / project-local / project / user settings.

# "auto", a token count, or None. Accepts 500000, "500k", "1M", and a bare 100-1000 (thousands).
def window_tokens(value):
    if value is None or isinstance(value, bool): return None
    s = str(value).strip()
    if s.lower() == "auto": return "auto"
    m = re.match(r"^(\d+(?:\.\d+)?)\s*([kKmM]?)$", s)
    if not m: return None
    n = float(m.group(1)); suffix = m.group(2).lower()
    if suffix == "k":   n *= 1000
    elif suffix == "m": n *= 1000000
    elif 100 <= n <= 1000: n *= 1000
    return int(n) if n >= 100000 else None

# Strongest scope first
def settings_files(project_dir):
    # CLAUDE_MONITOR_MANAGED_SETTINGS: same override the PowerShell hook has, for tests
    managed = os.environ.get("CLAUDE_MONITOR_MANAGED_SETTINGS")
    if not managed:
        if sys.platform == "darwin":
            managed = "/Library/Application Support/ClaudeCode/managed-settings.json"
        elif sys.platform in ("win32", "cygwin", "msys"):
            managed = os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "ClaudeCode", "managed-settings.json")
        else:
            managed = "/etc/claude-code/managed-settings.json"
    user_dir = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    return [managed,
            os.path.join(project_dir, ".claude", "settings.local.json"),
            os.path.join(project_dir, ".claude", "settings.json"),
            os.path.join(user_dir, "settings.json")]

# Tokens at which auto-compaction runs; 0 when the model window is unknown.
def resolve_trigger(model_id, model_window, buffer, files):
    if model_window <= 0: return 0
    window  = window_tokens(os.environ.get("CLAUDE_CODE_AUTO_COMPACT_WINDOW"))
    enabled = None
    # modelSettings is keyed by model id; a "[1m]" style suffix may or may not be part of the key
    ids = [i for i in dict.fromkeys([model_id, re.sub(r"\[.*\]$", "", model_id)]) if i]
    for path in files:
        if window is not None and enabled is not None: break
        try:
            with open(path, encoding="utf-8-sig") as f: st = json.load(f)
        except Exception:
            continue
        if not isinstance(st, dict): continue
        if enabled is None and isinstance(st.get("autoCompactEnabled"), bool): enabled = st["autoCompactEnabled"]
        # First file with a value wins, "auto" included; per-model beats top-level inside a file
        ms = st.get("modelSettings") if isinstance(st.get("modelSettings"), dict) else {}
        for i in ids:
            if window is None and isinstance(ms.get(i), dict): window = window_tokens(ms[i].get("autoCompactWindow"))
        if window is None: window = window_tokens(st.get("autoCompactWindow"))
    # Auto-compaction off: the only limit left is the model window itself
    if enabled is False: return model_window
    if window is None or window == "auto": window = 400000 if model_window >= 1000000 else model_window
    trigger = min(window, model_window) - buffer
    return trigger if trigger > 0 else model_window

# context_window_size is the correct field name (not budget_tokens).
# total_input_tokens already includes cache tokens - do not add cache fields again.
# The denominator is the auto-compact trigger, not context_window_size: 100% means
# "compaction runs now". We take the max of our own count and Claude Code's
# (current_usage, else used_percentage) to never underestimate.
budget      = int(cw.get("context_window_size") or 0)
tok_in      = int(cw.get("total_input_tokens") or 0)
tok_out     = int(cw.get("total_output_tokens") or 0)
tokens_used = tok_in + tok_out

trigger_tokens = resolve_trigger(str(model_d.get("id") or ""), budget, buffer_tokens, settings_files(project_dir))

api_pct  = int(cw.get("used_percentage") or 0)
calc_pct = 0
if trigger_tokens > 0:
    # Without current_usage, used_percentage stays as the payload gives it: it is relative to
    # the auto-compact window since Claude Code 2.1.336 and to the full window before, so
    # rescaling would be wrong on one of them. Unscaled it is a safe floor on both.
    cu = cw.get("current_usage")
    if isinstance(cu, dict):
        api_tokens = sum(int(cu.get(k) or 0) for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"))
        api_pct = math.ceil(api_tokens * 100.0 / trigger_tokens)
    calc_pct = math.ceil(tokens_used * 100.0 / trigger_tokens)
pct = max(calc_pct, api_pct)

pct_5h   = int(fh.get("used_percentage", 0))
pct_week = int(sd.get("used_percentage", 0))
resets_at = int(fh.get("resets_at", 0))
resets_at_wk = int(sd.get("resets_at", 0))

reset_str = "?"
if resets_at:
    try:
        dt = datetime.datetime.fromtimestamp(resets_at, tz=datetime.timezone.utc).astimezone()
        reset_str = dt.strftime("%H:%M")
    except Exception:
        pass
# Weekly reset is days away, so it carries the date too
reset_str_wk = "?"
if resets_at_wk:
    try:
        dt = datetime.datetime.fromtimestamp(resets_at_wk, tz=datetime.timezone.utc).astimezone()
        reset_str_wk = dt.strftime("%d/%m %H:%M")
    except Exception:
        pass

def fmt(t):
    if t >= 1000000: return f"{t/1000000:.1f}M"
    if t >= 1000:    return f"{t//1000}k"
    return str(t)

# Always in k (e.g. 167k, 467k) so the used/total pair reads on one scale
def fmt_budget(t):
    if t >= 1000: return f"{t//1000}k"
    return str(t)

tok_str = fmt(tokens_used)
if trigger_tokens > 0:
    tok_str = f"{tok_str}/{fmt_budget(trigger_tokens)}"

# String fields go through shlex.quote: eval'd by bash below, and real values
# (e.g. model display names like "Claude Sonnet 5") contain spaces that would
# otherwise be parsed as separate, unintended commands.
import shlex
print(f"PCT={pct}")
print(f"TOKENS_USED={tokens_used}")
print(f"COST={cost:.3f}")
print(f"MODEL={shlex.quote(model)}")
print(f"PROJECT_DIR={shlex.quote(project_dir)}")
print(f"PCT_5H={pct_5h}")
print(f"PCT_WEEK={pct_week}")
print(f"RESETS_AT={resets_at}")
print(f"RESET_STR={shlex.quote(reset_str)}")
print(f"RESETS_AT_WK={resets_at_wk}")
print(f"RESET_STR_WK={shlex.quote(reset_str_wk)}")
print(f"TOK_STR={shlex.quote(tok_str)}")
print(f"THRESHOLDS={shlex.quote(' '.join(str(t) for t in thresholds))}")
print(f"SESSION_ID={shlex.quote(str(d.get('session_id') or ''))}")
PY
    )"
elif command -v jq &>/dev/null; then
    BUDGET=$(echo "$raw" | jq -r '.context_window.context_window_size // 0')
    TOKENS_USED=$(echo "$raw" | jq -r '(.context_window.total_input_tokens // 0) + (.context_window.total_output_tokens // 0)')
    API_PCT=$(echo "$raw" | jq -r '.context_window.used_percentage // 0')
    MODEL_ID=$(echo "$raw" | jq -r '.model.id // ""')
    SESSION_ID=$(echo "$raw" | jq -r '.session_id // ""')
    PROJECT_DIR=$(echo "$raw" | jq -r '.workspace.project_dir // .workspace.current_dir // .cwd // ""')

    # Same rules as the python path above, in jq + awk.
    BUFFER=33000; THRESHOLDS_RAW=""
    if [ -f "$PROJECT_DIR/.claude/monitor-config.json" ]; then
        BUFFER=$(jq -r '.autocompact_buffer_tokens // 33000' "$PROJECT_DIR/.claude/monitor-config.json" 2>/dev/null || echo 33000)
        THRESHOLDS_RAW=$(jq -r '.context_thresholds_pct | if type=="array" then .[] else . end | tostring' "$PROJECT_DIR/.claude/monitor-config.json" 2>/dev/null)
    fi
    # Up to 3 whole percentages (1-100), ascending, highest kept; default when none is usable
    THRESHOLDS=$(printf '%s\n' "$THRESHOLDS_RAW" | grep -E '^[0-9]+$' | awk '$1 >= 1 && $1 <= 100' | sort -n -u | tail -3 | tr '\n' ' ')

    # Prints "auto", a token count, or nothing
    window_tokens() {
        awk -v v="$1" 'BEGIN {
            v = tolower(v); gsub(/^[ \t]+|[ \t]+$/, "", v)
            if (v == "auto") { print "auto"; exit }
            if (v !~ /^[0-9]+(\.[0-9]+)?[ \t]*[km]?$/) exit
            n = v + 0
            if (v ~ /k$/) n *= 1000; else if (v ~ /m$/) n *= 1000000; else if (n >= 100 && n <= 1000) n *= 1000
            if (n >= 100000) printf "%d\n", n
        }'
    }

    # $1 model id, $2 model window, $3 buffer -> tokens at which auto-compaction runs
    resolve_trigger_jq() {
        local window enabled="" f v e managed
        [ "${2:-0}" -gt 0 ] 2>/dev/null || { echo 0; return; }
        window=$(window_tokens "${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-}")
        case "$(uname -s)" in
            Darwin)               managed="/Library/Application Support/ClaudeCode/managed-settings.json" ;;
            MINGW*|MSYS*|CYGWIN*) managed="${PROGRAMFILES:-C:/Program Files}/ClaudeCode/managed-settings.json" ;;
            *)                    managed="/etc/claude-code/managed-settings.json" ;;
        esac
        managed="${CLAUDE_MONITOR_MANAGED_SETTINGS:-$managed}"
        # Strongest scope first; the first file with a value wins, "auto" included
        for f in "$managed" "$PROJECT_DIR/.claude/settings.local.json" "$PROJECT_DIR/.claude/settings.json" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"; do
            [ -n "$window" ] && [ -n "$enabled" ] && break
            [ -f "$f" ] || continue
            if [ -z "$enabled" ]; then
                e=$(jq -r 'if (.autoCompactEnabled | type) == "boolean" then .autoCompactEnabled else empty end' "$f" 2>/dev/null)
                [ -n "$e" ] && enabled="$e"
            fi
            if [ -z "$window" ]; then
                # per-model (exact id, then id without a "[1m]" style suffix) before top-level
                while IFS= read -r v; do
                    [ -z "$window" ] && window=$(window_tokens "$v")
                done < <(jq -r --arg m "$1" '(.modelSettings[$m].autoCompactWindow?, .modelSettings[($m | sub("\\[.*\\]$"; ""))].autoCompactWindow?, .autoCompactWindow?) | select(. != null) | tostring' "$f" 2>/dev/null)
            fi
        done
        # Auto-compaction off: the only limit left is the model window itself
        if [ "$enabled" = "false" ]; then echo "$2"; return; fi
        if [ -z "$window" ] || [ "$window" = "auto" ]; then
            if [ "$2" -ge 1000000 ]; then window=400000; else window=$2; fi
        fi
        [ "$window" -gt "$2" ] && window=$2
        local t=$(( window - $3 ))
        [ "$t" -le 0 ] && t=$2
        echo "$t"
    }

    TRIGGER_TOKENS=$(resolve_trigger_jq "$MODEL_ID" "${BUDGET:-0}" "${BUFFER:-33000}")
    CALC_PCT=0
    if [ "${TRIGGER_TOKENS:-0}" -gt 0 ] 2>/dev/null; then
        # Claude Code's own count: current_usage when present. Otherwise used_percentage is kept
        # as given - what it is a percentage of changed in Claude Code 2.1.336, so no rescaling.
        API_TOKENS=$(echo "$raw" | jq -r 'if (.context_window.current_usage | type) == "object" then (.context_window.current_usage | (.input_tokens // 0) + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0)) else empty end')
        CALC_PCT=$(awk "BEGIN { x=$TOKENS_USED*100.0/$TRIGGER_TOKENS; i=int(x); printf \"%d\", (x>i)?i+1:i }")
        [ -n "$API_TOKENS" ] && API_PCT=$(awk "BEGIN { x=$API_TOKENS*100.0/$TRIGGER_TOKENS; i=int(x); printf \"%d\", (x>i)?i+1:i }")
    fi
    API_PCT=${API_PCT%.*}
    PCT=$(( CALC_PCT > API_PCT ? CALC_PCT : API_PCT ))
    COST=$(echo "$raw"  | jq -r '.cost.total_cost_usd // 0')
    # shortcut: no subagent models without python3, port subagent_suffix to jq if jq-only installs matter
    MODEL=$(echo "$raw" | jq -r '.model.display_name // "Claude"')
    PCT_5H=$(echo "$raw"   | jq -r '.rate_limits.five_hour.used_percentage // 0')
    PCT_WEEK=$(echo "$raw" | jq -r '.rate_limits.seven_day.used_percentage // 0')
    RESETS_AT=$(echo "$raw" | jq -r '.rate_limits.five_hour.resets_at // 0')
    RESET_STR=$(date -d "@$RESETS_AT" +"%H:%M" 2>/dev/null || date -r "$RESETS_AT" +"%H:%M" 2>/dev/null || echo "?")
    RESETS_AT_WK=$(echo "$raw" | jq -r '.rate_limits.seven_day.resets_at // 0')
    # Weekly reset is days away, so it carries the date too
    RESET_STR_WK=$(date -d "@$RESETS_AT_WK" +"%d/%m %H:%M" 2>/dev/null || date -r "$RESETS_AT_WK" +"%d/%m %H:%M" 2>/dev/null || echo "?")
    if [ "${TRIGGER_TOKENS:-0}" -gt 0 ] 2>/dev/null; then
        TOK_STR="${TOKENS_USED}/${TRIGGER_TOKENS}"
    else
        TOK_STR="${TOKENS_USED}"
    fi
else
    exit 0
fi

PCT=${PCT%.*}

# Threshold check and save-context
CLAUDE_DIR="$PROJECT_DIR/.claude"
STATE_FILE="$CLAUDE_DIR/threshold-state.json"
CFG_FILE="$CLAUDE_DIR/monitor-config.json"
HOOKS_DIR_LOCAL="$CLAUDE_DIR/hooks"
# fired_pct = highest context threshold already fired in this cycle (0 = none)
# fired_pct/last_pct are kept per session_id under "sessions": the file is per project,
# and two sessions open in the same project must not reset or re-fire each other - with
# refreshInterval they would do it every few seconds. Rate limits are account-wide, so
# their keys stay global.
SESSION_KEY=${SESSION_ID//[^A-Za-z0-9_-]/}
SESSION_KEY=${SESSION_KEY:-_}
fired_pct=0; last_pct=0; t5h=false; last_5h_resets_at=0; tweek=false; last_week_resets_at=0
if [ -f "$STATE_FILE" ] && command -v python3 &>/dev/null; then
    read -r fired_pct last_pct t5h last_5h_resets_at tweek last_week_resets_at <<< "$(python3 - "$STATE_FILE" "$SESSION_KEY" <<'PY'
import sys, json
try:
    with open(sys.argv[1]) as f: s = json.load(f)
    # A file written before v3.9 has firedPct/lastPct at the top level: it becomes this session's state
    ent = (s["sessions"].get(sys.argv[2]) or {}) if isinstance(s.get("sessions"), dict) else s
    print(int(ent.get("firedPct",0)), int(ent.get("lastPct",0)),
          str(s.get("t5h","false")).lower(), int(s.get("last5hResetsAt",0)),
          str(s.get("tWeek","false")).lower(), int(s.get("lastWeekResetsAt",0)))
except Exception:
    print("0 0 false 0 false 0")
PY
    )"
fi

# Display toggles + save_on_* feature flags from monitor-config.json (default: all on, 96%)
save_on_ctx=true; save_on_5h=true; threshold_5h=96; save_on_week=true; threshold_week=96
show_repo=true; show_branch=true; show_context=true; show_5h=true
show_reset=true; show_week=true; show_cost=true; show_model=true
if [ -f "$CFG_FILE" ] && command -v python3 &>/dev/null; then
    read -r save_on_ctx save_on_5h threshold_5h save_on_week threshold_week show_repo show_branch show_context show_5h show_reset show_week show_cost show_model <<< "$(python3 - "$CFG_FILE" <<'PY'
import sys, json
try:
    with open(sys.argv[1]) as f: c = json.load(f)
    def b(k): return str(c.get(k, True)).lower()
    print(b("save_on_context_threshold"),
          b("save_on_5h_threshold"), int(c.get("rate_limit_5h_threshold_pct", 96)),
          b("save_on_weekly_threshold"), int(c.get("rate_limit_weekly_threshold_pct", 96)),
          b("show_repo"), b("show_branch"), b("show_context"), b("show_5h"),
          b("show_reset"), b("show_week"), b("show_cost"), b("show_model"))
except Exception:
    print("true true 96 true 96 true true true true true true true true")
PY
    )"
fi

THRESHOLDS=${THRESHOLDS:-70 85 95}
min_threshold=${THRESHOLDS%% *}
is_reset=false
[ "$last_pct" -gt 20 ] && [ "$PCT" -lt 5 ] && is_reset=true
# A compaction (or raising /autocompact mid-session) drops pct sharply and opens room for a new cycle
[ "$last_pct" -ge "$min_threshold" ] && [ "$PCT" -lt $(( min_threshold - 20 )) ] && is_reset=true
[ "$is_reset" = "true" ] && fired_pct=0

# Fire the highest newly-crossed threshold only: a jump across several boundaries
# (e.g. 60% -> 87% over 70 and 85) yields one save, not one per boundary
TRIGGER=""; crossed=0
for t in $THRESHOLDS; do [ "$PCT" -ge "$t" ] && crossed=$t; done
if [ "$crossed" -gt "$fired_pct" ]; then
    fired_pct=$crossed
    TRIGGER="threshold_${crossed}pct_used"
fi

# A new 5h window is detected by resets_at changing; that's what re-arms t5h,
# since pct5h alone can dip and climb without a window actually resetting.
if [ "${RESETS_AT:-0}" -gt 0 ] 2>/dev/null && [ "$last_5h_resets_at" -gt 0 ] 2>/dev/null && [ "$RESETS_AT" != "$last_5h_resets_at" ]; then
    t5h=false
fi
[ "${RESETS_AT:-0}" -gt 0 ] 2>/dev/null && last_5h_resets_at="$RESETS_AT"

TRIGGER_5H=false
if [ "$save_on_5h" = "true" ] && [ "${PCT_5H:-0}" -ge "$threshold_5h" ] 2>/dev/null && [ "$t5h" = "false" ]; then
    t5h=true
    TRIGGER_5H=true
fi

# Weekly rate-limit threshold: same re-arm rule as 5h, keyed off seven_day.resets_at.
if [ "${RESETS_AT_WK:-0}" -gt 0 ] 2>/dev/null && [ "$last_week_resets_at" -gt 0 ] 2>/dev/null && [ "$RESETS_AT_WK" != "$last_week_resets_at" ]; then
    tweek=false
fi
[ "${RESETS_AT_WK:-0}" -gt 0 ] 2>/dev/null && last_week_resets_at="$RESETS_AT_WK"

TRIGGER_WEEK=false
if [ "$save_on_week" = "true" ] && [ "${PCT_WEEK:-0}" -ge "$threshold_week" ] 2>/dev/null && [ "$tweek" = "false" ]; then
    tweek=true
    TRIGGER_WEEK=true
fi

# save_on_context_threshold=false (monitor-only install): the threshold state is
# still tracked, but nothing is spawned and no marker is dropped. Same when
# save-context.sh itself is absent, whatever a hand-edited config says.
[ "$save_on_ctx" = "true" ] || TRIGGER=""
if [ ! -x "$HOOKS_DIR_LOCAL/save-context.sh" ]; then
    TRIGGER=""; TRIGGER_5H=false; TRIGGER_WEEK=false
fi

if command -v python3 &>/dev/null; then
    python3 -c "
import json, os, time
now = int(time.time())
try:
    with open('$STATE_FILE') as f: sessions = json.load(f).get('sessions')
except Exception:
    sessions = None
if not isinstance(sessions, dict): sessions = {}
sessions['$SESSION_KEY'] = {'firedPct': $fired_pct, 'lastPct': $PCT, 'seenAt': now}
# Sessions not seen for 30 days are gone for good; drop them so the file cannot grow forever
sessions = {k: v for k, v in sessions.items() if isinstance(v, dict) and now - int(v.get('seenAt', 0)) <= 2592000}
s = {
    'sessions': sessions,
    't5h': $( [ "$t5h" = "true" ] && echo 'True' || echo 'False' ),
    'last5hResetsAt': $last_5h_resets_at,
    'tWeek': $( [ "$tweek" = "true" ] && echo 'True' || echo 'False' ),
    'lastWeekResetsAt': $last_week_resets_at,
}
os.makedirs('$CLAUDE_DIR', exist_ok=True)
with open('$STATE_FILE','w') as f: json.dump(s, f)
" 2>/dev/null || true
fi

if [ -n "$TRIGGER" ]; then
    # Snapshot first: save-context.sh only refreshes the git blocks and preserves
    # whatever prose is already in the file, so something is always on disk.
    "$HOOKS_DIR_LOCAL/save-context.sh" "$TRIGGER" "$PROJECT_DIR" &

    # The prose sections are the point, and a shell script cannot write them: it
    # has no access to the conversation. statusline stdout is terminal-only and
    # invisible to the model, so leave a marker for stop-hook.sh - the one hook
    # whose stdout Claude Code feeds back - to turn into a decision:block.
    if command -v python3 &>/dev/null; then
        python3 -c "
import json, time
p = {'pct': $PCT, 'threshold': $crossed, 'trigger': '$TRIGGER', 'createdAt': int(time.time())}
with open('$CLAUDE_DIR/pending-context-save.json', 'w') as f: json.dump(p, f)
" 2>/dev/null || true
    fi
elif [ -f "$CLAUDE_DIR/pending-context-save.json" ]; then
    # Normally consumed by the very next Stop hook. If it is still around an hour
    # later the turn never ended; drop it so a stale alert cannot fire out of context.
    if command -v python3 &>/dev/null; then
        python3 -c "
import json, os, time
p = '$CLAUDE_DIR/pending-context-save.json'
try:
    with open(p) as f: d = json.load(f)
    if time.time() - float(d.get('createdAt', 0)) > 3600: os.remove(p)
except Exception:
    try: os.remove(p)
    except Exception: pass
" 2>/dev/null || true
    fi
fi

if [ "$TRIGGER_5H" = "true" ]; then
    "$HOOKS_DIR_LOCAL/save-context.sh" "threshold_5h_ratelimit" "$PROJECT_DIR" &
    # Leaves a marker for stop-hook.sh, which is the only hook Claude Code
    # actually feeds back to the model - statusline output here is terminal-only.
    if command -v python3 &>/dev/null; then
        python3 -c "
import json
a = {'pct5h': $PCT_5H, 'threshold': $threshold_5h, 'resetsAt': ${RESETS_AT:-0}, 'resetStr': '$RESET_STR'}
with open('$CLAUDE_DIR/pending-5h-alert.json', 'w') as f: json.dump(a, f)
" 2>/dev/null || true
    fi
fi

if [ "$TRIGGER_WEEK" = "true" ]; then
    "$HOOKS_DIR_LOCAL/save-context.sh" "threshold_weekly_ratelimit" "$PROJECT_DIR" &
    if command -v python3 &>/dev/null; then
        python3 -c "
import json
a = {'pctWeek': $PCT_WEEK, 'threshold': $threshold_week, 'resetsAt': ${RESETS_AT_WK:-0}, 'resetStr': '$RESET_STR_WK'}
with open('$CLAUDE_DIR/pending-weekly-alert.json', 'w') as f: json.dump(a, f)
" 2>/dev/null || true
    fi
fi

# ANSI colors
ESC=$'\e'
RST="${ESC}[0m"
BOLD="${ESC}[1m"
DIM="${ESC}[2m"
RED="${ESC}[31m"
YEL="${ESC}[33m"
GRN="${ESC}[32m"
CYN="${ESC}[36m"
MAG="${ESC}[35m"
BLU="${ESC}[34m"

# Progress bar
BAR_WIDTH=20
filled=$(( PCT * BAR_WIDTH / 100 ))
bar=""
for (( i=0; i<BAR_WIDTH; i++ )); do
    if (( i < filled )); then
        if   (( PCT >= 85 )); then bar+="${RED}#${RST}"
        elif (( PCT >= 70 )); then bar+="${YEL}#${RST}"
        else                       bar+="${GRN}#${RST}"; fi
    else
        bar+="${DIM}-${RST}"
    fi
done

if   (( PCT >= 95 )); then alert="${RED}CRIT${RST}"
elif (( PCT >= 85 )); then alert="${YEL}WARN${RST}"
elif (( PCT >= 70 )); then alert="${YEL} ATN${RST}"
elif (( PCT >= 20 )); then alert="${GRN}  OK${RST}"
else                       alert="${CYN}FREE${RST}"; fi

# Git info
repo=""; branch=""
if [ -n "$PROJECT_DIR" ] && [ -d "$PROJECT_DIR/.git" ]; then
    branch=$(git -C "$PROJECT_DIR" symbolic-ref --short HEAD 2>/dev/null || echo "")
    repo=$(basename "$(git -C "$PROJECT_DIR" rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null || echo "")
fi

cost_str=$(LC_NUMERIC=C printf '%.3f' "$COST")
sep="${DIM}|${RST}"

parts=()
[ "$show_repo"    = "true" ] && [ -n "$repo" ]   && parts+=("${BOLD}${YEL}${repo}${RST}")
[ "$show_branch"  = "true" ] && [ -n "$branch" ] && parts+=("${BOLD}${CYN}(${branch})${RST}")
[ "$show_context" = "true" ] && parts+=("${alert} [${bar}] ${PCT}% (${TOK_STR})")

rate_str=""
[ "$show_5h"    = "true" ] && rate_str="${MAG}5h: ${PCT_5H}%${RST}"
if [ "$show_reset" = "true" ]; then
    if [ -n "$rate_str" ]; then rate_str="$rate_str  reset ${RESET_STR}"; else rate_str="reset ${RESET_STR}"; fi
fi
[ -n "$rate_str" ] && parts+=("$rate_str")

[ "$show_week"  = "true" ] && parts+=("${BLU}Week: ${PCT_WEEK}%${RST}")
[ "$show_cost"  = "true" ] && parts+=("${YEL}\$${cost_str}${RST}")
[ "$show_model" = "true" ] && parts+=("${CYN}${MODEL}${RST}")

out=""
for i in "${!parts[@]}"; do
    [ $i -gt 0 ] && out+=" $sep "
    out+="${parts[$i]}"
done
echo -e "$out"
HOOK_EOF
chmod +x "$HOOKS_DIR/statusline-monitor.sh"
echo "      statusline-monitor.sh"

if [ "$INSTALL_HOOKS" = true ]; then

# ---- save-context.sh ----
cat > "$HOOKS_DIR/save-context.sh" << 'HOOK_EOF'
#!/usr/bin/env bash
# Shared save-context logic - called by pre-compact.sh and by the statusline
# fallback save. This script CANNOT see the conversation, so it can only ever
# fill the git blocks. The prose sections are written by Claude itself, driven by
# stop-hook.sh; this script must therefore preserve any prose it finds instead of
# flattening it back to placeholders.
TRIGGER="${1:-manual}"
PROJECT_ROOT="${2:-${CLAUDE_PROJECT_DIR:-$(pwd)}}"

TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date +"%Y-%m-%dT%H:%M:%SZ")
PROJECT_NAME=$(basename "$PROJECT_ROOT")
CONTEXT_FILE="$PROJECT_ROOT/CONTEXT.md"

GIT_LOG=""
GIT_DIFF=""
GIT_STATUS=""
if command -v git &>/dev/null && git -C "$PROJECT_ROOT" rev-parse --git-dir &>/dev/null 2>&1; then
    GIT_LOG=$(git -C "$PROJECT_ROOT" log --oneline -15 2>/dev/null || echo "")
    GIT_DIFF=$(git -C "$PROJECT_ROOT" diff HEAD --stat 2>/dev/null || echo "")
    GIT_STATUS=$(git -C "$PROJECT_ROOT" status --short 2>/dev/null || echo "")
fi

PRESERVED=""
if command -v python3 &>/dev/null; then
    PRESERVED=$(CTX_FILE="$CONTEXT_FILE" CTX_TRIGGER="$TRIGGER" CTX_TIMESTAMP="$TIMESTAMP" \
        CTX_NAME="$PROJECT_NAME" CTX_GITLOG="$GIT_LOG" CTX_GITDIFF="$GIT_DIFF" \
        CTX_GITSTATUS="$GIT_STATUS" python3 - <<'PY'
import os, re

path      = os.environ['CTX_FILE']
trigger   = os.environ['CTX_TRIGGER']
timestamp = os.environ['CTX_TIMESTAMP']
name      = os.environ['CTX_NAME']

prose_order = ["Current Status", "In Progress", "Technical Decisions",
               "Relevant Files", "Next Steps", "Known Issues"]
placeholders = {
    "Current Status": "[What is working and completed this session]",
    "In Progress": "[What was being developed - be specific: which file, which feature, where you stopped]",
    "Technical Decisions": "[Architecture choices and WHY - not just conclusions]",
    "Relevant Files": "[Key files touched this session, one line of description each]",
    "Next Steps": "1. [Most urgent - be concrete]\n2. [Second priority]\n3. [Third priority]",
    "Known Issues": "[Bugs, technical debt, limitations]",
}

# A section counts as empty when every line is blank or a [bracketed] placeholder.
# Markdown links and task items are safe: "[text](url)" and "- [ ] item" do not end in "]".
def is_empty(body):
    if not body:
        return True
    for line in body.splitlines():
        t = line.strip()
        if not t:
            continue
        if re.match(r'^\[.*\]$', t):
            continue
        if re.match(r'^\d+\.\s*\[.*\]$', t):
            continue
        if re.match(r'^[-*]\s*\[.*\]$', t):
            continue
        return False
    return True

# Split into "## Heading" -> body. Fenced blocks are skipped so a commit subject
# starting with "##" inside the git blocks cannot open a section.
sections = {}
try:
    with open(path, encoding='utf-8') as f:
        text = f.read()
    text = re.sub(r'\r?\n---\r?\nLast updated:.*\Z', '', text, flags=re.S)
    cur, buf, fence = None, [], False
    for line in text.splitlines():
        if re.match(r'^\s*```', line):
            fence = not fence
        if not fence:
            m = re.match(r'^##\s+(.+?)\s*$', line)
            if m:
                if cur:
                    sections[cur] = "\n".join(buf)
                cur, buf = m.group(1), []
                continue
        if cur is not None:
            buf.append(line)
    if cur:
        sections[cur] = "\n".join(buf)
except Exception:
    sections = {}

preserved = 0
blocks = []
for nm in prose_order:
    body = sections.get(nm)
    if not is_empty(body):
        blocks.append("## %s\n\n%s" % (nm, body.strip("\r\n")))
        preserved += 1
    else:
        blocks.append("## %s\n\n%s" % (nm, placeholders[nm]))

out = """---
trigger: {trigger}
saved_at: {ts}
---

# Context -- {name}

> Saved at: {ts}
> Trigger: {trigger}

## Git Log (last 15)
```
{gitlog}
```

## Pending Changes
```
{gitdiff}
```

## Git Status
```
{gitstatus}
```

{prose}

---
Last updated: {ts}
Generated by Claude Code Token Monitor ({trigger})
""".format(trigger=trigger, ts=timestamp, name=name,
           gitlog=os.environ.get('CTX_GITLOG', ''),
           gitdiff=os.environ.get('CTX_GITDIFF', ''),
           gitstatus=os.environ.get('CTX_GITSTATUS', ''),
           prose="\n\n".join(blocks))

with open(path, 'w', encoding='utf-8') as f:
    f.write(out)
print(preserved)
PY
) || PRESERVED=""
fi

# Anything that is not a plain number means the python3 path never ran: absent, or
# present but a stub (the Windows Store shim does this). Fall back to the
# placeholder-only template - git blocks stay fresh, but prose Claude wrote is lost.
case "$PRESERVED" in
''|*[!0-9]*)
    PRESERVED=0
    cat > "$CONTEXT_FILE" << CONTEXT_EOF
---
trigger: $TRIGGER
saved_at: $TIMESTAMP
---

# Context -- $PROJECT_NAME

> Saved at: $TIMESTAMP
> Trigger: $TRIGGER

## Git Log (last 15)
\`\`\`
$GIT_LOG
\`\`\`

## Pending Changes
\`\`\`
$GIT_DIFF
\`\`\`

## Git Status
\`\`\`
$GIT_STATUS
\`\`\`

## Current Status
[What is working and completed this session]

## In Progress
[What was being developed - be specific: which file, which feature, where you stopped]

## Technical Decisions
[Architecture choices and WHY - not just conclusions]

## Relevant Files
[Key files touched this session, one line of description each]

## Next Steps
1. [Most urgent - be concrete]
2. [Second priority]
3. [Third priority]

## Known Issues
[Bugs, technical debt, limitations]

---
Last updated: $TIMESTAMP
Generated by Claude Code Token Monitor ($TRIGGER)
CONTEXT_EOF
    ;;
esac

LOG_DIR="$PROJECT_ROOT/.claude"
mkdir -p "$LOG_DIR"
echo "[$TIMESTAMP] CONTEXT.md saved | trigger: $TRIGGER | prose sections preserved: $PRESERVED" >> "$LOG_DIR/context-saves.log"
echo "CONTEXT.md saved at $TIMESTAMP (trigger: $TRIGGER, $PRESERVED prose sections preserved)"
HOOK_EOF
chmod +x "$HOOKS_DIR/save-context.sh"
echo "      save-context.sh"

# ---- pre-compact.sh ----
cat > "$HOOKS_DIR/pre-compact.sh" << 'HOOK_EOF'
#!/usr/bin/env bash
raw=$(cat)
PROJECT_ROOT="${CLAUDE_PROJECT_DIR:-$(pwd)}"
TRIGGER="pre_compact"

if command -v jq &>/dev/null; then
    t=$(echo "$raw" | jq -r '.trigger // empty' 2>/dev/null)
    [ -n "$t" ] && TRIGGER="$t"
fi

"$(dirname "$0")/save-context.sh" "$TRIGGER" "$PROJECT_ROOT"
HOOK_EOF
chmod +x "$HOOKS_DIR/pre-compact.sh"
echo "      pre-compact.sh"

# ---- stop-hook.sh ----
# Note: Stop hook JSON does NOT include context_window/rate_limits data, so
# threshold checking still happens in statusline-monitor.sh. But statusline
# output is terminal-only and invisible to the model, while this hook's
# stdout IS fed back to Claude. So statusline-monitor.sh drops marker files
# (pending-context-save.json / pending-5h-alert.json) and this hook turns them
# into a decision:block - which is the only way to get Claude, who is the only
# party that can actually see the session, to write CONTEXT.md's prose sections.
cat > "$HOOKS_DIR/stop-hook.sh" << 'HOOK_EOF'
#!/usr/bin/env bash
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
CLAUDE_DIR="$(dirname "$SELF_DIR")"
CTX_FILE="$CLAUDE_DIR/pending-context-save.json"
ALERT_FILE="$CLAUDE_DIR/pending-5h-alert.json"
WEEK_FILE="$CLAUDE_DIR/pending-weekly-alert.json"

if { [ -f "$CTX_FILE" ] || [ -f "$ALERT_FILE" ] || [ -f "$WEEK_FILE" ]; } && command -v python3 &>/dev/null; then
    python3 - "$CTX_FILE" "$ALERT_FILE" "$WEEK_FILE" <<'PY'
import json, sys, os

ctx_file, alert_file, week_file = sys.argv[1], sys.argv[2], sys.argv[3]
reasons = []

# Reason strings stay unaccented on purpose: they cross a JSON/stdout boundary
# that has bitten this project before.
sections = ("Current Status, In Progress, Technical Decisions, Relevant Files, "
            "Next Steps e Known Issues")

try:
    with open(ctx_file) as f:
        c = json.load(f)
    os.remove(ctx_file)
    reasons.append(
        f"A janela de contexto atingiu {c.get('pct')}% "
        f"(threshold {c.get('threshold')}%). Antes de encerrar o turno, reescreva o "
        "arquivo CONTEXT.md na raiz do projeto com o estado REAL desta sessao. Rode "
        "git log --oneline -15, git diff HEAD --stat e git status --short para os "
        f"blocos de git, e preencha as secoes {sections} com o que foi feito, o que "
        "ficou pela metade, quais decisoes foram tomadas e por que, e o que vem a "
        "seguir. Seja concreto e cite arquivos por caminho. Nao deixe nenhum "
        "placeholder entre colchetes no arquivo. Ao terminar, confirme ao usuario "
        "em uma linha."
    )
except Exception:
    pass

try:
    with open(alert_file) as f:
        a = json.load(f)
    os.remove(alert_file)
    reasons.append(
        f"Uso de tokens do intervalo de 5 horas atingiu {a.get('pct5h')}% "
        f"(limite configurado: {a.get('threshold')}%). Antes de encerrar o turno, "
        "garanta que o CONTEXT.md na raiz esteja atualizado com o estado real desta "
        f"sessao, preenchendo as secoes {sections} sem placeholders. Depois informe "
        "o usuario que o uso esta proximo do limite da janela de 5h e pergunte se "
        "deseja agendar um reinicio automatico, sugerindo o horario do proximo "
        f"reset: {a.get('resetStr')}."
    )
except Exception:
    pass

# No restart-scheduling question here: the weekly reset is days away.
try:
    with open(week_file) as f:
        w = json.load(f)
    os.remove(week_file)
    reasons.append(
        f"Uso de tokens da janela semanal atingiu {w.get('pctWeek')}% "
        f"(limite configurado: {w.get('threshold')}%). Antes de encerrar o turno, "
        "garanta que o CONTEXT.md na raiz esteja atualizado com o estado real desta "
        f"sessao, preenchendo as secoes {sections} sem placeholders. Depois informe "
        "o usuario que o uso esta proximo do limite semanal e que a janela so renova "
        f"em {w.get('resetStr')}, para que ele decida como distribuir o trabalho restante."
    )
except Exception:
    pass

if reasons:
    print(json.dumps({"decision": "block", "reason": " ".join(reasons)}))
PY
fi

exit 0
HOOK_EOF
chmod +x "$HOOKS_DIR/stop-hook.sh"
echo "      stop-hook.sh"

fi   # end of full-install-only hook scripts

# ---- post-worktree-sync.sh ---- (both modes)
# Fires on PostToolUse for the native EnterWorktree tool. New worktrees under
# .claude/worktrees/<name>/ get their own isolated project root with no
# .claude/settings.json - so statusLine has nothing to run there and the
# status bar goes blank for the duration the session stays in that worktree.
# This copies hooks/commands/settings into the worktree so it keeps working.
cat > "$HOOKS_DIR/post-worktree-sync.sh" << 'HOOK_EOF'
#!/usr/bin/env bash
raw=$(cat)
[ -z "$raw" ] && exit 0

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
CLAUDE_DIR="$(dirname "$SELF_DIR")"
PROJECT_ROOT="$(dirname "$CLAUDE_DIR")"
CMDS_DIR="$CLAUDE_DIR/commands"
SETTINGS_SRC="$CLAUDE_DIR/settings.json"
CFG_SRC="$CLAUDE_DIR/monitor-config.json"

command -v python3 &>/dev/null || exit 0

WT_PATH=$(echo "$raw" | python3 -c "
import json, sys, re
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
pat = re.compile(r'\.claude[\\\\/]worktrees[\\\\/]')
def find(o, depth=0):
    if depth > 6 or o is None: return None
    if isinstance(o, str):
        return o if pat.search(o) else None
    if isinstance(o, list):
        for item in o:
            r = find(item, depth+1)
            if r: return r
        return None
    if isinstance(o, dict):
        for v in o.values():
            r = find(v, depth+1)
            if r: return r
    return None
r = find(d)
if r: print(r)
" 2>/dev/null)

[ -z "$WT_PATH" ] && exit 0
[ -d "$WT_PATH" ] || exit 0
case "$WT_PATH" in
    "$PROJECT_ROOT"*) ;;
    *) exit 0 ;;
esac

WT_CLAUDE_DIR="$WT_PATH/.claude"
WT_HOOKS_DIR="$WT_CLAUDE_DIR/hooks"
WT_CMDS_DIR="$WT_CLAUDE_DIR/commands"

# Idempotency: skip if already synced (e.g. re-entering an existing worktree).
[ -f "$WT_HOOKS_DIR/statusline-monitor.sh" ] && exit 0

mkdir -p "$WT_HOOKS_DIR" "$WT_CMDS_DIR"
cp "$SELF_DIR"/*.sh "$WT_HOOKS_DIR/" 2>/dev/null
chmod +x "$WT_HOOKS_DIR"/*.sh 2>/dev/null
[ -d "$CMDS_DIR" ] && cp "$CMDS_DIR"/*.md "$WT_CMDS_DIR/" 2>/dev/null
[ -f "$CFG_SRC" ] && cp "$CFG_SRC" "$WT_CLAUDE_DIR/monitor-config.json"

if [ -f "$SETTINGS_SRC" ]; then
    if [ -f "$WT_CLAUDE_DIR/settings.json" ]; then
        python3 - "$SETTINGS_SRC" "$WT_CLAUDE_DIR/settings.json" <<'PY' 2>/dev/null || cp "$SETTINGS_SRC" "$WT_CLAUDE_DIR/settings.json"
import json, sys
with open(sys.argv[1]) as f: src = json.load(f)
with open(sys.argv[2]) as f: dst = json.load(f)
dst["statusLine"] = src.get("statusLine", {})
dst["hooks"] = src.get("hooks", {})
with open(sys.argv[2], "w") as f: json.dump(dst, f, indent=2)
PY
    else
        cp "$SETTINGS_SRC" "$WT_CLAUDE_DIR/settings.json"
    fi
fi
HOOK_EOF
chmod +x "$HOOKS_DIR/post-worktree-sync.sh"
echo "      post-worktree-sync.sh"
if [ "$INSTALL_HOOKS" = true ]; then
    echo "[OK] All hook scripts created"
else
    echo "[OK] Status bar hooks created (monitor-only: no CONTEXT.md hooks)"
fi

if [ "$INSTALL_HOOKS" = true ]; then
# -----------------------------------------------------------------------
# STEP 4: save-context slash command (local) - full install only
# -----------------------------------------------------------------------
step "Installing /save-context slash command..."

cat > "$CMDS_DIR/save-context.md" << 'CMD_EOF'
---
description: Salva o estado atual do desenvolvimento em CONTEXT.md
---

Analise o estado atual do projeto e reescreva o arquivo `CONTEXT.md` na raiz.

## Passos obrigatórios

1. Execute `git log --oneline -15` para ver os commits recentes
2. Execute `git diff HEAD --stat` para ver arquivos com mudanças pendentes
3. Execute `git status --short` para ver arquivos novos ou não rastreados
4. Leia os arquivos principais que foram modificados recentemente
5. Gere o CONTEXT.md com a estrutura abaixo

## Estrutura do CONTEXT.md

Os títulos de seção são em inglês de propósito: `save-context.sh` usa exatamente
os mesmos nomes para preservar seu texto quando atualiza os blocos de git. O
conteúdo dentro delas deve seguir o idioma do projeto.

```
---
trigger: manual
saved_at: [timestamp ISO]
---

# Context -- [nome do projeto]

> Saved at: [timestamp ISO]
> Trigger: [manual | threshold_<N>pct_used | threshold_5h_ratelimit | threshold_weekly_ratelimit | pre_compact]

## Git Log (last 15)
[saída de git log --oneline -15, dentro de bloco de código]

## Pending Changes
[saída de git diff HEAD --stat, dentro de bloco de código]

## Git Status
[saída de git status --short, dentro de bloco de código]

## Current Status
[O que está funcionando e foi concluído]

## In Progress
[O que estava sendo desenvolvido nesta sessão — seja específico: qual arquivo, qual feature, onde parou]

## Technical Decisions
[Escolhas de arquitetura, libs escolhidas e POR QUÊ, abordagens descartadas]

## Relevant Files
[Arquivos mais importantes desta sessão, uma linha de descrição cada]

## Next Steps
[Lista ordenada do que falta fazer, do mais urgente ao menos urgente]

## Known Issues
[Bugs identificados, débitos técnicos, limitações]

---
Last updated: [timestamp ISO]
```

## Instruções importantes

- Seja específico e direto — este arquivo será lido no início de uma nova sessão
- Não deixe nenhuma seção com placeholder entre colchetes: se não houver nada a dizer, escreva explicitamente (ex: "Nada em andamento")
- Na seção "Technical Decisions", documente o raciocínio, não apenas a conclusão
- Na seção "Next Steps", escreva ações concretas (ex: "Implementar validação do campo email em src/forms/UserForm.tsx"), não vagas ("melhorar formulário")
- Se o CONTEXT.md já existir, substitua o conteúdo completamente com as informações atualizadas
- Confirme ao final: "CONTEXT.md atualizado em [timestamp]"
CMD_EOF

echo "[OK] .claude/commands/save-context.md created"

fi   # end of full-install-only slash command

# -----------------------------------------------------------------------
# STEP 5: Write .claude/settings.json
# -----------------------------------------------------------------------
step "Writing .claude/settings.json..."

if [ -f "$SETTINGS" ] && command -v python3 &>/dev/null; then
    python3 - "$SETTINGS" "$INSTALL_HOOKS" <<PY
import json, sys, re

with open(sys.argv[1]) as f:
    s = json.load(f)
install_hooks = (sys.argv[2] == "true")

# refreshInterval (seconds): the bar otherwise goes quiet while the main session
# waits on subagents - when their models are worth showing.
s["statusLine"] = {"type": "command", "command": "bash $HOOKS_DIR/statusline-monitor.sh", "refreshInterval": 10}
if install_hooks:
    s.setdefault("hooks", {})
    s["hooks"]["PreCompact"] = [{"hooks": [{"type": "command", "command": "bash $HOOKS_DIR/pre-compact.sh"}]}]
    s["hooks"]["Stop"]       = [{"hooks": [{"type": "command", "command": "bash $HOOKS_DIR/stop-hook.sh"}]}]
    s["hooks"]["PostToolUse"] = [{"matcher": "EnterWorktree", "hooks": [{"type": "command", "command": "bash $HOOKS_DIR/post-worktree-sync.sh"}]}]
else:
    # Monitor-only over an existing settings.json: drop only the entries that point
    # at our context hooks (matched by our hooks dir, not just the basename).
    # Anything else under "hooks" belongs to the user; the worktree sync is re-added.
    ours = re.compile(r"/hooks/(save-context|pre-compact|stop-hook|post-worktree-sync)\.sh")
    hooks = s.get("hooks") or {}
    for ev in list(hooks):
        groups = []
        for g in hooks[ev] or []:
            kept = [h for h in (g.get("hooks") or []) if not ours.search(h.get("command", ""))]
            if kept:
                g["hooks"] = kept
                groups.append(g)
        if groups:
            hooks[ev] = groups
        else:
            del hooks[ev]
    hooks.setdefault("PostToolUse", []).append(
        {"matcher": "EnterWorktree", "hooks": [{"type": "command", "command": "bash $HOOKS_DIR/post-worktree-sync.sh"}]})
    s["hooks"] = hooks

with open(sys.argv[1], "w") as f:
    json.dump(s, f, indent=2)

print("[OK] Merged into existing settings.json")
PY
elif [ "$INSTALL_HOOKS" = false ]; then
    cat > "$SETTINGS" << JSON_EOF
{
  "statusLine": {
    "type": "command",
    "command": "bash $HOOKS_DIR/statusline-monitor.sh",
    "refreshInterval": 10
  },
  "hooks": {
    "PostToolUse": [
      {
        "matcher": "EnterWorktree",
        "hooks": [
          {
            "type": "command",
            "command": "bash $HOOKS_DIR/post-worktree-sync.sh"
          }
        ]
      }
    ]
  }
}
JSON_EOF
    echo "[OK] Created settings.json"
else
    cat > "$SETTINGS" << JSON_EOF
{
  "statusLine": {
    "type": "command",
    "command": "bash $HOOKS_DIR/statusline-monitor.sh",
    "refreshInterval": 10
  },
  "hooks": {
    "PreCompact": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash $HOOKS_DIR/pre-compact.sh"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash $HOOKS_DIR/stop-hook.sh"
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "EnterWorktree",
        "hooks": [
          {
            "type": "command",
            "command": "bash $HOOKS_DIR/post-worktree-sync.sh"
          }
        ]
      }
    ]
  }
}
JSON_EOF
    echo "[OK] Created settings.json"
fi

# -----------------------------------------------------------------------
# STEP 6: .gitignore
# -----------------------------------------------------------------------
step "Updating .gitignore..."
GITIGNORE="$ROOT/.gitignore"
ENTRIES=(".claude/threshold-state.json" ".claude/usage-log.json")
if [ "$INSTALL_HOOKS" = true ]; then
    ENTRIES+=(".claude/context-saves.log" ".claude/pending-5h-alert.json" ".claude/pending-context-save.json" ".claude/pending-weekly-alert.json")
fi
if [ -f "$GITIGNORE" ]; then
    ADDED=0
    for entry in "${ENTRIES[@]}"; do
        if ! grep -qF "$entry" "$GITIGNORE"; then
            if [ $ADDED -eq 0 ]; then
                echo "" >> "$GITIGNORE"
                echo "# Claude Code Token Monitor" >> "$GITIGNORE"
                ADDED=1
            fi
            echo "$entry" >> "$GITIGNORE"
        fi
    done
    [ $ADDED -gt 0 ] && echo "[OK] .gitignore updated" || echo "[--] .gitignore already ok"
else
    echo "[--] No .gitignore found, skipping"
fi

# -----------------------------------------------------------------------
# STEP 7: CLAUDE.md pointer to CONTEXT.md
# -----------------------------------------------------------------------
# CONTEXT.md is not a convention Claude Code knows about - nothing reads it
# automatically. Without a line in CLAUDE.md telling Claude to open it, the file
# can be perfectly written and still never looked at. Always ask first: CLAUDE.md
# is the user's file and appending to it uninvited is not ours to decide.
if [ "$INSTALL_HOOKS" = true ]; then
step "Checking CLAUDE.md pointer to CONTEXT.md..."

CLAUDE_MD="$ROOT/CLAUDE.md"

if [ -f "$CLAUDE_MD" ] && grep -qF "CONTEXT.md" "$CLAUDE_MD"; then
    echo "[--] CLAUDE.md already points to CONTEXT.md"
elif [ "${NO_CLAUDE_MD_PROMPT:-}" = "1" ] || [ ! -t 0 ]; then
    # No TTY (piped installer, CI): make no change to the user's file
    echo "[--] Skipped (non-interactive)"
else
    if [ -f "$CLAUDE_MD" ]; then
        WHERE="append a pointer to your CLAUDE.md"
    else
        WHERE="create a CLAUDE.md with a pointer"
    fi
    echo ""
    echo "      Nothing reads CONTEXT.md automatically - Claude Code only opens it"
    echo "      if CLAUDE.md tells it to."
    printf "      May I %s? [y/N] " "$WHERE"
    read -r ANSWER || ANSWER=""
    case "$ANSWER" in
        y|Y|yes|YES|s|S|sim|SIM)
            cat >> "$CLAUDE_MD" << 'CLAUDEMD_EOF'

## Contexto de sessao

- `CONTEXT.md` (raiz) - estado atual do desenvolvimento, atualizado automaticamente
  pelo Claude Code Token Monitor. Leia no inicio de uma nova sessao antes de agir.
CLAUDEMD_EOF
            echo "[OK] CLAUDE.md updated"
            ;;
        *)
            echo "[--] Left CLAUDE.md untouched"
            echo "      Add this line yourself so CONTEXT.md actually gets read:"
            echo "      - CONTEXT.md (raiz) - leia no inicio de uma nova sessao"
            ;;
    esac
fi
fi   # end of CLAUDE.md pointer (full install only)

# -----------------------------------------------------------------------
# DONE
# -----------------------------------------------------------------------
echo ""
echo "===================================================="
echo "  DONE - Close and reopen Claude Code to apply     "
echo "===================================================="
echo ""
echo "Mode: $MODE_LABEL"
echo "Created:"
echo "  .claude/settings.json"
echo "  .claude/monitor-config.json            <- display fields + save_on_* flags"
echo "  .claude/hooks/statusline-monitor.sh   <- status bar"
echo "  .claude/hooks/post-worktree-sync.sh    <- copies monitor into new EnterWorktree worktrees"
if [ "$INSTALL_HOOKS" = true ]; then
echo "  .claude/hooks/stop-hook.sh             <- makes Claude write CONTEXT.md / relays the rate-limit alerts"
echo "  .claude/hooks/pre-compact.sh           <- saves before compaction"
echo "  .claude/hooks/save-context.sh          <- shared save logic"
echo "  .claude/commands/save-context.md       <- /save-context slash command"
fi
echo ""
echo "Status bar format:"
echo "  repo (branch) | level [bar] pct% (used/total) | 5h: Xtok (Y%) | Week: Xtok (Z%) | cost | model"
echo ""
if [ "$INSTALL_HOOKS" = true ]; then
echo "Thresholds: at 70%, 85%, 95% of context used (context_thresholds_pct in monitor-config.json), Claude is asked (via the Stop hook)"
echo "            to rewrite CONTEXT.md with the real session state, not placeholders."
echo "Rate-limit alerts: 5h and weekly, default 96% (rate_limit_5h_threshold_pct /"
echo "                   rate_limit_weekly_threshold_pct in monitor-config.json)"
echo "Manual save: /save-context"
else
echo "Monitor-only: no CONTEXT.md hooks. Re-run the installer and answer 'y' to add them."
fi
echo ""
echo "Requirements: bash, git, jq or python3"
echo ""
