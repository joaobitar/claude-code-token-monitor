#Requires -Module Pester
<#
.SYNOPSIS
    Tests for the auto-compact window resolution in statusline-monitor.ps1.
.DESCRIPTION
    The bar's denominator is the point where Claude Code's auto-compaction runs:
    the auto-compact window (env var, then managed / project-local / project / user
    settings, per-model before top-level) minus autocompact_buffer_tokens.

    Each run is a child process whose CLAUDE_CONFIG_DIR and CLAUDE_MONITOR_MANAGED_SETTINGS
    point at temp paths (ProgramFiles cannot be redirected: Windows resets it), so the developer's real Claude Code settings never leak in.
#>

BeforeAll {
    . "$PSScriptRoot\helpers\New-TestPayload.ps1"

    $ProjectRoot = Split-Path $PSScriptRoot -Parent
    $RealScript  = Join-Path $ProjectRoot ".claude\hooks\statusline-monitor.ps1"

    # No save-context.ps1 next to the copy: nothing is ever spawned from these tests
    $Script:TmpBase   = Join-Path ([System.IO.Path]::GetTempPath()) "pester-autocompact-$(Get-Random)"
    $Script:TmpClaude = Join-Path $Script:TmpBase ".claude"
    $TmpHooks         = Join-Path $Script:TmpClaude "hooks"
    New-Item -ItemType Directory -Path $TmpHooks -Force | Out-Null
    $Script:ScriptPath = Join-Path $TmpHooks "statusline-monitor.ps1"
    Copy-Item -Path $RealScript -Destination $Script:ScriptPath

    $Script:UserDir = Join-Path $Script:TmpBase "user-claude"
    $Script:PfDir   = Join-Path $Script:TmpBase "pf"
    New-Item -ItemType Directory -Path $Script:UserDir, (Join-Path $Script:PfDir "ClaudeCode") -Force | Out-Null

    $Script:UserSettings    = Join-Path $Script:UserDir "settings.json"
    $Script:ProjectSettings = Join-Path $Script:TmpClaude "settings.json"
    $Script:ProjectLocal    = Join-Path $Script:TmpClaude "settings.local.json"
    $Script:ManagedSettings = Join-Path $Script:PfDir "ClaudeCode\managed-settings.json"
    $Script:CfgFile         = Join-Path $Script:TmpClaude "monitor-config.json"

    # No autocompact_buffer_tokens key: the tests prove the 33000 default
    $Script:DefaultCfg = @{
        show_repo = $true; show_branch = $true; show_context = $true; show_5h = $true
        show_reset = $true; show_week = $true; show_cost = $true; show_model = $true
        save_on_context_threshold = $false; save_on_5h_threshold = $false; save_on_weekly_threshold = $false
    }

    function Write-JsonFile([string]$Path, $Object) {
        if ($null -eq $Object) {
            if (Test-Path $Path) { Remove-Item $Path -Force }
            return
        }
        $Object | ConvertTo-Json -Depth 6 | Out-File $Path -Encoding UTF8 -Force
    }

    function Reset-AutocompactFixture {
        foreach ($f in @($Script:UserSettings, $Script:ProjectSettings, $Script:ProjectLocal, $Script:ManagedSettings,
                         (Join-Path $Script:TmpClaude "threshold-state.json"))) {
            if (Test-Path $f) { Remove-Item $f -Force }
        }
        Write-JsonFile $Script:CfgFile $Script:DefaultCfg
    }

    function Invoke-Monitor {
        param([hashtable]$Payload, [hashtable]$EnvVars = @{})

        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName               = "powershell.exe"
        $psi.Arguments              = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Script:ScriptPath`""
        $psi.UseShellExecute        = $false
        $psi.RedirectStandardInput  = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true
        $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $Script:UserDir
        $psi.EnvironmentVariables['CLAUDE_MONITOR_MANAGED_SETTINGS'] = $Script:ManagedSettings
        $psi.EnvironmentVariables.Remove('CLAUDE_CODE_AUTO_COMPACT_WINDOW')
        foreach ($k in $EnvVars.Keys) { $psi.EnvironmentVariables[$k] = [string]$EnvVars[$k] }

        $proc = [System.Diagnostics.Process]::Start($psi)
        $proc.StandardInput.WriteLine(($Payload | ConvertTo-Json -Depth 6))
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

Describe "statusline-monitor.ps1 - auto-compact window resolution" {

    BeforeEach { Reset-AutocompactFixture }

    It "<Name> -> /<Expect>" -ForEach @(
        @{ Name = 'auto on a 1M model';                               Expect = '367k' }
        @{ Name = 'per-model value written by /autocompact';          ModelId = 'claude-fable-5-2'; User = @{ modelSettings = @{ 'claude-fable-5-2' = @{ autoCompactWindow = 500000 } } }; Expect = '467k' }
        @{ Name = 'another model key is ignored';                     User = @{ modelSettings = @{ 'claude-fable-5-2' = @{ autoCompactWindow = 500000 } } }; Expect = '367k' }
        @{ Name = 'top-level value with k suffix';                    User = @{ autoCompactWindow = '600k' }; Expect = '567k' }
        @{ Name = 'bare 100-1000 means thousands';                    User = @{ autoCompactWindow = 500 }; Expect = '467k' }
        @{ Name = 'per-model auto beats top-level in same file';      User = @{ autoCompactWindow = 600000; modelSettings = @{ 'claude-opus-5-5' = @{ autoCompactWindow = 'auto' } } }; Expect = '367k' }
        @{ Name = '[1m] suffix falls back to the bare id';            ModelId = 'claude-opus-4-6[1m]'; User = @{ modelSettings = @{ 'claude-opus-4-6' = @{ autoCompactWindow = 500000 } } }; Expect = '467k' }
        @{ Name = 'no model.id still reads top-level';                ModelId = ''; User = @{ autoCompactWindow = 500000 }; Expect = '467k' }
        @{ Name = 'project-local beats user';                         ProjectLocal = @{ autoCompactWindow = 300000 }; User = @{ modelSettings = @{ 'claude-opus-5-5' = @{ autoCompactWindow = 500000 } } }; Expect = '267k' }
        @{ Name = 'project beats user';                               Project = @{ autoCompactWindow = 300000 }; User = @{ autoCompactWindow = 500000 }; Expect = '267k' }
        @{ Name = 'managed beats project-local';                      Managed = @{ autoCompactWindow = 250000 }; ProjectLocal = @{ autoCompactWindow = 300000 }; Expect = '217k' }
        @{ Name = 'env var beats managed';                            EnvVars = @{ CLAUDE_CODE_AUTO_COMPACT_WINDOW = '700k' }; Managed = @{ autoCompactWindow = 250000 }; Expect = '667k' }
        @{ Name = 'value above the model window is capped';           EnvVars = @{ CLAUDE_CODE_AUTO_COMPACT_WINDOW = '2M' }; Expect = '967k' }
        @{ Name = 'value below 100000 is ignored';                    EnvVars = @{ CLAUDE_CODE_AUTO_COMPACT_WINDOW = '50000' }; Expect = '367k' }
        @{ Name = 'non-numeric value is ignored';                     User = @{ autoCompactWindow = 'lots' }; Expect = '367k' }
        @{ Name = '200K model on auto';                               Budget = 200000; Expect = '167k' }
        @{ Name = 'autoCompactEnabled false: full window, no buffer'; User = @{ autoCompactEnabled = $false }; Expect = '1000k' }
    ) {
        $b = if ($Budget) { $Budget } else { 1000000 }
        $m = if ($null -ne $ModelId) { $ModelId } else { 'claude-opus-5-5' }
        $e = if ($EnvVars) { $EnvVars } else { @{} }

        Write-JsonFile $Script:UserSettings    $User
        Write-JsonFile $Script:ProjectSettings $Project
        Write-JsonFile $Script:ProjectLocal    $ProjectLocal
        Write-JsonFile $Script:ManagedSettings $Managed

        $out = Invoke-Monitor -Payload (New-TestPayload -BudgetTokens $b -ModelId $m -InputTokens 10000) -EnvVars $e
        $out | Should -Match "\(10k/$Expect\)"
    }
}

Describe "statusline-monitor.ps1 - percentage against the trigger" {

    BeforeEach { Reset-AutocompactFixture }

    It "default buffer: 183000 of 367000 is 50%" {
        $out = Invoke-Monitor -Payload (New-TestPayload -BudgetTokens 1000000 -ModelId 'claude-opus-5-5' -InputTokens 183000)
        $out | Should -Match ' 50% '
        $out | Should -Match '\(183k/367k\)'
    }

    It "autocompact_buffer_tokens=0 puts 100% at the window itself" {
        $cfg = $Script:DefaultCfg.Clone(); $cfg.autocompact_buffer_tokens = 0
        Write-JsonFile $Script:CfgFile $cfg
        $out = Invoke-Monitor -Payload (New-TestPayload -BudgetTokens 1000000 -ModelId 'claude-opus-5-5' -InputTokens 10000)
        $out | Should -Match '\(10k/400k\)'
    }

    It "takes used_percentage as given, never rescaled" {
        # Since Claude Code 2.1.336 used_percentage is already relative to the auto-compact
        # window; multiplying it by context_window_size would show 137% here.
        $out = Invoke-Monitor -Payload (New-TestPayload -BudgetTokens 1000000 -ModelId 'claude-opus-5-5' -InputTokens 0 -UsedPercentage 50)
        $out | Should -Match ' 50% '
    }

    It "prefers current_usage over used_percentage" {
        # input + cache_creation + cache_read = 183000 -> 50%; used_percentage 99 would give 270%
        $usage = @{ input_tokens = 1000; cache_creation_input_tokens = 2000; cache_read_input_tokens = 180000; output_tokens = 500 }
        $out = Invoke-Monitor -Payload (New-TestPayload -BudgetTokens 1000000 -ModelId 'claude-opus-5-5' -InputTokens 0 -UsedPercentage 99 -CurrentUsage $usage)
        $out | Should -Match ' 50% '
        $out | Should -Not -Match '27\d%'
    }

    It "usage past the trigger shows >100% without crashing" {
        # 200K model on auto -> trigger 167000; 180000 / 167000 -> ceil(107.8) = 108
        $out = Invoke-Monitor -Payload (New-TestPayload -BudgetTokens 200000 -ModelId 'claude-sonnet-4-6' -InputTokens 180000)
        $out | Should -Match ' 108% '
    }

    It "malformed user settings.json does not break the bar" {
        '{ not json' | Out-File $Script:UserSettings -Encoding UTF8 -Force
        $out = Invoke-Monitor -Payload (New-TestPayload -BudgetTokens 1000000 -ModelId 'claude-opus-5-5' -InputTokens 10000)
        $out | Should -Match '\(10k/367k\)'
    }
}
