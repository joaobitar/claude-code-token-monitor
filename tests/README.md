# Token Monitor Tests

Automated tests for Claude Code Token Monitor v3.7 using **Pester v5**. 131 tests.

## Quick start

```powershell
# From the project root:
powershell -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
```

`Run-Tests.ps1` will install Pester v5 automatically if it is not already present.

## Structure

```
tests/
├── helpers/
│   └── New-TestPayload.ps1             # JSON payload builder
├── Invoke-StatuslineMonitor.Tests.ps1  # pct calculation, alert levels, cost, rate limits, context/weekly markers
├── Invoke-ThresholdLogic.Tests.ps1     # 70/85/95% state machine
├── Invoke-SaveContext.Tests.ps1        # CONTEXT.md creation, prose preserve and log appending
├── Invoke-StopHook.Tests.ps1           # marker files -> decision:block (context, 5h, weekly)
├── Invoke-Installer.Tests.ps1          # install-v3.ps1: files, merge logic, -NoHooks mode, hook sync with repo
├── Run-Tests.ps1                       # entry point
└── README.md
```

## Running individual test files

```powershell
# Pester must already be imported
Import-Module Pester -MinimumVersion 5.0.0
Invoke-Pester -Path tests\Invoke-StatuslineMonitor.Tests.ps1 -Output Detailed
```

## Requirements

- Windows PowerShell 5.1 or PowerShell 7+
- Internet access for the first run (to download Pester from PSGallery)
- `git` available on `PATH` (used by save-context tests)

## Notes

- Tests never modify files in the real project. Each test suite creates its own
  temporary directory under `$env:TEMP` and cleans it up in `AfterAll`.
- Both the statusline and threshold suites copy `statusline-monitor.ps1` into a temp
  `.claude/hooks/` so `$PSScriptRoot` resolves to a controlled location. That is what
  keeps `threshold-state.json` out of the project — and what stops the developer's own
  `monitor-config.json` (e.g. `show_cost: false`) from deciding whether a test passes.
  The statusline suite writes its own config with every display field enabled.
- `New-TestPayload.ps1` must mirror the real statusLine payload field names. It emits
  `context_window_size`; a stale name there silently zeroes the budget and fails every
  percentage, alert-level and threshold test at once.
- The hooks sum `total_input_tokens` + `total_output_tokens` only — the `cache_*` fields
  are already included in the former, so tests must not add them on top.
- Test results are written to `tests\TestResults.xml` (NUnit XML format) for
  CI consumption.
