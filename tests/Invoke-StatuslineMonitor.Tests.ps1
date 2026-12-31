#Requires -Module Pester
<#
.SYNOPSIS
    Tests for .claude/hooks/statusline-monitor.ps1
.DESCRIPTION
    Runs the statusline-monitor.ps1 script via a child process, passing JSON via stdin,
    and asserts on the captured stdout output.
#>

BeforeAll {
    . "$PSScriptRoot\helpers\New-TestPayload.ps1"

    $ProjectRoot = Split-Path $PSScriptRoot -Parent
    $RealScript  = Join-Path $ProjectRoot ".claude\hooks\statusline-monitor.ps1"

    # Run a copy from a temp .claude/hooks/ so $PSScriptRoot resolves there:
    # the script reads monitor-config.json and writes threshold-state.json next to
    # itself, and the developer's own config (e.g. show_cost=false) must not decide
    # what these tests see.
    $Script:TmpBase   = Join-Path ([System.IO.Path]::GetTempPath()) "pester-statusline-$(Get-Random)"
    $Script:TmpClaude = Join-Path $Script:TmpBase ".claude"
    $TmpHooks         = Join-Path $Script:TmpClaude "hooks"
    New-Item -ItemType Directory -Path $TmpHooks -Force | Out-Null

    $Script:ScriptPath = Join-Path $TmpHooks "statusline-monitor.ps1"
    Copy-Item -Path $RealScript -Destination $Script:ScriptPath
    Copy-Item -Path (Join-Path $ProjectRoot ".claude\hooks\save-context.ps1") -Destination $TmpHooks

    # Every display field on, so assertions test the script, not a local config.
    # autocompact_buffer_tokens=0 and no Claude settings: a 200K payload resolves to a
    # 200000 trigger, so these tests keep measuring against context_window_size.
    @{
        show_repo = $true; show_branch = $true; show_context = $true; show_5h = $true
        show_reset = $true; show_week = $true; show_cost = $true; show_model = $true
        save_on_5h_threshold = $false; rate_limit_5h_threshold_pct = 96
        autocompact_buffer_tokens = 0
    } | ConvertTo-Json | Out-File (Join-Path $Script:TmpClaude "monitor-config.json") -Encoding UTF8 -Force

    # The script reads Claude Code's own settings (user dir, managed dir, env var) to
    # find the auto-compact window. Point all of them at empty temp dirs so the
    # developer's ~/.claude/settings.json or shell env cannot change what we see.
    $Script:IsoUserDir = Join-Path $Script:TmpBase "user-claude"
    $Script:IsoPfDir   = Join-Path $Script:TmpBase "pf"
    New-Item -ItemType Directory -Path $Script:IsoUserDir, $Script:IsoPfDir -Force | Out-Null

    # Helper: pipe JSON string to the script and capture stdout (ANSI stripped)
    function Invoke-StatuslineMonitor {
        param([string]$Json)

        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName               = "powershell.exe"
        $psi.Arguments              = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Script:ScriptPath`""
        $psi.UseShellExecute        = $false
        $psi.RedirectStandardInput  = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true
        $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $Script:IsoUserDir
        $psi.EnvironmentVariables['CLAUDE_MONITOR_MANAGED_SETTINGS'] = (Join-Path $Script:IsoPfDir 'managed-settings.json')
        $psi.EnvironmentVariables.Remove('CLAUDE_CODE_AUTO_COMPACT_WINDOW')

        $proc = [System.Diagnostics.Process]::Start($psi)
        $proc.StandardInput.WriteLine($Json)
        $proc.StandardInput.Close()

        $stdout = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit(15000) | Out-Null

        # Strip ANSI escape sequences so assertions are colour-agnostic
        $clean = $stdout -replace '\x1b\[[0-9;]*[mK]', ''
        return $clean.Trim()
    }
}

AfterAll {
    if ($Script:TmpBase -and (Test-Path $Script:TmpBase)) {
        Remove-Item $Script:TmpBase -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe "statusline-monitor.ps1 - percentage calculation" {

    It "calculates 73% when tokens sum to 146000 of 200000 budget" {
        # Cache tokens are deliberately left out of the sum: total_input_tokens
        # already includes them, so the hook adds input + output only.
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 126000 -OutputTokens 20000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '73%'
    }

    It "ignores cache_* fields, which are already counted in total_input_tokens" {
        # 120000/200000 = 60%; the 26000 cache tokens must not push it to 73%
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 100000 -OutputTokens 20000 -CacheWriteTokens 16000 -CacheReadTokens 10000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '60%'
    }

    It "applies ceil so 170001/200000 = 86% (not 85%)" {
        # 170001 / 200000 * 100 = 85.0005 -> ceil = 86
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 170001
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '86%'
    }

    It "falls back to used_percentage when budget_tokens is 0" {
        $payload = New-TestPayload -BudgetTokens 0 -UsedPercentage 45
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '45%'
    }
}

Describe "statusline-monitor.ps1 - token counter format" {

    It "shows tokens used over context window size (146k/200k)" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 126000 -OutputTokens 20000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '\(146k/200k\)'
    }

    It "on a 1M model shows the auto-compact window (400k), not 1000k" {
        # auto on a 1M model is 400K; this fixture's buffer is 0
        $payload = New-TestPayload -BudgetTokens 1000000 -InputTokens 140000 -OutputTokens 4000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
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

    It "omits the window size when the payload has no context_window_size" {
        $payload = New-TestPayload -BudgetTokens 0 -InputTokens 12000 -UsedPercentage 45
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '\(12k\)'
        $out | Should -Not -Match '12k/'
    }
}

Describe "statusline-monitor.ps1 - robustness" {

    It "does not crash and produces no output on empty input" {
        $out = Invoke-StatuslineMonitor -Json ""
        # Empty input should be silent (exit 0)
        $out | Should -BeNullOrEmpty
    }

    It "does not crash on invalid JSON" {
        # Script should exit 0 silently on bad JSON; just verify the helper call completes
        $out = Invoke-StatuslineMonitor -Json "{ this is not valid json !!!"
        # Output will be empty because the script exits early on parse failure
        $out | Should -BeNullOrEmpty
    }
}

Describe "statusline-monitor.ps1 - rate limit fields" {

    It "shows 5h percentage in output" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 10000 -Pct5h 32
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '5h:.*32%'
    }

    It "shows weekly percentage in output" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 10000 -PctWeek 17
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'Week:.*17%'
    }

    It "shows reset time when resets_at is provided" {
        # Use a future Unix timestamp; we just need to verify a HH:mm appears
        $futureTs = [long][DateTimeOffset]::UtcNow.AddHours(2).ToUnixTimeSeconds()
        $payload  = New-TestPayload -BudgetTokens 200000 -InputTokens 10000 -ResetsAt $futureTs
        $json     = $payload | ConvertTo-Json -Depth 5
        $out      = Invoke-StatuslineMonitor -Json $json
        # Should contain a time like "reset 14:30" — match HH:mm pattern
        $out | Should -Match 'reset \d{2}:\d{2}'
    }

    It "shows '?' for reset time when resets_at is 0" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 10000 -ResetsAt 0
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'reset \?'
    }
}

Describe "statusline-monitor.ps1 - cost display" {

    It "shows total_cost_usd as dollar amount" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 10000 -TotalCostUsd 0.042
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        # Dot, not comma: the amount is USD and the script formats it with
        # InvariantCulture, so a pt-BR machine must not print "$0,042"
        $out | Should -Match '\$0\.042'
    }

    It "shows zero cost when not provided" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 10000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '\$0\.000'
    }

    It "keeps the decimal separator locale-independent for large amounts" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 10000 -TotalCostUsd 1.234
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '\$1\.234'
    }
}

Describe "statusline-monitor.ps1 - model name" {

    It "shows model display name in output" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 10000 -ModelName "Claude Sonnet 4.6"
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'Claude Sonnet 4\.6'
    }
}

Describe "statusline-monitor.ps1 - alert levels" {

    It "shows FREE when pct < 20" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 5000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'FREE'
    }

    It "shows OK when pct >= 20 and < 70" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 80000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'OK'
    }

    It "shows ATN when pct >= 70 and < 85" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 146000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'ATN'
    }

    It "shows WARN when pct >= 85 and < 95" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 172000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'WARN'
    }

    It "shows CRIT when pct >= 95" {
        $payload = New-TestPayload -BudgetTokens 200000 -InputTokens 191000
        $json    = $payload | ConvertTo-Json -Depth 5
        $out     = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'CRIT'
    }
}

Describe "statusline-monitor.ps1 - context threshold marker" {
    # statusLine stdout only reaches the terminal, so crossing a threshold cannot
    # ask Claude for anything directly. It drops a marker instead, and stop-hook.ps1
    # turns that into the decision:block that makes Claude write CONTEXT.md.

    BeforeEach {
        foreach ($f in @("threshold-state.json", "pending-context-save.json")) {
            $p = Join-Path $Script:TmpClaude $f
            if (Test-Path $p) { Remove-Item $p -Force }
        }
        $Script:Marker = Join-Path $Script:TmpClaude "pending-context-save.json"
    }

    It "drops the marker when a threshold is crossed" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 172000 | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $Script:Marker | Should -Exist
    }

    It "records the trigger, threshold and pct that fired" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 172000 | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $m = Get-Content $Script:Marker -Raw | ConvertFrom-Json
        $m.trigger   | Should -Be "threshold_85pct_used"
        $m.threshold | Should -Be 85
        $m.pct       | Should -Be 86
        $m.createdAt | Should -BeGreaterThan 0
    }

    It "maps the 95% trigger to threshold 95" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 191000 | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $m = Get-Content $Script:Marker -Raw | ConvertFrom-Json
        $m.threshold | Should -Be 95
    }

    It "does not drop a marker below 70%" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 80000 | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $Script:Marker | Should -Not -Exist
    }

    It "does not re-drop the marker for a threshold that already fired" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 172000 | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        Remove-Item $Script:Marker -Force            # simulate the Stop hook consuming it
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $Script:Marker | Should -Not -Exist
    }

    It "says it is asking Claude, not that it saved the file itself" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 172000 | ConvertTo-Json -Depth 5
        $out  = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'asking Claude to write CONTEXT\.md'
    }

    It "clears a marker left stale for over an hour" {
        [ordered]@{
            pct = 86; threshold = 85; trigger = "threshold_85pct_used"
            createdAt = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 7200
        } | ConvertTo-Json | Out-File $Script:Marker -Encoding UTF8 -Force

        # A payload below every threshold, so the elseif cleanup branch is the one that runs
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 80000 | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $Script:Marker | Should -Not -Exist
    }

    It "keeps a fresh marker that the Stop hook has not consumed yet" {
        [ordered]@{
            pct = 86; threshold = 85; trigger = "threshold_85pct_used"
            createdAt = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        } | ConvertTo-Json | Out-File $Script:Marker -Encoding UTF8 -Force

        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 80000 | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $Script:Marker | Should -Exist
    }

    It "drops no marker when save-context.ps1 is missing" {
        # Nothing would consume it and Start-Process would target a nonexistent file
        $saveScript = Join-Path (Split-Path $Script:ScriptPath -Parent) "save-context.ps1"
        Rename-Item $saveScript "$saveScript.bak"
        try {
            $json = New-TestPayload -BudgetTokens 200000 -InputTokens 172000 | ConvertTo-Json -Depth 5
            $out  = Invoke-StatuslineMonitor -Json $json
            $Script:Marker | Should -Not -Exist
            $out | Should -Not -Match 'asking Claude'
        } finally {
            Rename-Item "$saveScript.bak" $saveScript
        }
    }
}


Describe "statusline-monitor.ps1 - weekly rate-limit marker" {
    # Mirrors the 5h alert: the weekly window is the only other rate limit in the
    # payload, and hitting it is worth a heads-up too. The marker is consumed by
    # stop-hook.ps1; re-arming keys off seven_day.resets_at changing, not pct dipping.

    BeforeAll {
        $Script:CfgFile   = Join-Path $Script:TmpClaude "monitor-config.json"
        $Script:CfgBackup = Get-Content $Script:CfgFile -Raw
        @{
            show_repo = $true; show_branch = $true; show_context = $true; show_5h = $true
            show_reset = $true; show_week = $true; show_cost = $true; show_model = $true
            save_on_5h_threshold = $false; rate_limit_5h_threshold_pct = 96
            save_on_weekly_threshold = $true; rate_limit_weekly_threshold_pct = 96
            autocompact_buffer_tokens = 0
        } | ConvertTo-Json | Out-File $Script:CfgFile -Encoding UTF8 -Force
        $Script:WeekMarker = Join-Path $Script:TmpClaude "pending-weekly-alert.json"
        $Script:WeekReset  = [long][DateTimeOffset]::UtcNow.AddDays(3).ToUnixTimeSeconds()

        function Set-CfgValue([string]$Key, $Value) {
            $c = Get-Content $Script:CfgFile -Raw | ConvertFrom-Json
            $c | Add-Member -NotePropertyName $Key -NotePropertyValue $Value -Force
            $c | ConvertTo-Json | Out-File $Script:CfgFile -Encoding UTF8 -Force
        }
    }

    AfterAll {
        $Script:CfgBackup | Out-File $Script:CfgFile -Encoding UTF8 -Force
    }

    BeforeEach {
        foreach ($f in @("threshold-state.json", "pending-weekly-alert.json", "pending-context-save.json")) {
            $p = Join-Path $Script:TmpClaude $f
            if (Test-Path $p) { Remove-Item $p -Force }
        }
    }

    It "drops the weekly marker when the weekly limit is crossed" {
        $json = New-TestPayload -PctWeek 97 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $Script:WeekMarker | Should -Exist
    }

    It "records pctWeek, threshold and a date+time reset string" {
        $json = New-TestPayload -PctWeek 97 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $m = Get-Content $Script:WeekMarker -Raw | ConvertFrom-Json
        $m.pctWeek   | Should -Be 97
        $m.threshold | Should -Be 96
        $m.resetsAt  | Should -Be $Script:WeekReset
        # The weekly reset is days away, so an HH:mm alone would be meaningless
        $m.resetStr  | Should -Match '^\d{2}/\d{2} \d{2}:\d{2}$'
    }

    It "does not drop the weekly marker below the threshold" {
        $json = New-TestPayload -PctWeek 80 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $Script:WeekMarker | Should -Not -Exist
    }

    It "does not re-drop the marker inside the same weekly window" {
        $json = New-TestPayload -PctWeek 97 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        Remove-Item $Script:WeekMarker -Force            # simulate the Stop hook consuming it
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $Script:WeekMarker | Should -Not -Exist
    }

    It "re-arms when seven_day.resets_at changes" {
        $json = New-TestPayload -PctWeek 97 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        Remove-Item $Script:WeekMarker -Force
        $next = New-TestPayload -PctWeek 97 -ResetsAtWeek ($Script:WeekReset + 604800) | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $next | Out-Null
        $Script:WeekMarker | Should -Exist
    }

    It "honours a custom rate_limit_weekly_threshold_pct" {
        Set-CfgValue rate_limit_weekly_threshold_pct 50
        try {
            $json = New-TestPayload -PctWeek 55 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
            Invoke-StatuslineMonitor -Json $json | Out-Null
            $Script:WeekMarker | Should -Exist
            (Get-Content $Script:WeekMarker -Raw | ConvertFrom-Json).threshold | Should -Be 50
        } finally {
            Set-CfgValue rate_limit_weekly_threshold_pct 96
        }
    }

    It "does nothing when save_on_weekly_threshold is false" {
        Set-CfgValue save_on_weekly_threshold $false
        try {
            $json = New-TestPayload -PctWeek 99 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
            Invoke-StatuslineMonitor -Json $json | Out-Null
            $Script:WeekMarker | Should -Not -Exist
        } finally {
            Set-CfgValue save_on_weekly_threshold $true
        }
    }

    It "prints a weekly notification line above the bar" {
        $json = New-TestPayload -PctWeek 97 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
        $out  = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'Weekly rate limit at 97%'
    }

    It "says it is asking Claude, not that it saved the file itself" {
        $json = New-TestPayload -PctWeek 97 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
        $out  = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'asking Claude to update CONTEXT\.md'
        $out | Should -Not -Match 'saving CONTEXT\.md'
    }

    It "prints both notification lines when context and weekly thresholds cross together" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 172000 -PctWeek 97 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
        $out  = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match 'Context at 86%'
        $out | Should -Match 'Weekly rate limit at 97%'
    }

    It "drops no marker when save-context.ps1 is missing (monitor-only install with a hand-edited flag)" {
        $saveScript = Join-Path (Split-Path $Script:ScriptPath -Parent) "save-context.ps1"
        Rename-Item $saveScript "$saveScript.bak"
        try {
            $json = New-TestPayload -PctWeek 97 -ResetsAtWeek $Script:WeekReset | ConvertTo-Json -Depth 5
            Invoke-StatuslineMonitor -Json $json | Out-Null
            $Script:WeekMarker | Should -Not -Exist
        } finally {
            Rename-Item "$saveScript.bak" $saveScript
        }
    }
}

Describe "statusline-monitor.ps1 - save_on_context_threshold flag" {
    # A monitor-only install has no save-context.ps1 and no Stop hook, so the
    # context thresholds must be switchable off without touching the display.

    BeforeAll {
        $Script:CfgFile   = Join-Path $Script:TmpClaude "monitor-config.json"
        $Script:CfgBackup = Get-Content $Script:CfgFile -Raw
        $c = Get-Content $Script:CfgFile -Raw | ConvertFrom-Json
        $c | Add-Member -NotePropertyName save_on_context_threshold -NotePropertyValue $false -Force
        $c | ConvertTo-Json | Out-File $Script:CfgFile -Encoding UTF8 -Force
        $Script:CtxMarker = Join-Path $Script:TmpClaude "pending-context-save.json"
    }

    AfterAll {
        $Script:CfgBackup | Out-File $Script:CfgFile -Encoding UTF8 -Force
    }

    BeforeEach {
        foreach ($f in @("threshold-state.json", "pending-context-save.json")) {
            $p = Join-Path $Script:TmpClaude $f
            if (Test-Path $p) { Remove-Item $p -Force }
        }
    }

    It "does not drop the context marker when the flag is off" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 172000 | ConvertTo-Json -Depth 5
        Invoke-StatuslineMonitor -Json $json | Out-Null
        $Script:CtxMarker | Should -Not -Exist
    }

    It "does not print the asking-Claude line when the flag is off" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 172000 | ConvertTo-Json -Depth 5
        $out  = Invoke-StatuslineMonitor -Json $json
        $out | Should -Not -Match 'asking Claude'
    }

    It "still renders the context percentage" {
        $json = New-TestPayload -BudgetTokens 200000 -InputTokens 172000 | ConvertTo-Json -Depth 5
        $out  = Invoke-StatuslineMonitor -Json $json
        $out | Should -Match '86%'
    }
}
