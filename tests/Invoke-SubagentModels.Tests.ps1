#Requires -Module Pester
<#
.SYNOPSIS
    Tests for the subagent models shown in the status bar's model segment.
.DESCRIPTION
    The statusLine payload only describes the main session. Each subagent of a session
    writes <transcript minus .jsonl>\subagents\agent-<id>.meta.json (model, and
    finished=true once done) next to its own transcript agent-<id>.jsonl. The hook
    appends the models of the subagents that are still running.

    Each run is a child process on a copy of the hook in a temp .claude/hooks/, with
    the transcript path pointing at a temp directory of fabricated meta files.
#>

BeforeAll {
    . "$PSScriptRoot\helpers\New-TestPayload.ps1"

    $ProjectRoot = Split-Path $PSScriptRoot -Parent
    $RealScript  = Join-Path $ProjectRoot ".claude\hooks\statusline-monitor.ps1"

    # No save-context.ps1 next to the copy: nothing is ever spawned from these tests
    $Script:TmpBase   = Join-Path ([System.IO.Path]::GetTempPath()) "pester-subagents-$(Get-Random)"
    $Script:TmpClaude = Join-Path $Script:TmpBase ".claude"
    $TmpHooks         = Join-Path $Script:TmpClaude "hooks"
    New-Item -ItemType Directory -Path $TmpHooks -Force | Out-Null
    $Script:ScriptPath = Join-Path $TmpHooks "statusline-monitor.ps1"
    Copy-Item -Path $RealScript -Destination $Script:ScriptPath

    $Script:CfgFile    = Join-Path $Script:TmpClaude "monitor-config.json"
    $Script:Transcript = Join-Path $Script:TmpBase "proj\sess.jsonl"
    $Script:SubDir     = Join-Path $Script:TmpBase "proj\sess\subagents"
    $Script:IsoUserDir = Join-Path $Script:TmpBase "user-claude"
    New-Item -ItemType Directory -Path $Script:IsoUserDir -Force | Out-Null

    function Write-Cfg([bool]$ShowModel = $true) {
        @{
            show_repo = $true; show_branch = $true; show_context = $true; show_5h = $true
            show_reset = $true; show_week = $true; show_cost = $true; show_model = $ShowModel
            save_on_context_threshold = $false; save_on_5h_threshold = $false; save_on_weekly_threshold = $false
            autocompact_buffer_tokens = 0
        } | ConvertTo-Json | Out-File $Script:CfgFile -Encoding UTF8 -Force
    }

    function Reset-SubagentFixture {
        if (Test-Path $Script:SubDir) { Remove-Item $Script:SubDir -Recurse -Force }
        New-Item -ItemType Directory -Path $Script:SubDir -Force | Out-Null
        $state = Join-Path $Script:TmpClaude "threshold-state.json"
        if (Test-Path $state) { Remove-Item $state -Force }
        Write-Cfg
    }

    function New-Subagent {
        param(
            [string]$Id,
            [object]$Model,
            [switch]$Finished,
            [int]$AgeMinutes = 0,
            [switch]$NoTranscript,
            [string]$RawMeta
        )
        $metaPath = Join-Path $Script:SubDir "agent-$Id.meta.json"
        if ($PSBoundParameters.ContainsKey('RawMeta')) {
            $RawMeta | Out-File $metaPath -Encoding UTF8 -Force
        } else {
            $meta = @{ agentType = "general-purpose" }
            if ($PSBoundParameters.ContainsKey('Model')) { $meta.model = $Model }
            if ($Finished) { $meta.finished = $true }
            $meta | ConvertTo-Json | Out-File $metaPath -Encoding UTF8 -Force
        }
        $files = @($metaPath)
        if (-not $NoTranscript) {
            $jsonl = Join-Path $Script:SubDir "agent-$Id.jsonl"
            '{}' | Out-File $jsonl -Encoding UTF8 -Force
            $files += $jsonl
        }
        $when = (Get-Date).AddMinutes(-$AgeMinutes)
        foreach ($f in $files) { (Get-Item $f).LastWriteTime = $when }
    }

    function Invoke-Bar {
        param([switch]$NoTranscriptPath)

        $tp = if ($NoTranscriptPath) { "" } else { $Script:Transcript }
        $payload = New-TestPayload -ModelName "Fable 5.2" -BudgetTokens 200000 -InputTokens 10000 -TranscriptPath $tp

        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName               = "powershell.exe"
        $psi.Arguments              = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Script:ScriptPath`""
        $psi.UseShellExecute        = $false
        $psi.RedirectStandardInput  = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true
        $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $Script:IsoUserDir
        $psi.EnvironmentVariables['CLAUDE_MONITOR_MANAGED_SETTINGS'] = (Join-Path $Script:IsoUserDir 'managed-settings.json')
        $psi.EnvironmentVariables.Remove('CLAUDE_CODE_AUTO_COMPACT_WINDOW')

        $proc = [System.Diagnostics.Process]::Start($psi)
        $proc.StandardInput.WriteLine(($payload | ConvertTo-Json -Depth 6))
        $proc.StandardInput.Close()
        $stdout = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit(15000) | Out-Null

        return ($stdout -replace '\x1b\[[0-9;]*[mK]', '').Trim()
    }
}

AfterAll {
    if ($Script:TmpBase -and (Test-Path $Script:TmpBase)) {
        Remove-Item $Script:TmpBase -Recurse -Force -ErrorAction SilentlyContinue
    }
}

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

    It "a long-running subagent (meta 20 minutes old, transcript still being written) is shown" {
        # The meta is written once, at the start: after 15 minutes only the transcript's
        # timestamp says the subagent is alive.
        New-Subagent -Id a1 -Model 'claude-haiku-5-5' -AgeMinutes 20
        (Get-Item (Join-Path $Script:SubDir "agent-a1.jsonl")).LastWriteTime = Get-Date
        Invoke-Bar | Should -Match '\| Fable 5\.2 \+ Haiku 5\.5$'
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
        Write-Cfg -ShowModel $false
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
