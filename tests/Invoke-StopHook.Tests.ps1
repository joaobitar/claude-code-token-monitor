#Requires -Module Pester
<#
.SYNOPSIS
    Tests for .claude/hooks/stop-hook.ps1
.DESCRIPTION
    The Stop hook is the only hook whose stdout Claude Code feeds back to the model,
    so it is what turns the marker files dropped by statusline-monitor.ps1 into a
    decision:block. These tests drive it through a temp .claude/hooks/ directory so
    $PSScriptRoot resolves there and the real project's markers are never touched.
#>

BeforeAll {
    $ProjectRoot = Split-Path $PSScriptRoot -Parent
    $RealScript  = Join-Path $ProjectRoot ".claude\hooks\stop-hook.ps1"

    $Script:TmpBase   = Join-Path ([System.IO.Path]::GetTempPath()) "pester-stophook-$(Get-Random)"
    $Script:TmpClaude = Join-Path $Script:TmpBase ".claude"
    $TmpHooks         = Join-Path $Script:TmpClaude "hooks"
    New-Item -ItemType Directory -Path $TmpHooks -Force | Out-Null

    $Script:ScriptPath = Join-Path $TmpHooks "stop-hook.ps1"
    Copy-Item -Path $RealScript -Destination $Script:ScriptPath

    $Script:CtxMarker   = Join-Path $Script:TmpClaude "pending-context-save.json"
    $Script:AlertMarker = Join-Path $Script:TmpClaude "pending-5h-alert.json"
    $Script:WeekMarker  = Join-Path $Script:TmpClaude "pending-weekly-alert.json"

    function Invoke-StopHook {
        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName               = "powershell.exe"
        $psi.Arguments              = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Script:ScriptPath`""
        $psi.UseShellExecute        = $false
        $psi.RedirectStandardInput  = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        $proc.StandardInput.WriteLine("{}")
        $proc.StandardInput.Close()
        $stdout = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit(15000) | Out-Null
        return $stdout.Trim()
    }

    function New-CtxMarker {
        param([int]$Pct = 86, [int]$Threshold = 85, [string]$Trigger = "threshold_85pct_used")
        [ordered]@{
            pct = $Pct; threshold = $Threshold; trigger = $Trigger
            createdAt = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        } | ConvertTo-Json | Out-File $Script:CtxMarker -Encoding UTF8 -Force
    }

    function New-AlertMarker {
        [ordered]@{ pct5h = 97; threshold = 96; resetsAt = 0; resetStr = "14:30" } |
            ConvertTo-Json | Out-File $Script:AlertMarker -Encoding UTF8 -Force
    }

    function New-WeekMarker {
        [ordered]@{ pctWeek = 97; threshold = 96; resetsAt = 0; resetStr = "02/10 14:30" } |
            ConvertTo-Json | Out-File $Script:WeekMarker -Encoding UTF8 -Force
    }

    # Pester 5 rejects a BeforeEach in the root container, so each Describe calls this
    function Reset-Markers {
        foreach ($f in @($Script:CtxMarker, $Script:AlertMarker, $Script:WeekMarker)) {
            if (Test-Path $f) { Remove-Item $f -Force }
        }
    }
}

AfterAll {
    if ($Script:TmpBase -and (Test-Path $Script:TmpBase)) {
        Remove-Item $Script:TmpBase -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe "stop-hook.ps1 - no markers" {
    BeforeEach { Reset-Markers }

    It "stays silent so Claude can end the turn normally" {
        Invoke-StopHook | Should -BeNullOrEmpty
    }
}

Describe "stop-hook.ps1 - pending context save" {
    BeforeEach { Reset-Markers }

    It "emits decision:block so Claude cannot end the turn without writing CONTEXT.md" {
        New-CtxMarker
        $out = Invoke-StopHook | ConvertFrom-Json
        $out.decision | Should -Be "block"
    }

    It "tells Claude to write CONTEXT.md with the real state, not placeholders" {
        New-CtxMarker
        $out = Invoke-StopHook | ConvertFrom-Json
        $out.reason | Should -Match 'CONTEXT\.md'
        $out.reason | Should -Match 'placeholder'
    }

    It "names every prose section the script cannot fill on its own" {
        New-CtxMarker
        $reason = (Invoke-StopHook | ConvertFrom-Json).reason
        foreach ($s in @('Current Status','In Progress','Technical Decisions','Relevant Files','Next Steps','Known Issues')) {
            $reason | Should -Match ([regex]::Escape($s))
        }
    }

    It "reports the percentage and threshold from the marker" {
        New-CtxMarker -Pct 96 -Threshold 95 -Trigger "threshold_95pct_used"
        $reason = (Invoke-StopHook | ConvertFrom-Json).reason
        $reason | Should -Match '96%'
        $reason | Should -Match 'threshold 95%'
    }

    It "consumes the marker so the next turn is not blocked again" {
        New-CtxMarker
        Invoke-StopHook | Out-Null
        $Script:CtxMarker | Should -Not -Exist
        Invoke-StopHook | Should -BeNullOrEmpty
    }
}

Describe "stop-hook.ps1 - pending 5h alert" {
    BeforeEach { Reset-Markers }

    It "emits decision:block with the reset time" {
        New-AlertMarker
        $out = Invoke-StopHook | ConvertFrom-Json
        $out.decision | Should -Be "block"
        $out.reason   | Should -Match '14:30'
    }

    It "asks Claude to update CONTEXT.md instead of claiming it was already saved" {
        # The old wording said "O CONTEXT.md ja foi salvo automaticamente", which was
        # false: the script-generated file had empty prose sections.
        New-AlertMarker
        $reason = (Invoke-StopHook | ConvertFrom-Json).reason
        $reason | Should -Match 'CONTEXT\.md'
        $reason | Should -Not -Match 'ja foi salvo'
    }

    It "consumes the marker" {
        New-AlertMarker
        Invoke-StopHook | Out-Null
        $Script:AlertMarker | Should -Not -Exist
    }
}

Describe "stop-hook.ps1 - pending weekly alert" {
    BeforeEach { Reset-Markers }

    It "emits decision:block naming the weekly window and its reset date" {
        New-WeekMarker
        $out = Invoke-StopHook | ConvertFrom-Json
        $out.decision | Should -Be "block"
        $out.reason   | Should -Match 'semanal'
        $out.reason   | Should -Match '97%'
        $out.reason   | Should -Match '02/10 14:30'
    }

    It "asks Claude to update CONTEXT.md" {
        New-WeekMarker
        (Invoke-StopHook | ConvertFrom-Json).reason | Should -Match 'CONTEXT\.md'
    }

    It "does not ask about scheduling a restart (the reset is days away)" {
        New-WeekMarker
        (Invoke-StopHook | ConvertFrom-Json).reason | Should -Not -Match 'reinicio'
    }

    It "consumes the marker" {
        New-WeekMarker
        Invoke-StopHook | Out-Null
        $Script:WeekMarker | Should -Not -Exist
    }
}

Describe "stop-hook.ps1 - both markers at once" {
    BeforeEach { Reset-Markers }

    It "combines both reasons into a single block" {
        New-CtxMarker -Pct 96 -Threshold 95 -Trigger "threshold_95pct_used"
        New-AlertMarker
        $out = Invoke-StopHook | ConvertFrom-Json
        $out.decision | Should -Be "block"
        $out.reason   | Should -Match 'janela de contexto'
        $out.reason   | Should -Match '5 horas'
    }

    It "consumes both markers" {
        New-CtxMarker
        New-AlertMarker
        Invoke-StopHook | Out-Null
        $Script:CtxMarker   | Should -Not -Exist
        $Script:AlertMarker | Should -Not -Exist
    }

    It "combines all three reasons when the weekly marker is present too" {
        New-CtxMarker
        New-AlertMarker
        New-WeekMarker
        $out = Invoke-StopHook | ConvertFrom-Json
        $out.reason | Should -Match 'janela de contexto'
        $out.reason | Should -Match '5 horas'
        $out.reason | Should -Match 'semanal'
        $Script:WeekMarker | Should -Not -Exist
    }
}

Describe "stop-hook.ps1 - robustness" {
    BeforeEach { Reset-Markers }

    It "does not block on a corrupt marker, and clears it" {
        "{ not json at all !!!" | Out-File $Script:CtxMarker -Encoding UTF8 -Force
        Invoke-StopHook | Should -BeNullOrEmpty
        $Script:CtxMarker | Should -Not -Exist
    }
}
