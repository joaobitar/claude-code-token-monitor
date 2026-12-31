#Requires -Module Pester
<#
.SYNOPSIS
    Tests for threshold logic in statusline-monitor.ps1.
.DESCRIPTION
    Tests the context threshold state machine (context_thresholds_pct, default
    70/85/95, tracked as firedPct) by running the script with a temporary
    .claude/ directory (via a wrapper that pre-seeds the threshold-state.json) and
    verifying the resulting state file after each run.

    Strategy: we point PSScriptRoot inside a temp directory that mimics the .claude/hooks/
    structure, so the script writes threshold-state.json to our temp location.
    We use a thin wrapper script that dot-sources nothing — instead we pass the real
    script path but override its hooks/claude dirs by placing a symlink-like copy.

    Simpler alternative used here: we create a copy of statusline-monitor.ps1 in a
    temp directory so that $PSScriptRoot resolves to our controlled location, letting
    us pre-seed and read threshold-state.json without touching the real project.
#>

BeforeAll {
    . "$PSScriptRoot\helpers\New-TestPayload.ps1"

    $ProjectRoot   = Split-Path $PSScriptRoot -Parent
    $RealScript    = Join-Path $ProjectRoot ".claude\hooks\statusline-monitor.ps1"

    # We need save-context.ps1 too (threshold logic calls it via Start-Process)
    $RealSaveCtx   = Join-Path $ProjectRoot ".claude\hooks\save-context.ps1"

    # Build a temp directory that mimics .claude/hooks/ so $PSScriptRoot points there.
    # We copy both scripts into it; threshold-state.json will be written one level up.
    $Script:TmpBase  = Join-Path ([System.IO.Path]::GetTempPath()) "pester-threshold-$(Get-Random)"
    $Script:TmpHooks = Join-Path $Script:TmpBase ".claude\hooks"
    $Script:TmpClaude= Join-Path $Script:TmpBase ".claude"

    New-Item -ItemType Directory -Path $Script:TmpHooks -Force | Out-Null

    $Script:TmpScript  = Join-Path $Script:TmpHooks "statusline-monitor.ps1"
    $Script:TmpSaveCtx = Join-Path $Script:TmpHooks "save-context.ps1"

    Copy-Item -Path $RealScript  -Destination $Script:TmpScript
    Copy-Item -Path $RealSaveCtx -Destination $Script:TmpSaveCtx

    $Script:StateFile = Join-Path $Script:TmpClaude "threshold-state.json"

    $Script:CfgFile       = Join-Path $Script:TmpClaude "monitor-config.json"
    $Script:PendingMarker = Join-Path $Script:TmpClaude "pending-context-save.json"

    # Keep the developer's ~/.claude/settings.json, managed settings and shell env
    # out of the auto-compact resolution.
    $Script:IsoUserDir = Join-Path $Script:TmpBase "user-claude"
    $Script:IsoPfDir   = Join-Path $Script:TmpBase "pf"
    New-Item -ItemType Directory -Path $Script:IsoUserDir, $Script:IsoPfDir -Force | Out-Null

    # Helper: write a state file, run the monitor with given pct, return resulting state
    function Invoke-MonitorWithState {
        param(
            [hashtable]$InitialState = $null,
            [int]$Pct                = 0,
            [long]$BudgetTokens      = 200000,
            [object]$Thresholds      = $null,
            [string]$SessionId       = "",
            [switch]$KeepState
        )

        # Rewritten on every call so no test inherits another one's thresholds. Only
        # these keys: every other key keeps its default (save_on_* on), and with
        # buffer 0 and no Claude settings a 200K payload resolves to a 200000 trigger.
        $cfg = @{ autocompact_buffer_tokens = 0 }
        if ($PSBoundParameters.ContainsKey('Thresholds')) { $cfg.context_thresholds_pct = $Thresholds }
        $cfg | ConvertTo-Json | Out-File $Script:CfgFile -Encoding UTF8 -Force

        # Seed state file
        if ($InitialState) {
            $InitialState | ConvertTo-Json -Depth 5 | Out-File $Script:StateFile -Encoding UTF8 -Force
        } elseif (-not $KeepState -and (Test-Path $Script:StateFile)) {
            Remove-Item $Script:StateFile -Force
        }

        # Build a payload that produces the desired pct
        # pct = ceil(tokensUsed / budget * 100)  =>  tokensUsed = ceil(pct * budget / 100)
        $tokensNeeded = [long][math]::Ceiling($Pct * $BudgetTokens / 100.0)
        $payload = New-TestPayload -BudgetTokens $BudgetTokens -InputTokens $tokensNeeded -SessionId $SessionId

        $json = $payload | ConvertTo-Json -Depth 5

        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName               = "powershell.exe"
        $psi.Arguments              = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Script:TmpScript`""
        $psi.UseShellExecute        = $false
        $psi.RedirectStandardInput  = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true
        $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $Script:IsoUserDir
        $psi.EnvironmentVariables['CLAUDE_MONITOR_MANAGED_SETTINGS'] = (Join-Path $Script:IsoPfDir 'managed-settings.json')
        $psi.EnvironmentVariables.Remove('CLAUDE_CODE_AUTO_COMPACT_WINDOW')

        $proc = [System.Diagnostics.Process]::Start($psi)
        $proc.StandardInput.WriteLine($json)
        $proc.StandardInput.Close()
        $proc.StandardOutput.ReadToEnd() | Out-Null
        $proc.WaitForExit(15000) | Out-Null

        # Read resulting state. Context thresholds are tracked per session, under
        # sessions.<session_id> ("_" when the payload has none): return that entry.
        if (Test-Path $Script:StateFile) {
            $st  = Get-Content $Script:StateFile -Raw | ConvertFrom-Json
            $sid = if ($SessionId) { $SessionId } else { "_" }
            if ($st.sessions) { return $st.sessions.$sid }
            return $st
        }
        return $null
    }

    # State and marker both carry over between tests
    function Reset-ThresholdFixture {
        foreach ($f in @($Script:StateFile, $Script:PendingMarker)) {
            if (Test-Path $f) { Remove-Item $f -Force }
        }
    }
}

AfterAll {
    if (Test-Path $Script:TmpBase) {
        Remove-Item $Script:TmpBase -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe "Threshold logic - first crossing from empty state" {

    BeforeEach { Reset-ThresholdFixture }

    It "pct=73 from empty state fires the 70 threshold" {
        $state = Invoke-MonitorWithState -Pct 73
        $state.firedPct | Should -Be 70
        $state.lastPct  | Should -Be 73
    }

    It "pct=87 from empty state fires 85 only (jump logic skips 70)" {
        $state = Invoke-MonitorWithState -Pct 87
        $state.firedPct | Should -Be 85
        (Get-Content $Script:PendingMarker -Raw | ConvertFrom-Json).threshold | Should -Be 85
    }

    It "pct=96 from empty state fires 95" {
        (Invoke-MonitorWithState -Pct 96).firedPct | Should -Be 95
    }
}

Describe "Threshold logic - no re-fire when already triggered" {

    BeforeEach { Reset-ThresholdFixture }

    It "pct=73 when 70 already fired fires nothing" {
        $state = Invoke-MonitorWithState -InitialState @{ firedPct = 70; lastPct = 72 } -Pct 73
        $state.firedPct | Should -Be 70
        $state.lastPct  | Should -Be 73
        $Script:PendingMarker | Should -Not -Exist
    }

    It "pct=87 when 85 already fired fires nothing" {
        $state = Invoke-MonitorWithState -InitialState @{ firedPct = 85; lastPct = 86 } -Pct 87
        $state.firedPct | Should -Be 85
        $Script:PendingMarker | Should -Not -Exist
    }
}

Describe "Threshold logic - partial state (70 fired, 85 not yet)" {

    BeforeEach { Reset-ThresholdFixture }

    It "pct=87 when only 70 has fired fires 85" {
        $state = Invoke-MonitorWithState -InitialState @{ firedPct = 70; lastPct = 72 } -Pct 87
        $state.firedPct | Should -Be 85
        $state.lastPct  | Should -Be 87
    }

    It "old state file (t70/t85/t95, no firedPct) fires once more and is rewritten" {
        $state = Invoke-MonitorWithState -InitialState @{ t70 = $true; t85 = $true; t95 = $false; lastPct = 86 } -Pct 87
        $state.firedPct | Should -Be 85
        $state.PSObject.Properties.Name | Should -Not -Contain 't70'
    }
}

Describe "Threshold logic - new session detection" {

    BeforeEach { Reset-ThresholdFixture }

    It "resets when lastPct > 20 and pct < 5 (new session)" {
        # Simulate end of previous session at 80%, new session starts at 3%
        $state = Invoke-MonitorWithState -InitialState @{ firedPct = 85; lastPct = 80 } -Pct 3
        $state.firedPct | Should -Be 0
        $state.lastPct  | Should -Be 3
    }

    It "after reset pct=73 fires 70 again" {
        Invoke-MonitorWithState -InitialState @{ firedPct = 85; lastPct = 80 } -Pct 3 | Out-Null
        $state = Invoke-MonitorWithState -KeepState -Pct 73
        $state.firedPct | Should -Be 70
        $Script:PendingMarker | Should -Exist
    }

    It "does not reset when lastPct <= 20 even if pct < 5" {
        # A drop from 15% to 3% is not a new session; a (hand-made) fired state survives it
        $state = Invoke-MonitorWithState -InitialState @{ firedPct = 70; lastPct = 15 } -Pct 3
        $state.firedPct | Should -Be 70
        $state.lastPct  | Should -Be 3
    }
}

Describe "Threshold logic - lastPct tracking" {

    BeforeEach { Reset-ThresholdFixture }

    It "updates lastPct in state file after each run" {
        $state = Invoke-MonitorWithState -Pct 55
        $state.lastPct | Should -Be 55
    }
}

Describe "Threshold logic - configurable thresholds" {

    BeforeEach { Reset-ThresholdFixture }

    It "<Name>: pct <Pct> -> firedPct <Expect>" -ForEach @(
        @{ Name = 'three custom, below all';     Thresholds = @(90, 95, 97);       Pct = 89; Expect = 0  }
        @{ Name = 'three custom, first';         Thresholds = @(90, 95, 97);       Pct = 91; Expect = 90 }
        @{ Name = 'three custom, jump to last';  Thresholds = @(90, 95, 97);       Pct = 98; Expect = 97 }
        @{ Name = 'single, below';               Thresholds = @(93);               Pct = 92; Expect = 0  }
        @{ Name = 'single, crossed';             Thresholds = @(93);               Pct = 94; Expect = 93 }
        @{ Name = 'bare number';                 Thresholds = 93;                  Pct = 94; Expect = 93 }
        @{ Name = 'unsorted list';               Thresholds = @(97, 90, 95);       Pct = 96; Expect = 95 }
        @{ Name = 'duplicates';                  Thresholds = @(90, 90, 95);       Pct = 91; Expect = 90 }
        @{ Name = 'four values drop the lowest'; Thresholds = @(50, 60, 70, 80);   Pct = 55; Expect = 0  }
        @{ Name = 'four values keep the top 3';  Thresholds = @(50, 60, 70, 80);   Pct = 65; Expect = 60 }
        @{ Name = 'invalid entries are dropped'; Thresholds = @(0, 150, 'x', 92);  Pct = 93; Expect = 92 }
        @{ Name = 'empty list means default';    Thresholds = @();                 Pct = 73; Expect = 70 }
        @{ Name = 'text means default';          Thresholds = 'abc';               Pct = 73; Expect = 70 }
        @{ Name = 'true is not a threshold';     Thresholds = $true;               Pct = 73; Expect = 70 }
    ) {
        $state = Invoke-MonitorWithState -Thresholds $Thresholds -Pct $Pct
        $state.firedPct | Should -Be $Expect
    }

    It "the marker carries the configured threshold and a matching trigger name" {
        Invoke-MonitorWithState -Thresholds @(90, 95, 97) -Pct 91 | Out-Null
        $m = Get-Content $Script:PendingMarker -Raw | ConvertFrom-Json
        $m.threshold | Should -Be 90
        $m.trigger   | Should -Be "threshold_90pct_used"
    }
}

Describe "Threshold logic - re-arm after compaction" {
    # A compaction (or raising /autocompact mid-session) drops pct sharply without
    # starting a new session; the next climb must be able to fire again.

    BeforeEach { Reset-ThresholdFixture }

    It "default thresholds: 96% -> 30% re-arms" {
        (Invoke-MonitorWithState -InitialState @{ firedPct = 95; lastPct = 96 } -Pct 30).firedPct | Should -Be 0
    }

    It "default thresholds: 96% -> 60% does not re-arm" {
        (Invoke-MonitorWithState -InitialState @{ firedPct = 95; lastPct = 96 } -Pct 60).firedPct | Should -Be 95
    }

    It "a drop that starts below the lowest threshold does not re-arm" {
        (Invoke-MonitorWithState -InitialState @{ firedPct = 70; lastPct = 69 } -Pct 30).firedPct | Should -Be 70
    }

    It "custom 90/95/97: 98% -> 75% does not re-arm" {
        (Invoke-MonitorWithState -Thresholds @(90, 95, 97) -InitialState @{ firedPct = 97; lastPct = 98 } -Pct 75).firedPct | Should -Be 97
    }

    It "custom 90/95/97: 98% -> 69% re-arms" {
        (Invoke-MonitorWithState -Thresholds @(90, 95, 97) -InitialState @{ firedPct = 97; lastPct = 98 } -Pct 69).firedPct | Should -Be 0
    }

    It "after the re-arm, crossing 70% again fires and leaves a marker" {
        Invoke-MonitorWithState -InitialState @{ firedPct = 95; lastPct = 96 } -Pct 30 | Out-Null
        (Invoke-MonitorWithState -KeepState -Pct 72).firedPct | Should -Be 70
        $Script:PendingMarker | Should -Exist
    }
}

Describe "Threshold logic - two sessions sharing one project" {
    # threshold-state.json is per project. Another session sitting at a low pct is not
    # a compaction of this one, and must not re-arm what this one already fired.

    BeforeEach { Reset-ThresholdFixture }

    It "another session's low pct does not re-arm, so alternating sessions do not re-fire" {
        (Invoke-MonitorWithState -SessionId 'session-a' -Pct 86).firedPct | Should -Be 85
        Remove-Item $Script:PendingMarker -Force

        (Invoke-MonitorWithState -KeepState -SessionId 'session-b' -Pct 10).firedPct | Should -Be 0
        (Invoke-MonitorWithState -KeepState -SessionId 'session-a' -Pct 86).firedPct | Should -Be 85
        $Script:PendingMarker | Should -Not -Exist
    }

    It "a second session opening at 0% does not make the first one fire again" {
        # With refreshInterval both sessions refresh every 10 s: if the fresh one reset
        # the shared state, the busy one would re-save CONTEXT.md on every tick.
        (Invoke-MonitorWithState -SessionId 'session-a' -Pct 75).firedPct | Should -Be 70
        Remove-Item $Script:PendingMarker -Force

        Invoke-MonitorWithState -KeepState -SessionId 'session-b' -Pct 0 | Out-Null
        (Invoke-MonitorWithState -KeepState -SessionId 'session-a' -Pct 75).firedPct | Should -Be 70
        $Script:PendingMarker | Should -Not -Exist
    }

    It "forgets sessions not seen for 30 days, keeps recent ones" {
        $now = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $seed = @{ sessions = @{
            'gone'   = @{ firedPct = 70; lastPct = 75; seenAt = $now - 40 * 86400 }
            'recent' = @{ firedPct = 85; lastPct = 86; seenAt = $now - 86400 }
        } }
        Invoke-MonitorWithState -InitialState $seed -SessionId 'session-a' -Pct 10 | Out-Null
        $names = (Get-Content $Script:StateFile -Raw | ConvertFrom-Json).sessions.PSObject.Properties.Name
        $names | Should -Contain 'recent'
        $names | Should -Contain 'session-a'
        $names | Should -Not -Contain 'gone'
    }

    It "the same session dropping after a compaction still re-arms" {
        Invoke-MonitorWithState -SessionId 'session-a' -Pct 96 | Out-Null
        (Invoke-MonitorWithState -KeepState -SessionId 'session-a' -Pct 30).firedPct | Should -Be 0
    }
}
