#Requires -Module Pester
<#
.SYNOPSIS
    Tests for install-v3.ps1
.DESCRIPTION
    Runs the installer inside a temporary directory to verify it creates all
    expected files without touching the real project.
#>

BeforeAll {
    $ProjectRoot      = Split-Path $PSScriptRoot -Parent
    $Script:Installer = Join-Path $ProjectRoot "install-v3.ps1"

    # Helper: run the installer in a target directory and return exit code
    function Invoke-Installer {
        param([string]$TargetDir, [string]$ExtraArgs = "")

        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName               = "powershell.exe"
        $psi.Arguments              = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Script:Installer`" $ExtraArgs"
        $psi.WorkingDirectory       = $TargetDir
        $psi.UseShellExecute        = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        $proc.StandardOutput.ReadToEnd() | Out-Null
        $proc.WaitForExit(30000) | Out-Null
        return $proc.ExitCode
    }

    # Create a fresh temp directory for a clean install
    $Script:TmpClean = Join-Path ([System.IO.Path]::GetTempPath()) "pester-installer-clean-$(Get-Random)"
    New-Item -ItemType Directory -Path $Script:TmpClean -Force | Out-Null

    # Create a .gitignore so the installer can update it
    "# existing" | Out-File (Join-Path $Script:TmpClean ".gitignore") -Encoding UTF8

    # Run the installer once for the main test suite
    Invoke-Installer -TargetDir $Script:TmpClean | Out-Null
}

AfterAll {
    foreach ($dir in @($Script:TmpClean, $Script:TmpReinstall, $Script:TmpNoHooks, $Script:TmpDowngrade)) {
        if ($dir -and (Test-Path $dir)) {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe "install-v3.ps1 - settings.json" {

    It "creates .claude/settings.json" {
        Join-Path $Script:TmpClean ".claude\settings.json" | Should -Exist
    }

    It "settings.json contains statusLine key" {
        $s = Get-Content (Join-Path $Script:TmpClean ".claude\settings.json") -Raw | ConvertFrom-Json
        $s.statusLine | Should -Not -BeNullOrEmpty
    }

    It "settings.json contains hooks key" {
        $s = Get-Content (Join-Path $Script:TmpClean ".claude\settings.json") -Raw | ConvertFrom-Json
        $s.hooks | Should -Not -BeNullOrEmpty
    }

    It "settings.json statusLine has type=command" {
        $s = Get-Content (Join-Path $Script:TmpClean ".claude\settings.json") -Raw | ConvertFrom-Json
        $s.statusLine.type | Should -Be "command"
    }

    It "settings.json statusLine refreshes every 10 seconds" {
        # Without a timer the bar goes quiet while the main session waits on subagents,
        # which is exactly when the subagent models are worth showing.
        $s = Get-Content (Join-Path $Script:TmpClean ".claude\settings.json") -Raw | ConvertFrom-Json
        $s.statusLine.refreshInterval | Should -Be 10
    }
}

Describe "install-v3.ps1 - hook files" {

    It "creates statusline-monitor.ps1" {
        Join-Path $Script:TmpClean ".claude\hooks\statusline-monitor.ps1" | Should -Exist
    }

    It "creates save-context.ps1" {
        Join-Path $Script:TmpClean ".claude\hooks\save-context.ps1" | Should -Exist
    }

    It "creates pre-compact.ps1" {
        Join-Path $Script:TmpClean ".claude\hooks\pre-compact.ps1" | Should -Exist
    }

    It "creates stop-hook.ps1" {
        Join-Path $Script:TmpClean ".claude\hooks\stop-hook.ps1" | Should -Exist
    }
}

Describe "install-v3.ps1 - slash command" {

    It "creates .claude/commands/save-context.md" {
        Join-Path $Script:TmpClean ".claude\commands\save-context.md" | Should -Exist
    }

    It "writes accented text without mojibake" {
        # install-v3.ps1 must keep its UTF-8 BOM: without it PowerShell 5.1 reads the
        # script as ANSI and double-encodes the here-string, turning "obrigatórios"
        # into "obrigatÃ³rios" in the generated file.
        # Accented chars are built from code points on purpose: this test file has no
        # BOM either, so a literal "ó" here would be misread and the test would assert
        # on mojibake instead of catching it.
        $oAcute   = [char]0xF3                        # ó
        $mojibake = "obrigat" + [char]0xC3 + [char]0xB3 + "rios"   # obrigatÃ³rios
        $cmd = Get-Content (Join-Path $Script:TmpClean ".claude\commands\save-context.md") -Raw -Encoding UTF8
        $cmd | Should -Match "Passos obrigat${oAcute}rios"
        # Contains(), not -Match: the latter is case-insensitive, so "Ã" would match
        # the legitimate "ã" in "não" and fail on a perfectly good file.
        $cmd.Contains($mojibake) | Should -BeFalse
    }
}

Describe "install-v3.ps1 - .gitignore" {

    It ".gitignore contains threshold-state.json entry" {
        $content = Get-Content (Join-Path $Script:TmpClean ".gitignore") -Raw
        $content | Should -Match 'threshold-state\.json'
    }

    It ".gitignore contains context-saves.log entry" {
        $content = Get-Content (Join-Path $Script:TmpClean ".gitignore") -Raw
        $content | Should -Match 'context-saves\.log'
    }

    It ".gitignore contains the weekly alert marker" {
        $content = Get-Content (Join-Path $Script:TmpClean ".gitignore") -Raw
        $content | Should -Match 'pending-weekly-alert\.json'
    }
}

Describe "install-v3.ps1 - monitor-config.json" {

    BeforeAll {
        $Script:CleanCfg = Get-Content (Join-Path $Script:TmpClean ".claude\monitor-config.json") -Raw | ConvertFrom-Json
    }

    It "enables the context-threshold save by default" {
        $Script:CleanCfg.save_on_context_threshold | Should -BeTrue
    }

    It "enables the weekly alert by default at 96%" {
        $Script:CleanCfg.save_on_weekly_threshold        | Should -BeTrue
        $Script:CleanCfg.rate_limit_weekly_threshold_pct | Should -Be 96
    }

    It "defaults autocompact_buffer_tokens to 33000" {
        $Script:CleanCfg.autocompact_buffer_tokens | Should -Be 33000
    }

    It "defaults context_thresholds_pct to 70, 85, 95" {
        @($Script:CleanCfg.context_thresholds_pct) | Should -Be @(70, 85, 95)
    }
}

Describe "install-v3.ps1 - generated hooks match the repo hooks" {
    # The installer is the source of truth and .claude/hooks/ is what runs here; the
    # two drift silently unless something compares them.

    It "<File> is identical" -ForEach @(
        @{ File = "hooks\statusline-monitor.ps1" }
        @{ File = "hooks\save-context.ps1" }
        @{ File = "hooks\pre-compact.ps1" }
        @{ File = "hooks\stop-hook.ps1" }
        @{ File = "hooks\post-worktree-sync.ps1" }
        @{ File = "commands\save-context.md" }
    ) {
        $gen  = Get-Content (Join-Path $Script:TmpClean ".claude\$File") -Raw -Encoding UTF8
        $repo = Get-Content (Join-Path $ProjectRoot ".claude\$File") -Raw -Encoding UTF8
        ($gen -replace "`r`n", "`n").Trim() | Should -Be (($repo -replace "`r`n", "`n").Trim())
    }
}

Describe "install-v3.ps1 - monitor-only install (-NoHooks)" {
    # Status bar only: no CONTEXT.md machinery, so nothing that would spawn a
    # save-context.ps1 that does not exist.

    BeforeAll {
        $Script:TmpNoHooks = Join-Path ([System.IO.Path]::GetTempPath()) "pester-installer-nohooks-$(Get-Random)"
        New-Item -ItemType Directory -Path $Script:TmpNoHooks -Force | Out-Null
        "# existing" | Out-File (Join-Path $Script:TmpNoHooks ".gitignore") -Encoding UTF8
        Invoke-Installer -TargetDir $Script:TmpNoHooks -ExtraArgs "-NoHooks" | Out-Null
    }

    It "still installs statusline-monitor.ps1" {
        Join-Path $Script:TmpNoHooks ".claude\hooks\statusline-monitor.ps1" | Should -Exist
    }

    It "does not install the context hooks" {
        foreach ($h in @("save-context.ps1", "pre-compact.ps1", "stop-hook.ps1")) {
            Join-Path $Script:TmpNoHooks ".claude\hooks\$h" | Should -Not -Exist
        }
    }

    It "keeps post-worktree-sync.ps1 (it carries the status bar into worktrees)" {
        Join-Path $Script:TmpNoHooks ".claude\hooks\post-worktree-sync.ps1" | Should -Exist
    }

    It "does not install the /save-context slash command" {
        Join-Path $Script:TmpNoHooks ".claude\commands\save-context.md" | Should -Not -Exist
    }

    It "writes settings.json with statusLine and only the worktree-sync hook" {
        $s = Get-Content (Join-Path $Script:TmpNoHooks ".claude\settings.json") -Raw | ConvertFrom-Json
        $s.statusLine.type | Should -Be "command"
        $s.statusLine.refreshInterval | Should -Be 10
        @($s.hooks.PSObject.Properties.Name) | Should -Be @("PostToolUse")
        ($s | ConvertTo-Json -Depth 10) | Should -Match 'post-worktree-sync\.ps1'
        ($s | ConvertTo-Json -Depth 10) | Should -Not -Match 'stop-hook\.ps1'
    }

    It "turns every save_on_* flag off in monitor-config.json" {
        $c = Get-Content (Join-Path $Script:TmpNoHooks ".claude\monitor-config.json") -Raw | ConvertFrom-Json
        $c.save_on_context_threshold | Should -BeFalse
        $c.save_on_5h_threshold      | Should -BeFalse
        $c.save_on_weekly_threshold  | Should -BeFalse
    }

    It "keeps the display flags on" {
        $c = Get-Content (Join-Path $Script:TmpNoHooks ".claude\monitor-config.json") -Raw | ConvertFrom-Json
        $c.show_context | Should -BeTrue
        $c.show_week    | Should -BeTrue
    }

    It "does not add the marker files to .gitignore" {
        $content = Get-Content (Join-Path $Script:TmpNoHooks ".gitignore") -Raw
        $content | Should -Match 'threshold-state\.json'
        $content | Should -Not -Match 'pending-'
        $content | Should -Not -Match 'context-saves\.log'
    }
}

Describe "install-v3.ps1 - switching a full install to monitor-only" {

    BeforeAll {
        $Script:TmpDowngrade = Join-Path ([System.IO.Path]::GetTempPath()) "pester-installer-downgrade-$(Get-Random)"
        New-Item -ItemType Directory -Path $Script:TmpDowngrade -Force | Out-Null
        Invoke-Installer -TargetDir $Script:TmpDowngrade | Out-Null

        # A hook that is not ours must survive the switch
        $settingsPath = Join-Path $Script:TmpDowngrade ".claude\settings.json"
        $s = Get-Content $settingsPath -Raw | ConvertFrom-Json
        $foreign = [ordered]@{ hooks = @([ordered]@{ type = "command"; command = "echo third-party" }) }
        $s.hooks.Stop = @($s.hooks.Stop) + @($foreign)
        $s | ConvertTo-Json -Depth 10 | Out-File $settingsPath -Encoding UTF8

        # And a user display preference must survive too
        $cfgPath = Join-Path $Script:TmpDowngrade ".claude\monitor-config.json"
        $c = Get-Content $cfgPath -Raw | ConvertFrom-Json
        $c.show_cost = $false
        $c | Add-Member -NotePropertyName autocompact_buffer_tokens -NotePropertyValue 20000 -Force
        $c | Add-Member -NotePropertyName context_thresholds_pct -NotePropertyValue @(93) -Force
        $c | ConvertTo-Json | Out-File $cfgPath -Encoding UTF8

        Invoke-Installer -TargetDir $Script:TmpDowngrade -ExtraArgs "-NoHooks" | Out-Null
        $Script:DownSettings = Get-Content $settingsPath -Raw | ConvertFrom-Json
        $Script:DownCfg      = Get-Content $cfgPath -Raw | ConvertFrom-Json
    }

    It "removes the context hook files" {
        foreach ($h in @("save-context.ps1", "pre-compact.ps1", "stop-hook.ps1")) {
            Join-Path $Script:TmpDowngrade ".claude\hooks\$h" | Should -Not -Exist
        }
        Join-Path $Script:TmpDowngrade ".claude\commands\save-context.md" | Should -Not -Exist
        Join-Path $Script:TmpDowngrade ".claude\hooks\post-worktree-sync.ps1" | Should -Exist
    }

    It "drops our context hook entries from settings.json but keeps the worktree sync" {
        ($Script:DownSettings.hooks.PSObject.Properties.Name) | Should -Not -Contain "PreCompact"
        ($Script:DownSettings.hooks.PSObject.Properties.Name) | Should -Contain "PostToolUse"
        $json = $Script:DownSettings | ConvertTo-Json -Depth 10
        $json | Should -Not -Match 'stop-hook\.ps1'
        $json | Should -Not -Match 'pre-compact\.ps1'
        $json | Should -Match 'post-worktree-sync\.ps1'
    }

    It "keeps third-party hook entries" {
        ($Script:DownSettings | ConvertTo-Json -Depth 10) | Should -Match 'third-party'
    }

    It "turns save_on_* off but keeps the user's display choices" {
        $Script:DownCfg.save_on_context_threshold | Should -BeFalse
        $Script:DownCfg.save_on_5h_threshold      | Should -BeFalse
        $Script:DownCfg.save_on_weekly_threshold  | Should -BeFalse
        $Script:DownCfg.show_cost                 | Should -BeFalse
        $Script:DownCfg.autocompact_buffer_tokens | Should -Be 20000
        @($Script:DownCfg.context_thresholds_pct) | Should -Be @(93)
    }

    It "a later full install turns save_on_* back on" {
        Invoke-Installer -TargetDir $Script:TmpDowngrade | Out-Null
        $c = Get-Content (Join-Path $Script:TmpDowngrade ".claude\monitor-config.json") -Raw | ConvertFrom-Json
        $c.save_on_context_threshold | Should -BeTrue
        $c.save_on_5h_threshold      | Should -BeTrue
        $c.save_on_weekly_threshold  | Should -BeTrue
        $c.show_cost                 | Should -BeFalse
        $c.autocompact_buffer_tokens | Should -Be 20000
        @($c.context_thresholds_pct) | Should -Be @(93)
        Join-Path $Script:TmpDowngrade ".claude\hooks\stop-hook.ps1" | Should -Exist
    }
}

Describe "install-v3.ps1 - reinstall behaviour" {

    BeforeAll {
        # Set up a fresh temp dir for reinstall tests
        $Script:TmpReinstall = Join-Path ([System.IO.Path]::GetTempPath()) "pester-installer-reinstall-$(Get-Random)"
        New-Item -ItemType Directory -Path $Script:TmpReinstall -Force | Out-Null
        New-Item -ItemType Directory -Path "$Script:TmpReinstall\.claude" -Force | Out-Null

        # Seed a threshold-state.json to verify it gets removed
        @{ t70 = $true; t85 = $true; t95 = $false; lastPct = 80 } | ConvertTo-Json |
            Out-File (Join-Path $Script:TmpReinstall ".claude\threshold-state.json") -Encoding UTF8

        # Seed settings.json with an extra key that should be preserved after merge
        @{ customKey = "keepMe"; otherSetting = 42 } | ConvertTo-Json |
            Out-File (Join-Path $Script:TmpReinstall ".claude\settings.json") -Encoding UTF8

        # Run the installer
        Invoke-Installer -TargetDir $Script:TmpReinstall | Out-Null
    }

    It "removes threshold-state.json on reinstall" {
        Join-Path $Script:TmpReinstall ".claude\threshold-state.json" | Should -Not -Exist
    }

    It "settings.json still has statusLine after reinstall merge" {
        $s = Get-Content (Join-Path $Script:TmpReinstall ".claude\settings.json") -Raw | ConvertFrom-Json
        $s.statusLine | Should -Not -BeNullOrEmpty
        $s.statusLine.refreshInterval | Should -Be 10
    }

    It "settings.json still has hooks after reinstall merge" {
        $s = Get-Content (Join-Path $Script:TmpReinstall ".claude\settings.json") -Raw | ConvertFrom-Json
        $s.hooks | Should -Not -BeNullOrEmpty
    }

    It "settings.json preserves pre-existing extra keys after merge" {
        $s = Get-Content (Join-Path $Script:TmpReinstall ".claude\settings.json") -Raw | ConvertFrom-Json
        $s.customKey | Should -Be "keepMe"
    }
}
