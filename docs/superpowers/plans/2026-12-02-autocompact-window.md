# v3.8 Autocompact Window Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the status bar's percentage, its `used/total` counter and the context thresholds measure against the point where Claude Code's auto-compaction actually runs, instead of the model's full context window; and let the user choose 1 to 3 context thresholds instead of the fixed 70/85/95 (spec addendum of 2026-12-31).

**Architecture:** `statusline-monitor.ps1` resolves Claude Code's auto-compact window on every refresh (env var, then managed/local/project/user settings, per-model before top-level), subtracts a configurable buffer to get the trigger, and uses that trigger as the denominator. Thresholds come from `context_thresholds_pct` in `monitor-config.json`, their state is one integer (`firedPct`), and they re-arm after a compaction. The bash installer's `statusline-monitor.sh` gets the same logic.

**Tech Stack:** PowerShell 5.1, Pester 5, bash + python3 (jq fallback) for the `.sh` installer.

**Spec:** `docs/superpowers/specs/2026-12-02-autocompact-window-design.md`

## Global Constraints

- PowerShell 5.1, no extra dependencies. `[Console]::InputEncoding` stays UTF8 at the top of the script.
- `.claude/hooks/statusline-monitor.ps1` and the here-string in `install-v3.ps1` (lines ~197–492) must stay byte-identical modulo line endings — `Invoke-Installer.Tests.ps1` "is identical" enforces it. Every hook change is made in both, in the same commit.
- `install-v3.ps1` keeps its UTF-8 BOM. Use the Edit tool; verify with `Format-Hex install-v3.ps1 -Count 3` → `EF BB BF`.
- The statusline must never crash: every new file read / JSON parse is inside `try {} catch {}` and falls through to the next source.
- Paths to our own files come from `$PSScriptRoot`. Never `Get-Location` or `$env:CLAUDE_PROJECT_DIR`.
- Exact values from the spec: `auto` on a model with `context_window_size >= 1000000` → `400000`; otherwise `auto` → `context_window_size`. Minimum valid window `100000`. Default `autocompact_buffer_tokens` = `33000`.
- Thresholds (addendum): key `context_thresholds_pct`, default `[70, 85, 95]`, a list or a bare number; each value an integer `1..100`; invalid values dropped, duplicates collapsed, more than 3 left → the 3 highest, none left → the default. State key `firedPct` (int, `0` = none) replaces `t70`/`t85`/`t95`. Trigger name `threshold_<N>pct_used`. Rearm rule: `lastPct >= min` and `pct < min - 20`, `min` = lowest configured threshold (70/50 on the default).
- The `ATN`/`WARN`/`CRIT` labels and the bar gradient stay on fixed 70/85/95: they are display, not save triggers.
- Settings precedence: `CLAUDE_CODE_AUTO_COMPACT_WINDOW` > managed > `<project>/.claude/settings.local.json` > `<project>/.claude/settings.json` > user `settings.json`. Within one file `modelSettings[<model.id>].autoCompactWindow` (exact id, then id with a trailing `[...]` stripped) beats top-level `autoCompactWindow`. First file that has a value wins, including the value `"auto"`.
- Managed path on Windows: `$env:ProgramFiles\ClaudeCode\managed-settings.json`. User dir: `$env:CLAUDE_CONFIG_DIR` if set, else `$env:USERPROFILE\.claude`.
- Do not stage the user's unrelated working-tree changes (`.claude/settings.json`, `.claude/hooks/post-worktree-sync.ps1`, `.claude/hooks/pre-compact.ps1`). Always `git add <explicit paths>`, never `-A` / `.`.
- Commits end with `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- Test command: `powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-Tests.ps1` (131 green before this work).

## Review Focus

1. **Malformed or unreadable Claude settings file** (half-written by `/autocompact`, invalid JSON) → the bar still prints, that file is skipped. Pinned in Task 1 ("malformed user settings.json does not break the bar").
2. **Developer's own environment leaking into tests** (`CLAUDE_CODE_AUTO_COMPACT_WINDOW` set in the shell, real `~/.claude/settings.json` with `modelSettings`) → legacy tests must still see `/200k`. Pinned in Task 1 (leak test in `Invoke-StatuslineMonitor.Tests.ps1`).
3. **Payload without `model.id`** (older Claude Code) → top-level `autoCompactWindow` still applies. Pinned in Task 1 ("no model.id still reads top-level").
4. **Usage past the trigger** (200K model really compacting at 200K while our trigger says 167K) → bar shows `>100%`, does not crash. Pinned in Task 1 ("usage past the trigger").
5. **Statusline latency** from reading up to four JSON files per refresh → no visible slowdown. Pinned in Task 4 (measured, budget +50 ms median).
6. **State file written by v3.7** (`t70`/`t85`/`t95`, no `firedPct`) on the first refresh after upgrading → no crash; the highest crossed threshold fires at most once more. Pinned in Task 2 ("old state file").
7. **Hand-edited garbage in `context_thresholds_pct`** (empty list, text, 0, 150, five values) → the bar still prints and saves still fire on sane values. Pinned in Task 2 (configurable-threshold table).

---

### Task 1: Resolve the auto-compact trigger in `statusline-monitor.ps1`

**Files:**
- Modify: `.claude/hooks/statusline-monitor.ps1` (top half: lines 13–24 context block; move the paths block 56–59 and the config block 70–87 above it)
- Modify: `install-v3.ps1` (same edits inside the statusline here-string; `$defaultCfg` at line ~136 gains `autocompact_buffer_tokens = 33000`)
- Modify: `tests/helpers/New-TestPayload.ps1`
- Modify: `tests/Invoke-StatuslineMonitor.Tests.ps1` (fixture + helper isolation + 1M expectation + leak test)
- Modify: `tests/Invoke-ThresholdLogic.Tests.ps1` (fixture + helper isolation only)
- Modify: `tests/Invoke-Installer.Tests.ps1`
- Create: `tests/Invoke-AutocompactWindow.Tests.ps1`

**Interfaces:**
- Produces (script-internal functions, defined before first use, near the top of `statusline-monitor.ps1`):
  - `ConvertTo-WindowTokens([object]$Value) -> [object]` — returns `'auto'` for `auto` (case-insensitive); `[long]` for an int/long, a numeric string, `NNNk` / `N.NM` (case-insensitive), or a bare number `100..1000` (×1000); `$null` for anything else or for a result `< 100000`.
  - `Get-ClaudeSettingsFiles([string]$ProjectRoot) -> [string[]]` — the four paths in precedence order (existing or not).
  - `Resolve-CompactTrigger([string]$ModelId, [long]$ModelWindow, [long]$BufferTokens, [string[]]$SettingsFiles) -> [long]` — `0` when `$ModelWindow -le 0`; otherwise the trigger in tokens per the Global Constraints rules, capped at `$ModelWindow`; when `autoCompactEnabled` is `false` (first file that defines it wins) returns `$ModelWindow` with no buffer subtracted; when `window − buffer -le 0` returns `$ModelWindow`.
- Produces (script variables later code reads): `$triggerTokens` [long], `$pct` [int] (now relative to `$triggerTokens`), `$cfg.autocompact_buffer_tokens` [int].
- Produces (test helper): `New-TestPayload` gains `[string]$ModelId = ""` (→ `model.id`, omitted when empty) and `[hashtable]$CurrentUsage = $null` (→ `context_window.current_usage` when given).

- [ ] **Step 1: Extend the payload helper**

Add `-ModelId` and `-CurrentUsage` to `tests/helpers/New-TestPayload.ps1` as described in Interfaces. Existing callers are unchanged.

- [ ] **Step 2: Isolate the existing statusline/threshold tests from the developer's machine**

In both `Invoke-StatuslineMonitor.Tests.ps1` and `Invoke-ThresholdLogic.Tests.ps1`:
- the child `ProcessStartInfo` gets `EnvironmentVariables['CLAUDE_CONFIG_DIR'] = <tmp>\user-claude` (empty dir), `EnvironmentVariables['ProgramFiles'] = <tmp>\pf` (empty dir), and `EnvironmentVariables.Remove('CLAUDE_CODE_AUTO_COMPACT_WINDOW')`;
- the fixture `monitor-config.json` gets `autocompact_buffer_tokens = 0` (`Invoke-ThresholdLogic` currently writes no config: write one containing only that key, so every other key keeps its default).

With buffer 0 and no settings, a 200K payload still resolves to a 200000 trigger, so every existing 200K expectation stays valid.

- [ ] **Step 3: Update the 1M expectation and add the leak test in `Invoke-StatuslineMonitor.Tests.ps1`**

```powershell
It "on a 1M model shows the auto-compact window (400k), not 1000k" {
    $payload = New-TestPayload -BudgetTokens 1000000 -InputTokens 140000 -OutputTokens 4000
    $out     = Invoke-StatuslineMonitor -Json ($payload | ConvertTo-Json -Depth 5)
    $out | Should -Match '\(144k/400k\)'
}

It "ignores CLAUDE_CODE_AUTO_COMPACT_WINDOW from the developer's shell" {
    $env:CLAUDE_CODE_AUTO_COMPACT_WINDOW = '150k'
    try {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 126000 -OutputTokens 20000
        $out     = Invoke-StatuslineMonitor -Json ($payload | ConvertTo-Json -Depth 5)
        $out | Should -Match '\(146k/200k\)'
    } finally { Remove-Item Env:CLAUDE_CODE_AUTO_COMPACT_WINDOW -ErrorAction SilentlyContinue }
}
```

The first replaces "formats a 1M window as 1000k, keeping both sides on the same scale".

- [ ] **Step 4: Write `tests/Invoke-AutocompactWindow.Tests.ps1`**

Fixture (`BeforeAll`): temp base with `.claude\hooks\statusline-monitor.ps1` copied in (no `save-context.ps1`, so nothing is ever spawned); `monitor-config.json` with all `show_*` true, all `save_on_*` false and **no** `autocompact_buffer_tokens` key (proves the 33000 default); `$Script:UserDir = <tmp>\user-claude`, `$Script:PfDir = <tmp>\pf`. Helper `Invoke-Monitor -Payload <hashtable> -Env <hashtable>` sets `CLAUDE_CONFIG_DIR`/`ProgramFiles` to those dirs, removes `CLAUDE_CODE_AUTO_COMPACT_WINDOW`, then applies `-Env`; strips ANSI like the existing helper. Helper `Reset-AutocompactFixture` (called from `BeforeEach` inside each `Describe`, per the Pester-5 rule in CLAUDE.md) deletes the user/project/project-local/managed settings files and rewrites the default `monitor-config.json`. Managed file lives at `$Script:PfDir\ClaudeCode\managed-settings.json`; project files at `<tmp>\.claude\settings.json` / `settings.local.json`.

```powershell
Describe "statusline-monitor.ps1 - auto-compact window resolution" {
    BeforeEach { Reset-AutocompactFixture }

    It "<Name> -> /<Expect>" -ForEach @(
        @{ Name='auto on a 1M model';                           Expect='367k' }
        @{ Name='per-model value written by /autocompact';      ModelId='claude-fable-5-2'; User=@{ modelSettings=@{ 'claude-fable-5-2'=@{ autoCompactWindow=500000 } } }; Expect='467k' }
        @{ Name='another model key is ignored';                 User=@{ modelSettings=@{ 'claude-fable-5-2'=@{ autoCompactWindow=500000 } } }; Expect='367k' }
        @{ Name='top-level value with k suffix';                User=@{ autoCompactWindow='600k' }; Expect='567k' }
        @{ Name='bare 100-1000 means thousands';                User=@{ autoCompactWindow=500 }; Expect='467k' }
        @{ Name='per-model auto beats top-level in same file';  User=@{ autoCompactWindow=600000; modelSettings=@{ 'claude-opus-5-5'=@{ autoCompactWindow='auto' } } }; Expect='367k' }
        @{ Name='[1m] suffix falls back to the bare id';        ModelId='claude-opus-4-6[1m]'; User=@{ modelSettings=@{ 'claude-opus-4-6'=@{ autoCompactWindow=500000 } } }; Expect='467k' }
        @{ Name='no model.id still reads top-level';            ModelId=''; User=@{ autoCompactWindow=500000 }; Expect='467k' }
        @{ Name='project-local beats user';                     ProjectLocal=@{ autoCompactWindow=300000 }; User=@{ modelSettings=@{ 'claude-opus-5-5'=@{ autoCompactWindow=500000 } } }; Expect='267k' }
        @{ Name='managed beats project-local';                  Managed=@{ autoCompactWindow=250000 }; ProjectLocal=@{ autoCompactWindow=300000 }; Expect='217k' }
        @{ Name='env var beats managed';                        Env=@{ CLAUDE_CODE_AUTO_COMPACT_WINDOW='700k' }; Managed=@{ autoCompactWindow=250000 }; Expect='667k' }
        @{ Name='value above the model window is capped';       Env=@{ CLAUDE_CODE_AUTO_COMPACT_WINDOW='2M' }; Expect='967k' }
        @{ Name='value below 100000 is ignored';                Env=@{ CLAUDE_CODE_AUTO_COMPACT_WINDOW='50000' }; Expect='367k' }
        @{ Name='non-numeric value is ignored';                 User=@{ autoCompactWindow='lots' }; Expect='367k' }
        @{ Name='200K model on auto';                           Budget=200000; Expect='167k' }
        @{ Name='autoCompactEnabled false: full window, no buffer'; User=@{ autoCompactEnabled=$false }; Expect='1000k' }
    ) {
        # Missing keys: Budget=1000000, ModelId='claude-opus-5-5' (an explicit '' means "no model.id")
        # Write User/ProjectLocal/Managed hashtables as JSON to their files, pass Env to Invoke-Monitor
        # Payload: -InputTokens 10000
        $out | Should -Match "\(10k/$Expect\)"
    }
}

Describe "statusline-monitor.ps1 - percentage against the trigger" {
    BeforeEach { Reset-AutocompactFixture }

    It "default buffer: 183000 of 367000 is 50%" {
        # 1M, auto, -InputTokens 183000
        $out | Should -Match '50%'
        $out | Should -Match '\(183k/367k\)'
    }
    It "autocompact_buffer_tokens=0 puts 100% at the window itself" {
        # monitor-config gets autocompact_buffer_tokens=0; 1M, auto, -InputTokens 10000
        $out | Should -Match '\(10k/400k\)'
    }
    It "rescales used_percentage from the model window to the trigger" {
        # 1M, auto, -InputTokens 0 -UsedPercentage 37  -> 370000/367000 -> ceil = 101
        $out | Should -Match '101%'
    }
    It "prefers current_usage over used_percentage" {
        # 1M, auto, -InputTokens 0 -UsedPercentage 99
        # -CurrentUsage @{ input_tokens=1000; cache_creation_input_tokens=2000; cache_read_input_tokens=180000; output_tokens=500 }
        # input+cache_creation+cache_read = 183000 -> 50%
        $out | Should -Match '50%'
        $out | Should -Not -Match '27\d%'
    }
    It "usage past the trigger shows >100% without crashing" {
        # Budget 200000, auto (trigger 167000), -InputTokens 180000 -> ceil(107.8) = 108
        $out | Should -Match '108%'
    }
    It "malformed user settings.json does not break the bar" {
        # '{ not json' written raw to $Script:UserDir\settings.json; 1M, auto, -InputTokens 10000
        $out | Should -Match '\(10k/367k\)'
    }
}
```

In `Invoke-Installer.Tests.ps1`:
- `Describe "install-v3.ps1 - monitor-config.json"`: `It "defaults autocompact_buffer_tokens to 33000" { $Script:CleanCfg.autocompact_buffer_tokens | Should -Be 33000 }`
- `Describe "...switching a full install to monitor-only"`: in `BeforeAll` also set `$c.autocompact_buffer_tokens = 20000` next to `show_cost = $false`; in "turns save_on_* off but keeps the user's display choices" and "a later full install turns save_on_* back on" add `$...autocompact_buffer_tokens | Should -Be 20000`.

- [ ] **Step 5: Run the new and changed tests to verify they fail**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -Command "Invoke-Pester tests/Invoke-AutocompactWindow.Tests.ps1, tests/Invoke-StatuslineMonitor.Tests.ps1, tests/Invoke-Installer.Tests.ps1 -Output Detailed"`
Expected: FAIL — resolution cases show `/1000k` or `/200k`, the installer default is `$null`. Legacy 200K tests in `Invoke-StatuslineMonitor.Tests.ps1` still PASS.

- [ ] **Step 6: Implement in `.claude/hooks/statusline-monitor.ps1`**

- Move the paths block (`$hooksDir`/`$claudeDir`/`$projectRoot`) and the config block above the context-window block. `$cfg` gains `autocompact_buffer_tokens=33000`, parsed with `[int]` like the `rate_limit_*` keys.
- Define the three functions from Interfaces before the context-window block.
- Context block: `$modelId` from `$json.model.id` (empty string when absent); `$triggerTokens = Resolve-CompactTrigger $modelId $budgetTokens $cfg.autocompact_buffer_tokens (Get-ClaudeSettingsFiles $projectRoot)`.
- Percentage when `$triggerTokens -gt 0`: `calcPct = ceil(tokensUsed × 100 / triggerTokens)`; API tokens = `current_usage.input_tokens + cache_creation_input_tokens + cache_read_input_tokens` when `current_usage` exists, else `used_percentage × budgetTokens / 100`; `apiPct = ceil(apiTokens × 100 / triggerTokens)`; `pct = Max`. When `$triggerTokens -eq 0`: today's behaviour (`apiPct = used_percentage`).
- Counter: `$tokStr/$(Format-Budget $triggerTokens)` when `$triggerTokens -gt 0` (replaces `$budgetTokens` on line 279).
- Update the comment block above the context calc: denominator is the auto-compact trigger, not `context_window_size`.

- [ ] **Step 7: Mirror into `install-v3.ps1`**

Replace the statusline here-string body with the new hook content (same text, between `@'` and `'@`), and add `autocompact_buffer_tokens = 33000` to `$defaultCfg` after `rate_limit_weekly_threshold_pct`. It is a user key: not in `$modeKeys`. Check the BOM is still there.

- [ ] **Step 8: Run the full suite**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-Tests.ps1`
Expected: all PASS (131 − 1 replaced + new tests), including "hooks\statusline-monitor.ps1 is identical".

- [ ] **Step 9: Commit**

```bash
git add .claude/hooks/statusline-monitor.ps1 install-v3.ps1 tests/helpers/New-TestPayload.ps1 tests/Invoke-StatuslineMonitor.Tests.ps1 tests/Invoke-ThresholdLogic.Tests.ps1 tests/Invoke-Installer.Tests.ps1 tests/Invoke-AutocompactWindow.Tests.ps1
git commit -m "feat: measure context against Claude Code's auto-compact trigger"
```

---

### Task 2: Configurable context thresholds, `firedPct` state, re-arm after a compaction

**Files:**
- Modify: `.claude/hooks/statusline-monitor.ps1` (config block; state block; the `$isNewSession` block and the 95/85/70 `if` chain; the `$thresholdPct` switch in the marker block)
- Modify: `install-v3.ps1` (same edits in the statusline here-string; `$defaultCfg` gains `context_thresholds_pct = @(70, 85, 95)` after `autocompact_buffer_tokens`; the `> Trigger:` line of the embedded `save-context.md` lists `threshold_<N>pct_used` instead of the three fixed names)
- Modify: `.claude/commands/save-context.md` (same `> Trigger:` line)
- Test: `tests/Invoke-ThresholdLogic.Tests.ps1`, `tests/Invoke-Installer.Tests.ps1`

**Interfaces:**
- Consumes: `$pct` relative to the trigger and the isolated `Invoke-MonitorWithState` (Task 1).
- Produces:
  - `ConvertTo-ThresholdList([object]$Value) -> [int[]]` in `statusline-monitor.ps1` — ascending, 1 to 3 values, per the Global Constraints rule. A `[bool]` is not a number. Never throws.
  - `$cfg.context_thresholds_pct` `[int[]]` (already normalised).
  - State: `firedPct` `[int]`; `t70`/`t85`/`t95` are no longer read or written.
  - Trigger string `threshold_<N>pct_used`; marker `pending-context-save.json` carries `threshold = N`.
  - Test helper: `Invoke-MonitorWithState` gains `[object]$Thresholds = $null` and `[switch]$KeepState`. Every call rewrites the fixture `monitor-config.json`: `autocompact_buffer_tokens = 0`, plus `context_thresholds_pct = $Thresholds` when `-Thresholds` is bound (use `$PSBoundParameters.ContainsKey`, so an empty list can be passed). `-KeepState` skips the "delete the state file" branch. New helper `Reset-ThresholdFixture` (defined in `BeforeAll`) deletes `threshold-state.json` and `pending-context-save.json`.

- [ ] **Step 1: Migrate the existing tests to `firedPct`**

Same scenarios, new assertions. Every `Describe` gets `BeforeEach` deleting `threshold-state.json` **and** `pending-context-save.json`.

| Test (initial state → pct) | Assert |
|---|---|
| empty → 73 | `firedPct` 70, `lastPct` 73 |
| empty → 87 | `firedPct` 85 |
| empty → 96 | `firedPct` 95 |
| `firedPct=70; lastPct=72` → 73 | `firedPct` 70, no `pending-context-save.json` |
| `firedPct=85; lastPct=86` → 87 | `firedPct` 85, no marker |
| `firedPct=70; lastPct=72` → 87 | `firedPct` 85 |
| `firedPct=85; lastPct=80` → 3 (new session) | `firedPct` 0, `lastPct` 3 |
| same, then (`-KeepState`) → 73 | `firedPct` 70 |
| `firedPct=0; lastPct=15` → 3 | `firedPct` 0, `lastPct` 3 |
| empty → 55 | `lastPct` 55 |
| old state file `t70=$true; t85=$true; t95=$false; lastPct=86` → 87 | `firedPct` 85; `$state.PSObject.Properties.Name` does not contain `t70` |

- [ ] **Step 2: Write the new failing tests**

```powershell
Describe "Threshold logic - configurable thresholds" {
    BeforeEach { Reset-ThresholdFixture }   # deletes the state file and the pending marker

    It "<Name>: pct <Pct> -> firedPct <Expect>" -ForEach @(
        @{ Name='three custom, below all';      Thresholds=@(90,95,97);    Pct=89; Expect=0  }
        @{ Name='three custom, first';          Thresholds=@(90,95,97);    Pct=91; Expect=90 }
        @{ Name='three custom, jump to last';   Thresholds=@(90,95,97);    Pct=98; Expect=97 }
        @{ Name='single, below';                Thresholds=@(93);          Pct=92; Expect=0  }
        @{ Name='single, crossed';              Thresholds=@(93);          Pct=94; Expect=93 }
        @{ Name='bare number';                  Thresholds=93;             Pct=94; Expect=93 }
        @{ Name='unsorted list';                Thresholds=@(97,90,95);    Pct=96; Expect=95 }
        @{ Name='duplicates';                   Thresholds=@(90,90,95);    Pct=91; Expect=90 }
        @{ Name='four values drop the lowest';  Thresholds=@(50,60,70,80); Pct=55; Expect=0  }
        @{ Name='four values keep the top 3';   Thresholds=@(50,60,70,80); Pct=65; Expect=60 }
        @{ Name='invalid entries are dropped';  Thresholds=@(0,150,'x',92); Pct=93; Expect=92 }
        @{ Name='empty list means default';     Thresholds=@();            Pct=73; Expect=70 }
        @{ Name='text means default';           Thresholds='abc';          Pct=73; Expect=70 }
        @{ Name='true is not a threshold';      Thresholds=$true;          Pct=73; Expect=70 }
    ) {
        $state = Invoke-MonitorWithState -Thresholds $Thresholds -Pct $Pct
        $state.firedPct | Should -Be $Expect
    }

    It "the marker carries the configured threshold and a matching trigger name" {
        Invoke-MonitorWithState -Thresholds @(90,95,97) -Pct 91 | Out-Null
        $m = Get-Content (Join-Path $Script:TmpClaude "pending-context-save.json") -Raw | ConvertFrom-Json
        $m.threshold | Should -Be 90
        $m.trigger   | Should -Be "threshold_90pct_used"
    }
}

Describe "Threshold logic - re-arm after compaction" {
    BeforeEach { Reset-ThresholdFixture }

    It "default thresholds: 96% -> 30% re-arms" {
        (Invoke-MonitorWithState -InitialState @{ firedPct=95; lastPct=96 } -Pct 30).firedPct | Should -Be 0
    }
    It "default thresholds: 96% -> 60% does not re-arm" {
        (Invoke-MonitorWithState -InitialState @{ firedPct=95; lastPct=96 } -Pct 60).firedPct | Should -Be 95
    }
    It "a drop that starts below the lowest threshold does not re-arm" {
        (Invoke-MonitorWithState -InitialState @{ firedPct=70; lastPct=69 } -Pct 30).firedPct | Should -Be 70
    }
    It "custom 90/95/97: 98% -> 75% does not re-arm, 98% -> 69% does" {
        (Invoke-MonitorWithState -Thresholds @(90,95,97) -InitialState @{ firedPct=97; lastPct=98 } -Pct 75).firedPct | Should -Be 97
        (Invoke-MonitorWithState -Thresholds @(90,95,97) -InitialState @{ firedPct=97; lastPct=98 } -Pct 69).firedPct | Should -Be 0
    }
    It "after the re-arm, crossing 70% again fires and leaves a marker" {
        Invoke-MonitorWithState -InitialState @{ firedPct=95; lastPct=96 } -Pct 30 | Out-Null
        (Invoke-MonitorWithState -KeepState -Pct 72).firedPct | Should -Be 70
        Join-Path $Script:TmpClaude "pending-context-save.json" | Should -Exist
    }
}
```

In `Invoke-Installer.Tests.ps1`:
- `Describe "install-v3.ps1 - monitor-config.json"`: `It "defaults context_thresholds_pct to 70, 85, 95" { @($Script:CleanCfg.context_thresholds_pct) | Should -Be @(70, 85, 95) }`
- `Describe "...switching a full install to monitor-only"`: in `BeforeAll`, next to `autocompact_buffer_tokens`, set `context_thresholds_pct` to `@(93)`; in the two tests that already assert `autocompact_buffer_tokens` add `@(<cfg>.context_thresholds_pct) | Should -Be @(93)`.

- [ ] **Step 3: Run to verify they fail**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/sdd/2026-12-02-autocompact-window/run.ps1 -Paths tests/Invoke-ThresholdLogic.Tests.ps1,tests/Invoke-Installer.Tests.ps1`
Expected: every `firedPct` assertion FAILS (the key does not exist yet), the installer default is `$null`.

- [ ] **Step 4: Implement in `.claude/hooks/statusline-monitor.ps1`**

- `ConvertTo-ThresholdList` next to the Task 1 functions; `$cfg` default `context_thresholds_pct=@(70,85,95)`, overwritten by `ConvertTo-ThresholdList $c.context_thresholds_pct` when the key is present.
- State hashtable: `firedPct = 0` instead of `t70/t85/t95`; read it with `[int]`.
- Reset `firedPct = 0` when `$isNewSession` or `$isCompacted`, with `$min = $cfg.context_thresholds_pct[0]` and `$isCompacted = ($state.lastPct -ge $min) -and ($pct -lt ($min - 20))`. One comment line: a compaction (or raising `/autocompact` mid-session) drops pct sharply and opens room for a new cycle.
- Fire: `$crossed` = highest configured threshold `-le $pct`; when it exists and is `-gt $state.firedPct`, set `$state.firedPct = $crossed` and `$trigger = "threshold_${crossed}pct_used"`. This replaces the three-branch chain.
- Marker: `threshold = $crossed` (the `switch` on the trigger name goes away).
- The `$alert` label block and the bar gradient are untouched.

- [ ] **Step 5: Mirror into `install-v3.ps1`** (here-string, `$defaultCfg`, `> Trigger:` line) and update `.claude/commands/save-context.md`. `context_thresholds_pct` is a user key: not in `$modeKeys`. Check the BOM.

- [ ] **Step 6: Run the full suite** — `tests/Run-Tests.ps1`, expected all PASS.

- [ ] **Step 7: Commit**

```bash
git add .claude/hooks/statusline-monitor.ps1 .claude/commands/save-context.md install-v3.ps1 tests/Invoke-ThresholdLogic.Tests.ps1 tests/Invoke-Installer.Tests.ps1
git commit -m "feat: configurable context thresholds, re-armed after a compaction"
```

---

### Task 3: Same behaviour in `install-v3.sh`

**Files:**
- Modify: `install-v3.sh` — default config heredoc (~line 140–155) and python merge (~158–192); statusline python block (222–307); jq fallback (308–335); state read/write (344–351, 427–429); new-session line 382 and the threshold chain 385–387; marker `case` 451–452; `> Trigger:` line 1014; header/summary text mentioning 70/85/95 (lines 4, 44, 1273).

**Interfaces:**
- Consumes: the rules from Task 1/2 (Global Constraints).
- Produces: python functions inside the statusline heredoc: `window_tokens(value) -> int | str | None` (mirror of `ConvertTo-WindowTokens`), `settings_files(project_dir) -> list[str]`, `resolve_trigger(model_id, model_window, buffer, files) -> int`. Managed path by `sys.platform`: `darwin` → `/Library/Application Support/ClaudeCode/managed-settings.json`; `win32`/`cygwin`/`msys` → `os.environ["ProgramFiles"]\ClaudeCode\managed-settings.json`; else `/etc/claude-code/managed-settings.json`. User dir: `CLAUDE_CONFIG_DIR` or `~/.claude`. Buffer: `autocompact_buffer_tokens` from `<project_dir>/.claude/monitor-config.json`, default 33000. Thresholds: python function `threshold_list(value) -> list[int]` (mirror of `ConvertTo-ThresholdList`), exported to bash as `THRESHOLDS` (space-separated, ascending). State: bash var `fired_pct`, JSON key `firedPct`; `t70`/`t85`/`t95` are no longer read or written.

- [ ] **Step 1: Python path** — implement the three functions; pct/`tok_str` use the trigger exactly as Task 1 Step 6; print nothing new to bash except the already-exported `PCT` and `TOK_STR`.
- [ ] **Step 2: jq fallback** — bash function `resolve_trigger_jq` with the same precedence; per file `jq -r --arg m "$MODEL_ID" '(.modelSettings[$m].autoCompactWindow // .modelSettings[($m|sub("\\[.*\\]$";""))].autoCompactWindow // .autoCompactWindow // empty)'`; `autoCompactEnabled` via `jq -r '.autoCompactEnabled // empty'`; suffix parsing in bash/awk. `TOK_STR` becomes `${TOKENS_USED}/${TRIGGER}` (raw numbers, as the jq path does today).
- [ ] **Step 3: Thresholds and rearm** — the chain at 385–387 becomes a loop over `$THRESHOLDS` that keeps the highest value `<= $PCT`; fire when it is `> $fired_pct`, with `TRIGGER="threshold_${crossed}pct_used"` and `THRESHOLD_PCT=$crossed` (the `case` at 451–452 goes away). Reset `fired_pct=0` on the existing new-session rule or when `last_pct >= min` and `PCT < min - 20`. jq path: `jq -r '.context_thresholds_pct | if type=="array" then .[] else . end'`, validated in bash with the same rule; no jq and no python → `THRESHOLDS="70 85 95"`.
- [ ] **Step 4: Config default** — `"autocompact_buffer_tokens": 33000` and `"context_thresholds_pct": [70, 85, 95]` in the created-defaults heredoc and in the python merge's default dict (not mode keys). `> Trigger:` line lists `threshold_<N>pct_used`.
- [ ] **Step 5: Verify by hand** (no bash test suite exists). In Git Bash, with a `python3` shim (`python3` here is the Windows Store stub):

```bash
T=$(mktemp -d); mkdir -p "$T/bin" "$T/proj/.claude" "$T/user"
printf '#!/bin/sh\nexec python "$@"\n' > "$T/bin/python3"; chmod +x "$T/bin/python3"
cd "$T/proj" && PATH="$T/bin:$PATH" bash /c/Users/joaob/Documents/claude_code/token_monitor/install-v3.sh --no-hooks </dev/null >/dev/null
# Windows python cannot open /tmp/... paths that arrive inside the JSON: use a C:/ path
PD=$(cygpath -m "$T/proj")
P='{"model":{"id":"claude-fable-5-2","display_name":"Fable"},"context_window":{"context_window_size":1000000,"total_input_tokens":233000,"total_output_tokens":0,"used_percentage":23},"workspace":{"project_dir":"'"$PD"'"}}'
echo "$P" | PATH="$T/bin:$PATH" CLAUDE_CONFIG_DIR="$T/user" bash .claude/hooks/statusline-monitor.sh   # expect 64% (233k/367k)
echo '{"modelSettings":{"claude-fable-5-2":{"autoCompactWindow":500000}}}' > "$T/user/settings.json"
echo "$P" | PATH="$T/bin:$PATH" CLAUDE_CONFIG_DIR="$T/user" bash .claude/hooks/statusline-monitor.sh   # expect 50% (233k/467k)
# thresholds: set "context_thresholds_pct": [40, 45] in .claude/monitor-config.json, delete .claude/threshold-state.json, run again
cat .claude/threshold-state.json   # expect "firedPct": 45
```

Then repeat the two runs with a PATH that hides python3 but has `jq` (if `jq` is installed; if not, note in the commit that the jq path was not exercised): expect `233000/367000` and `233000/467000`.

- [ ] **Step 6: Run the Pester suite** (`Invoke-Installer` does not cover `.sh`, but nothing else may break) — all PASS.
- [ ] **Step 7: Commit**

```bash
git add install-v3.sh
git commit -m "feat(sh): auto-compact trigger and post-compaction re-arm in the bash installer"
```

---

### Task 4: Docs, latency check, real-session check

**Files:**
- Modify: `tests/README.md` (threshold wording)
- Modify: `README.md` (percentage section ~line 34–36; monitor-config keys incl. `context_thresholds_pct` with the `[90, 95, 97]` and `[93]` examples and the validation rule; troubleshooting: `--autocompact` not visible, tune `autocompact_buffer_tokens` if the bar passes 100% without compacting)
- Modify: `CLAUDE.md` (Versão atual → 3.8 with one-paragraph summary, previous → 3.7; "Cálculo de porcentagem" rewritten around the trigger; "Configuração de display" lists `autocompact_buffer_tokens` as a user key preserved on reinstall; "Regras de threshold" rewritten around `context_thresholds_pct` / `firedPct` / `threshold_<N>pct_used` and the post-compaction rearm; every other "70/85/95" that describes behaviour (not the fixed labels) updated; test count; "Como testar" adds: set `CLAUDE_CODE_AUTO_COMPACT_WINDOW` in a shell and pipe a payload to see the denominator change)
- Modify: `CONTEXT.md` (refresh to v3.8 state)

- [ ] **Step 1: Latency** — median of 20 runs of the hook with a 1M payload, on `master`'s version vs this branch:

```powershell
$p = '{"model":{"id":"claude-opus-5-5"},"context_window":{"context_window_size":1000000,"total_input_tokens":100000,"total_output_tokens":0,"used_percentage":10}}'
1..20 | % { (Measure-Command { $p | powershell -NoProfile -File .claude\hooks\statusline-monitor.ps1 }).TotalMilliseconds } | Sort-Object | Select-Object -Index 10
```

Expected: branch median ≤ master median + 50 ms. If over, cache parsed settings by file `LastWriteTimeUtc` before going further — and say so in the report.

- [ ] **Step 2: Real session** — this project's `.claude/settings.json` points the status bar at the repo hook, so the bar of the running session (Opus 5.5, `auto`) should read `/367k`. Ask the user to confirm what their bar shows; in a Fable session it should read `/467k`.
- [ ] **Step 3: Write the docs** listed above. Section names and the "edit hook and installer together" rule unchanged.
- [ ] **Step 4: Run the full suite** — all PASS; put the final count in CLAUDE.md.
- [ ] **Step 5: Commit**

```bash
git add README.md CLAUDE.md CONTEXT.md
git commit -m "docs: v3.8 — context measured against the auto-compact trigger"
```
