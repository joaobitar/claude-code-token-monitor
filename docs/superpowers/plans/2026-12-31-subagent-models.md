# v3.9 Subagent Models Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** While subagents are running, the status bar's model segment shows the main model plus the models of the running subagents (`Fable 5.2 + 2x Haiku 5.5`).

**Architecture:** `statusline-monitor.ps1` derives the session's `subagents/` directory from the payload's `transcript_path`, reads the `agent-<id>.meta.json` of every subagent that is still fresh, and appends their model names to the model segment. The installers add `refreshInterval: 10` to the `statusLine` setting so the bar re-runs while the main session is idle. The bash hook's python path gets the same logic.

**Tech Stack:** PowerShell 5.1, Pester 5, bash + python3.

**Spec:** `docs/superpowers/specs/2026-12-31-subagent-models-design.md`

## Global Constraints

- PowerShell 5.1, no extra dependencies. Every new file read / JSON parse is inside `try {} catch {}`; on any failure the bar prints exactly what it prints today.
- `.claude/hooks/statusline-monitor.ps1` and its here-string in `install-v3.ps1` stay identical (`Invoke-Installer.Tests.ps1` "is identical"). `install-v3.ps1` keeps its UTF-8 BOM; both files are CRLF.
- Subagent directory: `<transcript_path with the trailing .jsonl removed>\subagents`. Files: `agent-<id>.meta.json`, transcript `agent-<id>.jsonl` beside it.
- Running subagent = meta has no `finished: true` **and** is fresh: the `.jsonl`'s `LastWriteTime` (the meta's own when there is no `.jsonl` yet) is within the last **15 minutes**. Only fresh files are parsed.
- Display: main model first, then ` + <name>` per distinct subagent model, alphabetical by displayed name, `Nx ` prefix (ASCII `x`) when a model has more than one running subagent. Shown only when `show_model` is on. No new config key.
- Name from the meta's `model` string: drop a leading `claude-`, drop a trailing `[...]`, split on `-`, drop 8-digit parts; non-numeric parts joined by a space with the first letter of the first one upper-cased, then numeric parts joined by `.`. A meta whose `model` is missing, empty or not a string is ignored.
- `refreshInterval` value: `10`, written by both installers in both install modes.
- Do not stage the user's unrelated working-tree changes (`.claude/settings.json`, `.claude/hooks/post-worktree-sync.ps1`, `.claude/hooks/pre-compact.ps1`). `git add <explicit paths>` only.
- Commits end with `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- Test command: `powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-Tests.ps1` (181 green before this work). Pester needs the OneDrive client running.

## Review Focus

1. **Long session with many finished subagents** (hundreds of old `meta.json`) → no visible slowdown; stale files are skipped by timestamp before any parse. Pinned in Task 1 ("200 stale subagents") and measured in Task 4.
2. **Half-written or malformed `meta.json`** (Claude Code writing it while the bar runs) → that subagent is skipped, the bar prints. Pinned in Task 1.
3. **Payload without `transcript_path`, or no `subagents` directory** (older Claude Code, session without subagents) → bar identical to today. Pinned in Task 1.
4. **Interrupted subagent that never gets `finished`** → gone from the bar after 15 minutes. Pinned in Task 1 ("stale").
5. **Model strings of unexpected shape** (`claude-3-5-sonnet-20241022`, a custom name, a non-string) → readable name or skipped, never a crash. Pinned in Task 1 (name table).

---

### Task 1: Subagent models in `statusline-monitor.ps1`

**Files:**
- Modify: `.claude/hooks/statusline-monitor.ps1` (new functions next to `Format-Tokens`; the `show_model` line at the end)
- Modify: `install-v3.ps1` (same edit in the statusline here-string)
- Modify: `tests/helpers/New-TestPayload.ps1`
- Create: `tests/Invoke-SubagentModels.Tests.ps1`

**Interfaces:**
- Produces:
  - `Format-ModelName([string]$Model) -> [string]` — per the Global Constraints rule; `""` for an empty input.
  - `Get-SubagentModelSuffix([string]$TranscriptPath) -> [string]` — `""` when there is nothing to show, otherwise e.g. `" + 2x Haiku 5.5 + Opus 5.6"`. Never throws.
  - `New-TestPayload` gains `[string]$TranscriptPath = ""` (→ top-level `transcript_path`, omitted when empty).

- [ ] **Step 1: Extend the payload helper** with `-TranscriptPath`.

- [ ] **Step 2: Write `tests/Invoke-SubagentModels.Tests.ps1`**

Fixture (`BeforeAll`): temp base with `.claude\hooks\statusline-monitor.ps1` copied in (no `save-context.ps1`); `monitor-config.json` with every `show_*` true, every `save_on_*` false, `autocompact_buffer_tokens = 0`; child process isolated like the other suites (`CLAUDE_CONFIG_DIR`, `CLAUDE_MONITOR_MANAGED_SETTINGS`, no `CLAUDE_CODE_AUTO_COMPACT_WINDOW`). `$Script:Transcript = <tmp>\proj\sess.jsonl`, `$Script:SubDir = <tmp>\proj\sess\subagents`. Helpers: `Reset-SubagentFixture` (empties `$Script:SubDir`, rewrites the config; called from `BeforeEach` in each `Describe`), `New-Subagent -Id <string> [-Model <object>] [-Finished] [-AgeMinutes <int>] [-NoTranscript] [-RawMeta <string>]` (writes `agent-<Id>.meta.json` with `agentType` plus `model`/`finished` as given, or `-RawMeta` verbatim; writes `agent-<Id>.jsonl` unless `-NoTranscript`; sets `LastWriteTime` of both to now minus `-AgeMinutes`), `Invoke-Bar [-NoTranscriptPath]` (payload: `-ModelName "Fable 5.2" -BudgetTokens 200000 -InputTokens 10000`, `-TranscriptPath $Script:Transcript` unless the switch; returns stdout with ANSI stripped).

```powershell
Describe "statusline-monitor.ps1 - subagent models" {
    BeforeEach { Reset-SubagentFixture }

    It "no subagents directory: the bar ends with the main model" {
        Remove-Item $Script:SubDir -Recurse -Force
        Invoke-Bar | Should -Match '\| Fable 5\.2$'
    }
    It "payload without transcript_path: main model only" {
        New-Subagent -Id a1 -Model 'claude-haiku-5-5'
        Invoke-Bar -NoTranscriptPath | Should -Match '\| Fable 5\.2$'
    }
    It "one running subagent is appended" {
        New-Subagent -Id a1 -Model 'claude-haiku-5-5'
        Invoke-Bar | Should -Match '\| Fable 5\.2 \+ Haiku 5\.5$'
    }
    It "a finished subagent is not shown" {
        New-Subagent -Id a1 -Model 'claude-haiku-5-5' -Finished
        Invoke-Bar | Should -Match '\| Fable 5\.2$'
    }
    It "a stale subagent (no write for 20 minutes) is not shown" {
        New-Subagent -Id a1 -Model 'claude-haiku-5-5' -AgeMinutes 20
        Invoke-Bar | Should -Match '\| Fable 5\.2$'
    }
    It "a subagent that has a meta but no transcript yet is shown" {
        New-Subagent -Id a1 -Model 'haiku' -NoTranscript
        Invoke-Bar | Should -Match '\| Fable 5\.2 \+ Haiku$'
    }
    It "groups by model, counts, and sorts by name" {
        New-Subagent -Id a1 -Model 'claude-opus-5-6'
        New-Subagent -Id a2 -Model 'claude-haiku-5-5'
        New-Subagent -Id a3 -Model 'claude-haiku-5-5'
        Invoke-Bar | Should -Match '\| Fable 5\.2 \+ 2x Haiku 5\.5 \+ Opus 5\.6$'
    }
    It "a subagent on the main model is still shown" {
        New-Subagent -Id a1 -Model 'claude-fable-5-2'
        Invoke-Bar | Should -Match '\| Fable 5\.2 \+ Fable 5\.2$'
    }
    It "a malformed meta.json is skipped and the others still show" {
        New-Subagent -Id a1 -RawMeta '{ "agentType": "x", "mod'
        New-Subagent -Id a2 -Model 'claude-haiku-5-5'
        Invoke-Bar | Should -Match '\| Fable 5\.2 \+ Haiku 5\.5$'
    }
    It "a meta without a usable model is skipped" {
        New-Subagent -Id a1
        New-Subagent -Id a2 -Model 42
        Invoke-Bar | Should -Match '\| Fable 5\.2$'
    }
    It "show_model off hides subagent models too" {
        # config rewritten with show_model = $false
        New-Subagent -Id a1 -Model 'claude-haiku-5-5'
        Invoke-Bar | Should -Not -Match 'Haiku|Fable'
    }
    It "200 stale subagents next to one running one: only the running one shows" {
        1..200 | ForEach-Object { New-Subagent -Id "old$_" -Model 'claude-opus-5-6' -AgeMinutes 60 }
        New-Subagent -Id a1 -Model 'claude-haiku-5-5'
        Invoke-Bar | Should -Match '\| Fable 5\.2 \+ Haiku 5\.5$'
    }
    It "model <Model> is shown as <Expect>" -ForEach @(
        @{ Model = 'claude-haiku-5-5';            Expect = 'Haiku 5.5' }
        @{ Model = 'haiku';                       Expect = 'Haiku' }
        @{ Model = 'claude-opus-4-6[1m]';         Expect = 'Opus 4.6' }
        @{ Model = 'claude-sonnet-4-5-20250929';  Expect = 'Sonnet 4.5' }
        @{ Model = 'claude-3-5-sonnet-20241022';  Expect = 'Sonnet 3.5' }
        @{ Model = 'my-custom-model';             Expect = 'My custom model' }
    ) {
        New-Subagent -Id a1 -Model $Model
        Invoke-Bar | Should -Match ('\| Fable 5\.2 \+ ' + [regex]::Escape($Expect) + '$')
    }
}
```

- [ ] **Step 3: Run to verify they fail**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.0; Invoke-Pester tests/Invoke-SubagentModels.Tests.ps1 -Output Detailed"`
Expected: every test that expects a ` + ...` suffix FAILS; the "main model only" tests PASS.

- [ ] **Step 4: Implement** `Format-ModelName` and `Get-SubagentModelSuffix` in the hook; the last `$parts` line becomes the model plus `Get-SubagentModelSuffix ([string]$json.transcript_path)`. One `Get-ChildItem` on the directory; the freshness check uses timestamps only; `meta.json` is read only for fresh entries.

- [ ] **Step 5: Mirror into `install-v3.ps1`**; check the BOM.

- [ ] **Step 6: Run the full suite** — expected all PASS.

- [ ] **Step 7: Commit**

```bash
git add .claude/hooks/statusline-monitor.ps1 install-v3.ps1 tests/helpers/New-TestPayload.ps1 tests/Invoke-SubagentModels.Tests.ps1
git commit -m "feat: show the models of running subagents in the status bar"
```

---

### Task 2: `refreshInterval` in the installed `statusLine`

**Files:**
- Modify: `install-v3.ps1` (`$newSettings.statusLine`, ~line 1035)
- Modify: `install-v3.sh` (python merge ~line 1250; the two `settings.json` heredocs ~1285 and ~1308)
- Test: `tests/Invoke-Installer.Tests.ps1`

**Interfaces:**
- Produces: generated `settings.json` → `statusLine.refreshInterval = 10` (a number), in full and monitor-only installs and after a reinstall merge.

- [ ] **Step 1: Write the failing tests** — next to the three existing `statusLine` assertions (clean install line ~67, `-NoHooks` line ~204, reinstall merge line ~327): `$s.statusLine.refreshInterval | Should -Be 10`.
- [ ] **Step 2: Run `tests/Invoke-Installer.Tests.ps1`** — expected: the three new assertions FAIL with `$null`.
- [ ] **Step 3: Implement** in `install-v3.ps1` (`refreshInterval = 10` in the ordered hashtable, with a one-line comment: the bar otherwise goes quiet while the main session waits on subagents) and in the three places of `install-v3.sh`.
- [ ] **Step 4: Verify the `.sh` by hand** — install into a temp dir with the `python3` shim, once fresh and once over an existing `settings.json`; `python -c "import json; print(json.load(open('.claude/settings.json'))['statusLine'])"` shows `'refreshInterval': 10` both times.
- [ ] **Step 5: Run the full suite** — all PASS.
- [ ] **Step 6: Commit**

```bash
git add install-v3.ps1 install-v3.sh tests/Invoke-Installer.Tests.ps1
git commit -m "feat: refresh the status line every 10s so subagent models stay current"
```

---

### Task 3: Same model segment in the bash hook (python path)

**Files:**
- Modify: `install-v3.sh` (statusline python block: after `model = ...`; the `print(f"MODEL=...")` line; one comment in the jq branch)

**Interfaces:**
- Consumes: the rules in Global Constraints.
- Produces: python `model_label(value) -> str` and `subagent_suffix(transcript_path) -> str`, mirrors of the two PowerShell functions; `MODEL` exported to bash already carries the suffix. The jq fallback is unchanged and gets `# shortcut: no subagent models without python3, port subagent_suffix to jq if jq-only installs matter`.

- [ ] **Step 1: Implement** the two functions and append the suffix to `model` before it is printed.
- [ ] **Step 2: Verify by hand** in Git Bash with the `python3` shim: install with `--no-hooks` into a temp project; create `<tmp>/t/sess/subagents/agent-a.meta.json` (`{"model":"claude-haiku-5-5"}`), `agent-b.meta.json` (`{"model":"haiku","finished":true}`), `agent-c.meta.json` (`{"model":"claude-opus-5-6"}`) each with a `.jsonl` beside it; pipe a payload with `"transcript_path":"<tmp as C:/ path>/t/sess.jsonl"` and `display_name` `Fable 5.2`. Expected bar ending: `Fable 5.2 + Haiku 5.5 + Opus 5.6`. Then `touch -d '20 minutes ago'` on `agent-a.*` → `Fable 5.2 + Opus 5.6`.
- [ ] **Step 3: Run the Pester suite** — all PASS.
- [ ] **Step 4: Commit**

```bash
git add install-v3.sh
git commit -m "feat(sh): subagent models in the bash status bar (python path)"
```

---

### Task 4: Latency, real-session check, docs

**Files:**
- Modify: `README.md` (Funcionalidades; Display table row for `model`; a short "Modelos dos subagentes" note: where the data comes from, undocumented format, `refreshInterval`, 15-minute rule; Troubleshooting entry "modelo do subagente não aparece")
- Modify: `CLAUDE.md` (Versão atual → 3.9, anterior → 3.8; new subsection under "Arquitetura" with the data source, the running rule and why `refreshInterval` exists; "O que NÃO fazer": do not read the subagent transcript per refresh; test count and file count)
- Modify: `tests/README.md` (count, new file), `CONTEXT.md`

- [ ] **Step 1: Latency** — median of 20 runs, temp copies of the hook from `master` and from this branch, payload with a `transcript_path` whose `subagents` directory holds 200 stale metas and 2 running ones. Expected: branch median ≤ master median + 50 ms. If over, say so in the report before going further.
- [ ] **Step 2: Real session** — add `"refreshInterval": 10` to the `statusLine` of this repo's working-copy `.claude/settings.json` (not staged: the file carries the user's local paths), start a Haiku subagent that runs ~1 minute, and ask the user what the bar shows meanwhile. Expected: `Fable 5.2 + Haiku`.
- [ ] **Step 3: Write the docs** listed above.
- [ ] **Step 4: Run the full suite** — all PASS; put the final count in CLAUDE.md and tests/README.md.
- [ ] **Step 5: Commit**

```bash
git add README.md CLAUDE.md CONTEXT.md tests/README.md
git commit -m "docs: v3.9 — subagent models in the status bar"
```
