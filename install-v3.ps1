# Claude Code Token Monitor - Install v3
# - Budget: 200k tokens
# - Thresholds: 70%, 85%, 95% of the auto-compact trigger by default, configurable (saves CONTEXT.md at each)
# - Status line: tokens used, 5h window stats, weekly stats
# - Installs /save-context slash command locally
# - Pre-compact hook saves before compaction

param(
    # Skip the CLAUDE.md pointer prompt (unattended installs and the test suite)
    [switch]$NoClaudeMdPrompt,
    # Monitor-only install: status bar without the CONTEXT.md hooks (skips the prompt)
    [switch]$NoHooks
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$root      = (Get-Location).Path
$claudeDir = Join-Path $root ".claude"
$hooksDir  = Join-Path $claudeDir "hooks"
$cmdsDir   = Join-Path $claudeDir "commands"
$settings  = Join-Path $claudeDir "settings.json"

Write-Host ""
Write-Host "Claude Code Token Monitor v3" -ForegroundColor Cyan
Write-Host "============================" -ForegroundColor Cyan
Write-Host "Project: $root"
Write-Host ""

# -----------------------------------------------------------------------
# STEP 0: Install mode - full (status bar + CONTEXT.md hooks) or monitor-only
# -----------------------------------------------------------------------
# Some projects only want the status bar. Without the hooks there is no
# save-context.ps1 to spawn and no Stop hook to relay alerts, so the mode also
# decides the save_on_* flags written to monitor-config.json below.
$InstallHooks = -not $NoHooks
# -NonInteractive host (test suite, CI): Read-Host would throw, so keep the full install.
# -NoClaudeMdPrompt is the documented "unattended" switch, so it skips this prompt too.
$nonInteractive = @([Environment]::GetCommandLineArgs() | Where-Object { $_ -match '^-NonI' }).Count -gt 0
if (-not $NoHooks -and -not $nonInteractive -and -not $NoClaudeMdPrompt) {
    try {
        Write-Host "The monitor can run as a status bar only, or also install the CONTEXT.md hooks" -ForegroundColor Gray
        Write-Host "(auto-save at the context thresholds, PreCompact, Stop, /save-context, rate-limit alerts)." -ForegroundColor Gray
        $answer = Read-Host "Install the CONTEXT.md hooks? [Y/n]"
        if ($answer -match '^(n|no|nao)$') { $InstallHooks = $false }
        Write-Host ""
    } catch {
        $InstallHooks = $true
    }
}
$modeLabel = if ($InstallHooks) { "full (status bar + CONTEXT.md hooks)" } else { "monitor-only (status bar)" }
Write-Host "Mode: $modeLabel" -ForegroundColor Cyan
Write-Host ""

$totalSteps = if ($InstallHooks) { 7 } else { 5 }
$script:stepNo = 0
function Write-Step([string]$Message) {
    $script:stepNo++
    Write-Host "[$script:stepNo/$totalSteps] $Message" -ForegroundColor Yellow
}

# Files that only exist in a full install; a monitor-only install removes them.
# post-worktree-sync.ps1 is NOT in this list: it copies the status bar into new
# EnterWorktree worktrees, which a monitor-only install wants just as much.
$contextHookFiles = @("save-context.ps1", "pre-compact.ps1", "stop-hook.ps1")

# -----------------------------------------------------------------------
# STEP 1: Clean up previous install
# -----------------------------------------------------------------------
Write-Step "Cleaning up previous install..."

$cleaned = $false

# v1 used a separate .claude-code/ directory
$oldDir = Join-Path $root ".claude-code"
if (Test-Path $oldDir) {
    Remove-Item -Recurse -Force $oldDir
    Write-Host "      Removed .claude-code/" -ForegroundColor Gray; $cleaned = $true
}

# Remove old hook file names used in previous versions
@("monitor.ps1", "token-monitor.ps1", "threshold-monitor.ps1", "context-monitor.ps1") | ForEach-Object {
    $oldHook = Join-Path $hooksDir $_
    if (Test-Path $oldHook) {
        Remove-Item -Force $oldHook
        Write-Host "      Removed old hook: $_" -ForegroundColor Gray; $cleaned = $true
    }
}

# Monitor-only: a previous full install leaves hooks that would now be orphaned
if (-not $InstallHooks) {
    foreach ($h in $contextHookFiles) {
        $p = Join-Path $hooksDir $h
        if (Test-Path $p) {
            Remove-Item -Force $p
            Write-Host "      Removed context hook: $h" -ForegroundColor Gray; $cleaned = $true
        }
    }
    $oldCmd = Join-Path $cmdsDir "save-context.md"
    if (Test-Path $oldCmd) {
        Remove-Item -Force $oldCmd
        Write-Host "      Removed /save-context slash command" -ForegroundColor Gray; $cleaned = $true
    }
    if ((Test-Path $cmdsDir) -and -not (Get-ChildItem $cmdsDir -Force | Select-Object -First 1)) {
        Remove-Item -Force $cmdsDir
    }
    foreach ($m in @("pending-context-save.json", "pending-5h-alert.json", "pending-weekly-alert.json")) {
        $p = Join-Path $claudeDir $m
        if (Test-Path $p) { Remove-Item -Force $p; $cleaned = $true }
    }
}

# Reset threshold state so all thresholds fire fresh after reinstall
$oldState = Join-Path $claudeDir "threshold-state.json"
if (Test-Path $oldState) {
    Remove-Item -Force $oldState
    Write-Host "      Reset threshold-state.json" -ForegroundColor Gray; $cleaned = $true
}

if (-not $cleaned) { Write-Host "      Nothing to clean" -ForegroundColor Gray }
Write-Host "[OK] Cleanup done" -ForegroundColor Green

# -----------------------------------------------------------------------
# STEP 2: Create directories
# -----------------------------------------------------------------------
if ($InstallHooks) { Write-Step "Creating .claude/hooks/ and .claude/commands/..." } else { Write-Step "Creating .claude/hooks/..." }
New-Item -ItemType Directory -Path $hooksDir -Force | Out-Null
if ($InstallHooks) { New-Item -ItemType Directory -Path $cmdsDir -Force | Out-Null }
Write-Host "[OK] Directories ready" -ForegroundColor Green

# -----------------------------------------------------------------------
# STEP 2b: monitor-config.json (create with defaults, or merge missing
# fields into an existing file so reinstalls pick up new config keys
# without wiping the user's existing customizations)
# -----------------------------------------------------------------------
$cfgFile = Join-Path $claudeDir "monitor-config.json"
$defaultCfg = [ordered]@{
    show_repo                       = $true
    show_branch                     = $true
    show_context                    = $true
    show_5h                         = $true
    show_reset                      = $true
    show_week                       = $true
    show_cost                       = $true
    show_model                      = $true
    save_on_context_threshold       = $InstallHooks
    save_on_5h_threshold            = $InstallHooks
    rate_limit_5h_threshold_pct     = 96
    save_on_weekly_threshold        = $InstallHooks
    rate_limit_weekly_threshold_pct = 96
    autocompact_buffer_tokens       = 33000
    context_thresholds_pct          = @(70, 85, 95)
}
# The install mode owns these three: they are rewritten on every install so a
# monitor-only project never spawns hooks it does not have, and a later full
# install turns the features back on. Every other key is the user's.
$modeKeys = @("save_on_context_threshold", "save_on_5h_threshold", "save_on_weekly_threshold")

if (-not (Test-Path $cfgFile)) {
    $defaultCfg | ConvertTo-Json | Out-File $cfgFile -Encoding UTF8
    Write-Host "[OK] .claude/monitor-config.json created with defaults" -ForegroundColor Green
} else {
    try {
        $existing = Get-Content $cfgFile -Raw | ConvertFrom-Json
        $existingKeys = $existing.PSObject.Properties.Name
        $missing = @()
        foreach ($key in $defaultCfg.Keys) {
            if ($existingKeys -notcontains $key) {
                $existing | Add-Member -MemberType NoteProperty -Name $key -Value $defaultCfg[$key]
                $missing += $key
            }
        }
        $flipped = @()
        foreach ($key in $modeKeys) {
            if ([bool]$existing.$key -ne $InstallHooks) {
                $existing | Add-Member -MemberType NoteProperty -Name $key -Value $InstallHooks -Force
                $flipped += $key
            }
        }
        if ($missing.Count -gt 0 -or $flipped.Count -gt 0) {
            $existing | ConvertTo-Json | Out-File $cfgFile -Encoding UTF8
            if ($missing.Count -gt 0) { Write-Host "[OK] .claude/monitor-config.json updated with new fields: $($missing -join ', ')" -ForegroundColor Green }
            if ($flipped.Count -gt 0) { Write-Host "[OK] .claude/monitor-config.json set $($flipped -join ', ') = $($InstallHooks.ToString().ToLower()) for this install mode" -ForegroundColor Green }
        } else {
            Write-Host "[OK] .claude/monitor-config.json kept (already up to date)" -ForegroundColor Green
        }
    } catch {
        Write-Host "[WARN] .claude/monitor-config.json exists but could not be parsed - left untouched" -ForegroundColor Yellow
    }
}

# -----------------------------------------------------------------------
# STEP 3: Hook scripts
# -----------------------------------------------------------------------
Write-Step "Writing hook scripts..."

# ---- statusline-monitor.ps1 ----
# Reads JSON from stdin, prints one status line.
# Shows: repo (branch) | level [bar] pct% (tokens used/window size) | 5h: Xtok (Y%) | Week: Xtok (Z%) | $cost | model
@'
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$raw = [Console]::In.ReadToEnd()
if (-not $raw.Trim()) { exit 0 }
try { $json = $raw | ConvertFrom-Json } catch { exit 0 }

$e     = [char]27
$reset = "$e[0m"
$bold  = "$e[1m"
$dim   = "$e[2m"

# -- Paths --
# Use $PSScriptRoot (absolute) so paths are reliable regardless of cwd or payload content
$hooksDir    = $PSScriptRoot                     # .claude/hooks/
$claudeDir   = Split-Path $PSScriptRoot -Parent  # .claude/
$projectRoot = Split-Path $claudeDir -Parent     # project root

# -- Display config (also holds the save_on_* feature flags) --
$cfgFile = Join-Path $claudeDir "monitor-config.json"
$cfg = @{
    show_repo=$true; show_branch=$true; show_context=$true; show_5h=$true; show_reset=$true; show_week=$true; show_cost=$true; show_model=$true
    save_on_context_threshold=$true
    save_on_5h_threshold=$true;     rate_limit_5h_threshold_pct=96
    save_on_weekly_threshold=$true; rate_limit_weekly_threshold_pct=96
    autocompact_buffer_tokens=33000
    context_thresholds_pct=@(70, 85, 95)
}

# 1 to 3 whole percentages (1-100), ascending; of more than 3 the highest win.
# Anything unusable falls back to 70/85/95.
function ConvertTo-ThresholdList($Value) {
    $list = @()
    foreach ($v in @($Value)) {
        if ($null -eq $v -or $v -is [bool]) { continue }
        $n = 0
        if ([int]::TryParse([string]$v, [ref]$n) -and $n -ge 1 -and $n -le 100) { $list += $n }
    }
    $list = @($list | Sort-Object -Unique | Select-Object -Last 3)
    if ($list.Count -eq 0) { return @(70, 85, 95) }
    return $list
}
if (Test-Path $cfgFile) {
    try {
        $c = Get-Content $cfgFile -Raw | ConvertFrom-Json
        foreach ($k in @('show_repo','show_branch','show_context','show_5h','show_reset','show_week','show_cost','show_model','save_on_context_threshold','save_on_5h_threshold','save_on_weekly_threshold')) {
            if ($null -ne $c.$k) { $cfg[$k] = [bool]$c.$k }
        }
        if ($null -ne $c.rate_limit_5h_threshold_pct)     { $cfg['rate_limit_5h_threshold_pct']     = [int]$c.rate_limit_5h_threshold_pct }
        if ($null -ne $c.rate_limit_weekly_threshold_pct) { $cfg['rate_limit_weekly_threshold_pct'] = [int]$c.rate_limit_weekly_threshold_pct }
        if ($null -ne $c.autocompact_buffer_tokens)       { $cfg['autocompact_buffer_tokens']       = [int]$c.autocompact_buffer_tokens }
        if ($null -ne $c.context_thresholds_pct)          { $cfg['context_thresholds_pct']          = @(ConvertTo-ThresholdList $c.context_thresholds_pct) }
    } catch {}
}

# -- Auto-compact trigger --
# The payload only carries the model's full window (context_window_size). Claude Code
# compacts earlier, at its auto-compact window minus a margin, and does not expose
# that window to the status line - so it is resolved here the way Claude Code does:
# env var, then managed / project-local / project / user settings.

# 'auto', a token count, or $null. Accepts 500000, "500k", "1M", and a bare 100-1000 (thousands).
function ConvertTo-WindowTokens($Value) {
    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    $s = ([string]$Value).Trim()
    if ($s -ieq 'auto') { return 'auto' }
    if ($s -notmatch '^(\d+(?:\.\d+)?)\s*([kKmM]?)$') { return $null }
    $n = [double]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
    switch ($Matches[2].ToLower()) {
        'k'     { $n *= 1000 }
        'm'     { $n *= 1000000 }
        default { if ($n -ge 100 -and $n -le 1000) { $n *= 1000 } }
    }
    if ($n -lt 100000) { return $null }
    return [long]$n
}

# Strongest scope first
function Get-ClaudeSettingsFiles([string]$ProjectRoot) {
    $userDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE ".claude" }
    # Windows resets ProgramFiles in every child process, so the managed path cannot be
    # redirected through it; CLAUDE_MONITOR_MANAGED_SETTINGS lets the test suite do that.
    $managed = if ($env:CLAUDE_MONITOR_MANAGED_SETTINGS) { $env:CLAUDE_MONITOR_MANAGED_SETTINGS } else { Join-Path $env:ProgramFiles "ClaudeCode\managed-settings.json" }
    return @(
        $managed,
        (Join-Path $ProjectRoot ".claude\settings.local.json"),
        (Join-Path $ProjectRoot ".claude\settings.json"),
        (Join-Path $userDir "settings.json")
    )
}

# Tokens at which auto-compaction runs; 0 when the model window is unknown.
function Resolve-CompactTrigger([string]$ModelId, [long]$ModelWindow, [long]$BufferTokens, [string[]]$SettingsFiles) {
    if ($ModelWindow -le 0) { return 0 }
    $window  = ConvertTo-WindowTokens $env:CLAUDE_CODE_AUTO_COMPACT_WINDOW
    $enabled = $null
    # modelSettings is keyed by model id; a "[1m]" style suffix may or may not be part of the key
    $ids = @($ModelId, ($ModelId -replace '\[.*\]$', '')) | Where-Object { $_ } | Select-Object -Unique
    foreach ($f in $SettingsFiles) {
        if ($null -ne $window -and $null -ne $enabled) { break }
        $s = $null
        try { if (Test-Path $f) { $s = Get-Content $f -Raw | ConvertFrom-Json } } catch {}
        if ($null -eq $s) { continue }
        if ($null -eq $enabled -and $s.autoCompactEnabled -is [bool]) { $enabled = $s.autoCompactEnabled }
        # First file with a value wins, "auto" included; per-model beats top-level inside a file
        foreach ($id in $ids) {
            if ($null -eq $window -and $s.modelSettings) { $window = ConvertTo-WindowTokens $s.modelSettings.$id.autoCompactWindow }
        }
        if ($null -eq $window) { $window = ConvertTo-WindowTokens $s.autoCompactWindow }
    }
    # Auto-compaction off: the only limit left is the model window itself
    if ($enabled -eq $false) { return $ModelWindow }
    if ($null -eq $window -or $window -is [string]) { $window = if ($ModelWindow -ge 1000000) { 400000 } else { $ModelWindow } }
    $trigger = [Math]::Min([long]$window, $ModelWindow) - $BufferTokens
    if ($trigger -le 0) { return $ModelWindow }
    return $trigger
}

# -- Context window (current session) --
# total_input_tokens already includes cache tokens (verified via payload dump).
# context_window_size is the correct field name (not budget_tokens).
# The denominator is the auto-compact trigger, not context_window_size: 100% means
# "compaction runs now". We take the Max of our own count and Claude Code's
# (current_usage, else used_percentage) to never underestimate.
$budgetTokens = if ($null -ne $json.context_window.context_window_size) { [long]$json.context_window.context_window_size } else { 0 }
$tokInput     = if ($null -ne $json.context_window.total_input_tokens)  { [long]$json.context_window.total_input_tokens }  else { 0 }
$tokOutput    = if ($null -ne $json.context_window.total_output_tokens) { [long]$json.context_window.total_output_tokens } else { 0 }
$tokensUsed   = $tokInput + $tokOutput

$modelId       = if ($json.model.id) { [string]$json.model.id } else { "" }
$triggerTokens = Resolve-CompactTrigger $modelId $budgetTokens $cfg.autocompact_buffer_tokens (Get-ClaudeSettingsFiles $projectRoot)

$apiPct  = if ($null -ne $json.context_window.used_percentage) { [int]$json.context_window.used_percentage } else { 0 }
$calcPct = 0
if ($triggerTokens -gt 0) {
    # Without current_usage, used_percentage stays as the payload gives it: it is relative to
    # the auto-compact window since Claude Code 2.1.336 and to the full window before, so
    # rescaling would be wrong on one of them. Unscaled it is a safe floor on both.
    $cu = $json.context_window.current_usage
    if ($null -ne $cu) {
        $apiTokens = [long]$cu.input_tokens + [long]$cu.cache_creation_input_tokens + [long]$cu.cache_read_input_tokens
        $apiPct    = [int][math]::Ceiling($apiTokens * 100.0 / $triggerTokens)
    }
    $calcPct = [int][math]::Ceiling($tokensUsed * 100.0 / $triggerTokens)
}
$pct = [Math]::Max($calcPct, $apiPct)

$cost  = if ($null -ne $json.cost.total_cost_usd) { $json.cost.total_cost_usd } else { 0 }
$model = if ($json.model.display_name) { $json.model.display_name } else { "Claude" }

# ── Rate limits (directly from payload) ───────────────────────────────────
$pct5h      = if ($null -ne $json.rate_limits.five_hour.used_percentage) { [int]$json.rate_limits.five_hour.used_percentage } else { 0 }
$pctWeek    = if ($null -ne $json.rate_limits.seven_day.used_percentage) { [int]$json.rate_limits.seven_day.used_percentage } else { 0 }
$resetsAt   = if ($null -ne $json.rate_limits.five_hour.resets_at)       { [long]$json.rate_limits.five_hour.resets_at }       else { 0 }
$resetsAtWk = if ($null -ne $json.rate_limits.seven_day.resets_at)       { [long]$json.rate_limits.seven_day.resets_at }       else { 0 }

$resetStr = "?"
if ($resetsAt -gt 0) {
    try { $resetStr = [DateTimeOffset]::FromUnixTimeSeconds($resetsAt).ToLocalTime().ToString("HH:mm") } catch {}
}
# Weekly reset is days away, so it carries the date too
$resetStrWk = "?"
if ($resetsAtWk -gt 0) {
    try { $resetStrWk = [DateTimeOffset]::FromUnixTimeSeconds($resetsAtWk).ToLocalTime().ToString("dd/MM HH:mm") } catch {}
}

# ── Git info ───────────────────────────────────────────────────────────────
$repo = ""; $branch = ""
$projectDir = if ($json.workspace.project_dir) { $json.workspace.project_dir } elseif ($json.cwd) { $json.cwd } else { "" }
if ($projectDir -and (Test-Path "$projectDir\.git")) {
    try {
        $branch = (git -C $projectDir symbolic-ref --short HEAD 2>$null)
        $repo   = (Split-Path (git -C $projectDir rev-parse --show-toplevel 2>$null) -Leaf)
    } catch {}
}

$saveDoneFile = Join-Path $claudeDir "save-done.txt"
$saveNotify = @()
if (Test-Path $saveDoneFile) {
    try {
        $saveNotify += "CONTEXT.md saved at " + (Get-Content $saveDoneFile -Raw).Trim()
        Remove-Item $saveDoneFile -Force -ErrorAction SilentlyContinue
    } catch {}
}

$stateFile = Join-Path $claudeDir "threshold-state.json"
# firedPct = highest context threshold already fired in this cycle (0 = none).
# firedPct/lastPct are kept per session_id under "sessions": the file is per project,
# and two sessions open in the same project must not reset or re-fire each other -
# with refreshInterval they would do it every few seconds. Rate limits are account-wide,
# so their keys stay global.
$sessionKey = if ($json.session_id) { [string]$json.session_id } else { "_" }
$sessions   = @{}
$state = @{ firedPct = 0; lastPct = 0; t5h = $false; last5hResetsAt = 0; tWeek = $false; lastWeekResetsAt = 0 }
if (Test-Path $stateFile) {
    try {
        $s = Get-Content $stateFile -Raw | ConvertFrom-Json
        if ($null -ne $s.sessions) {
            foreach ($p in $s.sessions.PSObject.Properties) {
                $sessions[$p.Name] = @{ firedPct = [int]$p.Value.firedPct; lastPct = [int]$p.Value.lastPct; seenAt = [long]$p.Value.seenAt }
            }
            if ($sessions.ContainsKey($sessionKey)) {
                $state.firedPct = $sessions[$sessionKey].firedPct
                $state.lastPct  = $sessions[$sessionKey].lastPct
            }
        } else {
            # File written before v3.9 (top-level firedPct/lastPct): it becomes this session's state
            if ($null -ne $s.firedPct)   { $state.firedPct       = [int]$s.firedPct }
            if ($null -ne $s.lastPct)    { $state.lastPct        = [int]$s.lastPct }
        }
        if ($null -ne $s.t5h)            { $state.t5h            = [bool]$s.t5h }
        if ($null -ne $s.last5hResetsAt) { $state.last5hResetsAt = [long]$s.last5hResetsAt }
        if ($null -ne $s.tWeek)            { $state.tWeek            = [bool]$s.tWeek }
        if ($null -ne $s.lastWeekResetsAt) { $state.lastWeekResetsAt = [long]$s.lastWeekResetsAt }
    } catch {}
}

$thresholds   = $cfg.context_thresholds_pct
$minThreshold = $thresholds[0]
$isNewSession = ($state.lastPct -gt 20) -and ($pct -lt 5)
# A compaction (or raising /autocompact mid-session) drops pct sharply and opens room for a new cycle
$isCompacted  = ($state.lastPct -ge $minThreshold) -and ($pct -lt ($minThreshold - 20))
if ($isNewSession -or $isCompacted) { $state.firedPct = 0 }

# Fire the highest newly-crossed threshold only: a jump across several boundaries
# (e.g. 60% -> 87% over 70 and 85) yields one save, not one per boundary
$trigger = $null
$crossed = @($thresholds | Where-Object { $_ -le $pct }) | Select-Object -Last 1
if ($crossed -and $crossed -gt $state.firedPct) {
    $state.firedPct = $crossed
    $trigger = "threshold_${crossed}pct_used"
}
$state.lastPct = $pct

# -- 5h rate-limit threshold (default 96%, configurable via rate_limit_5h_threshold_pct) --
# A new 5h window is detected by resets_at changing; that's what re-arms t5h,
# since pct5h alone can dip and climb without a window actually resetting.
$trigger5h = $false
if ($resetsAt -gt 0 -and $state.last5hResetsAt -gt 0 -and $resetsAt -ne $state.last5hResetsAt) {
    $state.t5h = $false
}
if ($resetsAt -gt 0) { $state.last5hResetsAt = $resetsAt }

if ($cfg.save_on_5h_threshold -and $pct5h -ge $cfg.rate_limit_5h_threshold_pct -and -not $state.t5h -and (Test-Path (Join-Path $hooksDir "save-context.ps1"))) {
    $state.t5h = $true
    $trigger5h = $true
}

# -- Weekly rate-limit threshold (default 96%, configurable via rate_limit_weekly_threshold_pct) --
# Same re-arm rule as 5h: only a changed seven_day.resets_at means a new window.
$triggerWeek = $false
if ($resetsAtWk -gt 0 -and $state.lastWeekResetsAt -gt 0 -and $resetsAtWk -ne $state.lastWeekResetsAt) {
    $state.tWeek = $false
}
if ($resetsAtWk -gt 0) { $state.lastWeekResetsAt = $resetsAtWk }

if ($cfg.save_on_weekly_threshold -and $pctWeek -ge $cfg.rate_limit_weekly_threshold_pct -and -not $state.tWeek -and (Test-Path (Join-Path $hooksDir "save-context.ps1"))) {
    $state.tWeek = $true
    $triggerWeek = $true
}

if (-not (Test-Path $claudeDir)) { New-Item -ItemType Directory -Path $claudeDir -Force | Out-Null }
$nowEpoch = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$sessions[$sessionKey] = @{ firedPct = $state.firedPct; lastPct = $state.lastPct; seenAt = $nowEpoch }
# Sessions not seen for 30 days are gone for good; drop them so the file cannot grow forever
foreach ($k in @($sessions.Keys)) { if ($nowEpoch - $sessions[$k].seenAt -gt 2592000) { $sessions.Remove($k) } }
[ordered]@{
    sessions         = $sessions
    t5h              = $state.t5h
    last5hResetsAt   = $state.last5hResetsAt
    tWeek            = $state.tWeek
    lastWeekResetsAt = $state.lastWeekResetsAt
} | ConvertTo-Json -Depth 4 | Out-File $stateFile -Encoding UTF8 -Force

$pendingCtxFile = Join-Path $claudeDir "pending-context-save.json"

# save_on_context_threshold=false (monitor-only install): the threshold state is still
# tracked above, but nothing is spawned and no marker is dropped. Same when
# save-context.ps1 itself is absent: a monitor-only install has no Stop hook to
# consume a marker, whatever a hand-edited config says.
$saveScript = Join-Path $hooksDir "save-context.ps1"
$canSave    = Test-Path $saveScript
if ($trigger -and (-not $cfg.save_on_context_threshold -or -not $canSave)) { $trigger = $null }

if ($trigger) {
    $saveNotify += "Context at ${pct}% - asking Claude to write CONTEXT.md (trigger: $trigger)..."

    # Snapshot first: this only refreshes the git blocks (and preserves any prose
    # already in the file), so there is always something on disk immediately.
    Start-Process powershell -ArgumentList @(
        "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
        "-File", $saveScript,
        "-Trigger", $trigger,
        "-ProjectRoot", $projectRoot
    ) -WindowStyle Hidden

    # The prose sections are the point, and a PowerShell script cannot write them:
    # it has no access to the conversation. statusLine stdout is terminal-only and
    # invisible to the model, so leave a marker for stop-hook.ps1 - the one hook
    # whose stdout Claude Code feeds back - to turn into a decision:block.
    $pendingObj = [ordered]@{
        pct       = $pct
        threshold = $crossed
        trigger   = $trigger
        createdAt = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    }
    $pendingObj | ConvertTo-Json | Out-File $pendingCtxFile -Encoding UTF8 -Force
}
elseif (Test-Path $pendingCtxFile) {
    # Normally consumed by the very next Stop hook. If it is still around an hour
    # later the turn never ended; drop it so a stale alert cannot fire out of context.
    try {
        $pending = Get-Content $pendingCtxFile -Raw | ConvertFrom-Json
        $age = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$pending.createdAt
        if ($age -gt 3600) { Remove-Item $pendingCtxFile -Force -ErrorAction SilentlyContinue }
    } catch { Remove-Item $pendingCtxFile -Force -ErrorAction SilentlyContinue }
}

if ($trigger5h) {
    $saveNotify += "5h rate limit at ${pct5h}% (reset ${resetStr}) - asking Claude to update CONTEXT.md..."
    Start-Process powershell -ArgumentList @(
        "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
        "-File", $saveScript,
        "-Trigger", "threshold_5h_ratelimit",
        "-ProjectRoot", $projectRoot
    ) -WindowStyle Hidden

    # Leaves a marker for stop-hook.ps1, which is the only hook Claude Code
    # actually feeds back to the model - statusLine output here is terminal-only.
    $alertObj = [ordered]@{
        pct5h     = $pct5h
        threshold = $cfg.rate_limit_5h_threshold_pct
        resetsAt  = $resetsAt
        resetStr  = $resetStr
    }
    $alertObj | ConvertTo-Json | Out-File (Join-Path $claudeDir "pending-5h-alert.json") -Encoding UTF8 -Force
}

if ($triggerWeek) {
    $saveNotify += "Weekly rate limit at ${pctWeek}% (reset ${resetStrWk}) - asking Claude to update CONTEXT.md..."
    Start-Process powershell -ArgumentList @(
        "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
        "-File", $saveScript,
        "-Trigger", "threshold_weekly_ratelimit",
        "-ProjectRoot", $projectRoot
    ) -WindowStyle Hidden

    $alertObj = [ordered]@{
        pctWeek   = $pctWeek
        threshold = $cfg.rate_limit_weekly_threshold_pct
        resetsAt  = $resetsAtWk
        resetStr  = $resetStrWk
    }
    $alertObj | ConvertTo-Json | Out-File (Join-Path $claudeDir "pending-weekly-alert.json") -Encoding UTF8 -Force
}

# ── Helpers ────────────────────────────────────────────────────────────────
function Format-Tokens($t) {
    if ($t -ge 1000000) { return "$([math]::Round($t/1000000,1))M" }
    if ($t -ge 1000)    { return "$([int]($t/1000))k" }
    return "$t"
}

# Always in k (e.g. 167k, 467k) so the used/total pair reads on one scale
function Format-Budget($t) {
    if ($t -ge 1000) { return "$([int]($t/1000))k" }
    return "$t"
}

# "claude-haiku-5-5" -> "Haiku 5.5", "haiku" -> "Haiku", "claude-opus-4-6[1m]" -> "Opus 4.6"
function Format-ModelName([string]$Model) {
    $words = @(); $nums = @()
    foreach ($p in (($Model -replace '^claude-', '' -replace '\[.*\]$', '') -split '-')) {
        if (-not $p -or $p -match '^\d{8}$') { continue }   # 8 digits = release date
        if ($p -match '^\d+$') { $nums += $p } else { $words += $p }
    }
    $name = $words -join ' '
    if ($name) { $name = $name.Substring(0, 1).ToUpper() + $name.Substring(1) }
    return (@($name, ($nums -join '.')) | Where-Object { $_ }) -join ' '
}

# Models of the subagents still running in this session, as " + Haiku 5.5 + 2x Opus 5.6".
# The payload only describes the main session. Each subagent writes
# <transcript minus .jsonl>\subagents\agent-<id>.meta.json with its model, and gets
# finished=true there when it ends. That layout is Claude Code internals, not a
# documented contract - so any surprise here means "no suffix", never a broken bar.
function Get-SubagentModelSuffix([string]$TranscriptPath) {
    try {
        if (-not $TranscriptPath) { return "" }
        $dir = Join-Path ($TranscriptPath -replace '\.jsonl$', '') "subagents"
        if (-not (Test-Path -LiteralPath $dir)) { return "" }

        # An interrupted subagent never gets finished=true, so one whose meta and transcript
        # have both been untouched for 15 minutes counts as gone. Timestamps first, and
        # .NET rather than Get-ChildItem: a session with hundreds of finished subagents
        # must not slow the bar down, so old files are never opened.
        $di     = [System.IO.DirectoryInfo]::new($dir)
        $cutoff = (Get-Date).AddMinutes(-15)
        $fresh  = @{}
        foreach ($f in $di.GetFiles("agent-*.jsonl"))     { if ($f.LastWriteTime -ge $cutoff) { $fresh[$f.Name.Substring(0, $f.Name.Length - 6) + ".meta.json"] = $true } }
        foreach ($f in $di.GetFiles("agent-*.meta.json")) { if ($f.LastWriteTime -ge $cutoff) { $fresh[$f.Name] = $true } }

        $counts = @{}
        foreach ($name in $fresh.Keys) {
            $m = $null
            try { $m = Get-Content -LiteralPath (Join-Path $dir $name) -Raw -ErrorAction Stop | ConvertFrom-Json } catch { continue }
            if ($null -eq $m -or $m.finished -eq $true -or $m.model -isnot [string]) { continue }
            $label = Format-ModelName $m.model
            if ($label) { $counts[$label] = 1 + [int]$counts[$label] }
        }
        if ($counts.Count -eq 0) { return "" }
        $labels = foreach ($n in ($counts.Keys | Sort-Object)) { if ($counts[$n] -gt 1) { "$($counts[$n])x $n" } else { $n } }
        return " + " + (@($labels) -join " + ")
    } catch { return "" }
}

# ── Progress bar ───────────────────────────────────────────────────────────
$barWidth = 20
$filled   = [math]::Round($pct * $barWidth / 100)
$bar = ""
for ($i = 0; $i -lt $barWidth; $i++) {
    $pos = if ($barWidth -gt 1) { [int]($i * 100 / ($barWidth - 1)) } else { 0 }
    if ($pos -le 50) {
        $r = [int](220 * $pos / 50); $g = 200; $b = [int](80 - 80 * $pos / 50)
    } else {
        $adj = $pos - 50; $r = 220; $g = [int](200 - 160 * $adj / 50); $b = [int](20 * $adj / 50)
    }
    $c = "$e[38;2;${r};${g};${b}m"
    $bar += if ($i -lt $filled) { "${c}#" } else { "$e[38;2;50;50;50m-" }
}
$bar += $reset

$alert = if ($pct -ge 95) { "$e[31mCRIT$reset" } `
    elseif ($pct -ge 85) { "$e[33mWARN$reset" } `
    elseif ($pct -ge 70) { "$e[33m ATN$reset" } `
    elseif ($pct -ge 20) { "$e[32m OK $reset" } `
    else                 { "$e[36mFREE$reset" }

# InvariantCulture: the -f operator would follow the machine locale and print
# "$1,234" for 1.234 USD on pt-BR. The amount is USD, so the separator is a dot.
$costStr = '$' + ([double]$cost).ToString("F3", [System.Globalization.CultureInfo]::InvariantCulture)
$tokStr  = Format-Tokens $tokensUsed
if ($triggerTokens -gt 0) { $tokStr = "$tokStr/$(Format-Budget $triggerTokens)" }

$parts = @()
if ($cfg.show_repo    -and $repo)   { $parts += "${bold}$e[33m${repo}$reset" }
if ($cfg.show_branch  -and $branch) { $parts += "${bold}$e[36m(${branch})$reset" }
if ($cfg.show_context) { $parts += "$alert [$bar] ${pct}% (${tokStr})" }
$rateStr = @()
if ($cfg.show_5h)    { $rateStr += "$e[35m5h: ${pct5h}%$reset" }
if ($cfg.show_reset) { $rateStr += "reset ${resetStr}" }
if ($rateStr.Count -gt 0) { $parts += ($rateStr -join "  ") }
if ($cfg.show_week)  { $parts += "$e[34mWeek: ${pctWeek}%$reset" }
if ($cfg.show_cost)  { $parts += "$e[33m${costStr}$reset" }
if ($cfg.show_model) { $parts += "$e[36m${model}$(Get-SubagentModelSuffix ([string]$json.transcript_path))$reset" }

foreach ($line in $saveNotify) { Write-Host $line }
Write-Host ($parts -join " ${dim}|$reset ")
'@ | Out-File (Join-Path $hooksDir "statusline-monitor.ps1") -Encoding UTF8

Write-Host "      statusline-monitor.ps1" -ForegroundColor Gray

if ($InstallHooks) {

# ---- save-context.ps1 ----
@'
# Shared save-context logic - called by pre-compact.ps1 and by the statusline
# fallback save. This script CANNOT see the conversation, so it can only ever
# fill the git blocks. The prose sections are written by Claude itself, driven by
# stop-hook.ps1; this script must therefore preserve any prose it finds instead of
# flattening it back to placeholders.
param(
    [string]$Trigger     = "manual",
    [string]$ProjectRoot = ""
)

if (-not $ProjectRoot) {
    if ($PSScriptRoot)               { $ProjectRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }
    elseif ($env:CLAUDE_PROJECT_DIR) { $ProjectRoot = $env:CLAUDE_PROJECT_DIR }
    else                             { $ProjectRoot = (Get-Location).Path }
}

$timestamp   = Get-Date -Format "yyyy-MM-ddTHH:mm:ssZ"
$projectName = Split-Path $ProjectRoot -Leaf
$contextFile = Join-Path $ProjectRoot "CONTEXT.md"

$gitLog = ""; $gitDiff = ""; $gitStatus = ""
try {
    $gitLog    = (git -C $ProjectRoot log --oneline -15 2>$null) -join "`n"
    $gitDiff   = (git -C $ProjectRoot diff HEAD --stat 2>$null) -join "`n"
    $gitStatus = (git -C $ProjectRoot status --short 2>$null) -join "`n"
} catch {}

# -- Prose sections: preserved from the existing file, placeholder if absent --
$proseOrder = @(
    "Current Status"
    "In Progress"
    "Technical Decisions"
    "Relevant Files"
    "Next Steps"
    "Known Issues"
)
$placeholders = @{
    "Current Status"      = "[What is working and completed this session]"
    "In Progress"         = "[What was being developed - be specific: which file, which feature, where you stopped]"
    "Technical Decisions" = "[Architecture choices and WHY - not just conclusions]"
    "Relevant Files"      = "[Key files touched this session, one line of description each]"
    "Next Steps"          = "1. [Most urgent - be concrete, e.g. ""Implement email validation in src/forms/UserForm.tsx""]`n2. [Second priority]`n3. [Third priority]"
    "Known Issues"        = "[Bugs, technical debt, limitations]"
}

# A section counts as empty when every line is blank or a [bracketed] placeholder,
# including numbered/bulleted placeholder lists. Markdown links and task items are
# safe: "[text](url)" and "- [ ] item" do not end in "]".
function Test-SectionEmpty {
    param([string]$Body)
    if (-not $Body) { return $true }
    foreach ($line in ($Body -split "`r?`n")) {
        $t = $line.Trim()
        if ($t -eq '')                     { continue }
        if ($t -match '^\[.*\]$')          { continue }
        if ($t -match '^\d+\.\s*\[.*\]$')  { continue }
        if ($t -match '^[-*]\s*\[.*\]$')   { continue }
        return $false
    }
    return $true
}

# Splits CONTEXT.md into "## Heading" -> body. Fenced blocks are skipped so a
# commit subject starting with "##" inside the git blocks cannot open a section.
function Get-ContextSections {
    param([string]$Path)
    $sections = @{}
    if (-not (Test-Path $Path)) { return $sections }
    try { $text = Get-Content $Path -Raw -Encoding UTF8 } catch { return $sections }
    if (-not $text) { return $sections }

    # Drop the generated footer so it does not end up inside the last section
    $text = [regex]::Replace($text, '(?s)\r?\n---\r?\nLast updated:.*\z', '')

    $current = $null
    $inFence = $false
    $buf     = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($text -split "`r?`n")) {
        if ($line -match '^\s*```') { $inFence = -not $inFence }
        if (-not $inFence -and $line -match '^##\s+(.+?)\s*$') {
            if ($current) { $sections[$current] = ($buf -join "`n") }
            $current = $matches[1]
            $buf.Clear()
            continue
        }
        if ($current) { $buf.Add($line) }
    }
    if ($current) { $sections[$current] = ($buf -join "`n") }
    return $sections
}

$existing  = Get-ContextSections -Path $contextFile
$preserved = 0
$prose     = [ordered]@{}
foreach ($name in $proseOrder) {
    $body = $null
    if ($existing.ContainsKey($name)) { $body = $existing[$name] }
    if (-not (Test-SectionEmpty -Body $body)) {
        $prose[$name] = $body.Trim("`r", "`n")
        $preserved++
    } else {
        $prose[$name] = $placeholders[$name]
    }
}

$proseBlock = ($proseOrder | ForEach-Object { "## $_`n`n$($prose[$_])" }) -join "`n`n"

@"
---
trigger: $Trigger
saved_at: $timestamp
---

# Context -- $projectName

> Saved at: $timestamp
> Trigger: $Trigger

## Git Log (last 15)
``````
$gitLog
``````

## Pending Changes
``````
$gitDiff
``````

## Git Status
``````
$gitStatus
``````

$proseBlock

---
Last updated: $timestamp
Generated by Claude Code Token Monitor ($Trigger)
"@ | Out-File $contextFile -Encoding UTF8 -Force

$logDir = Join-Path $ProjectRoot ".claude"
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
"[$timestamp] CONTEXT.md saved | trigger: $Trigger | prose sections preserved: $preserved" | Add-Content (Join-Path $logDir "context-saves.log")

# Write completion marker so statusline-monitor can display a notification
(Get-Date -Format "HH:mm:ss") | Out-File (Join-Path $logDir "save-done.txt") -Encoding UTF8 -Force

Write-Host "CONTEXT.md saved at $timestamp (trigger: $Trigger, $preserved prose sections preserved)"
'@ | Out-File (Join-Path $hooksDir "save-context.ps1") -Encoding UTF8

Write-Host "      save-context.ps1" -ForegroundColor Gray

# ---- pre-compact.ps1 ----
@'
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$raw         = [Console]::In.ReadToEnd()
$projectRoot = if ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).Path }

$trigger = "pre_compact"
try { $json = $raw | ConvertFrom-Json; if ($json.trigger) { $trigger = $json.trigger } } catch {}

& (Join-Path $PSScriptRoot "save-context.ps1") -Trigger $trigger -ProjectRoot $projectRoot
'@ | Out-File (Join-Path $hooksDir "pre-compact.ps1") -Encoding UTF8

Write-Host "      pre-compact.ps1" -ForegroundColor Gray

# ---- stop-hook.ps1 ----
# Note: Stop hook JSON does NOT include context_window/rate_limits data, so
# threshold checking still happens in statusline-monitor.ps1. But statusLine
# output is terminal-only and invisible to the model, while a Stop hook's
# stdout IS fed back to Claude. So statusline-monitor.ps1 drops marker files
# (pending-context-save.json / pending-5h-alert.json) and this hook turns them
# into a decision:block - which is the only way to get Claude, who is the only
# party that can actually see the session, to write CONTEXT.md's prose sections.
@'
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# statusline-monitor.ps1 has the data (context_window / rate_limits) but its stdout
# only reaches the terminal. This hook has no data but its stdout IS fed back to the
# model, so the two talk through marker files dropped in .claude/.
# Reason strings stay unaccented on purpose: they cross a JSON/stdout boundary that
# has bitten this project before.
$claudeDir = Split-Path $PSScriptRoot -Parent
$reasons   = @()

$sections = "Current Status, In Progress, Technical Decisions, Relevant Files, Next Steps e Known Issues"

$ctxFile = Join-Path $claudeDir "pending-context-save.json"
if (Test-Path $ctxFile) {
    try {
        $ctx = Get-Content $ctxFile -Raw | ConvertFrom-Json
        Remove-Item $ctxFile -Force -ErrorAction SilentlyContinue

        $reasons += "A janela de contexto atingiu $($ctx.pct)% (threshold $($ctx.threshold)%). Antes de encerrar o turno, reescreva o arquivo CONTEXT.md na raiz do projeto com o estado REAL desta sessao. Rode git log --oneline -15, git diff HEAD --stat e git status --short para os blocos de git, e preencha as secoes $sections com o que foi feito, o que ficou pela metade, quais decisoes foram tomadas e por que, e o que vem a seguir. Seja concreto e cite arquivos por caminho. Nao deixe nenhum placeholder entre colchetes no arquivo. Ao terminar, confirme ao usuario em uma linha."
    } catch { Remove-Item $ctxFile -Force -ErrorAction SilentlyContinue }
}

$alertFile = Join-Path $claudeDir "pending-5h-alert.json"
if (Test-Path $alertFile) {
    try {
        $alert = Get-Content $alertFile -Raw | ConvertFrom-Json
        Remove-Item $alertFile -Force -ErrorAction SilentlyContinue

        $reasons += "Uso de tokens do intervalo de 5 horas atingiu $($alert.pct5h)% (limite configurado: $($alert.threshold)%). Antes de encerrar o turno, garanta que o CONTEXT.md na raiz esteja atualizado com o estado real desta sessao, preenchendo as secoes $sections sem placeholders. Depois informe o usuario que o uso esta proximo do limite da janela de 5h e pergunte se deseja agendar um reinicio automatico, sugerindo o horario do proximo reset: $($alert.resetStr)."
    } catch { Remove-Item $alertFile -Force -ErrorAction SilentlyContinue }
}

$weekFile = Join-Path $claudeDir "pending-weekly-alert.json"
if (Test-Path $weekFile) {
    try {
        $week = Get-Content $weekFile -Raw | ConvertFrom-Json
        Remove-Item $weekFile -Force -ErrorAction SilentlyContinue

        # No restart-scheduling question here: the weekly reset is days away.
        $reasons += "Uso de tokens da janela semanal atingiu $($week.pctWeek)% (limite configurado: $($week.threshold)%). Antes de encerrar o turno, garanta que o CONTEXT.md na raiz esteja atualizado com o estado real desta sessao, preenchendo as secoes $sections sem placeholders. Depois informe o usuario que o uso esta proximo do limite semanal e que a janela so renova em $($week.resetStr), para que ele decida como distribuir o trabalho restante."
    } catch { Remove-Item $weekFile -Force -ErrorAction SilentlyContinue }
}

if ($reasons.Count -gt 0) {
    @{ decision = "block"; reason = ($reasons -join " ") } | ConvertTo-Json -Compress | Write-Host
}

exit 0
'@ | Out-File (Join-Path $hooksDir "stop-hook.ps1") -Encoding UTF8

Write-Host "      stop-hook.ps1" -ForegroundColor Gray

}   # end of full-install-only hook scripts

# ---- post-worktree-sync.ps1 ---- (both modes)
# Fires on PostToolUse for the native EnterWorktree tool. New worktrees under
# .claude/worktrees/<name>/ get their own isolated project root with no
# .claude/settings.json - so statusLine has nothing to run there and the
# status bar goes blank for the duration the session stays in that worktree.
# This copies hooks/commands/settings into the worktree so it keeps working.
@'
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$raw = [Console]::In.ReadToEnd()
if (-not $raw.Trim()) { exit 0 }
try { $json = $raw | ConvertFrom-Json } catch { exit 0 }

try {
    # Source of truth is THIS project (script''s own location), regardless of cwd
    # after EnterWorktree switched the session''s working directory.
    $hooksDir    = $PSScriptRoot
    $claudeDir   = Split-Path $PSScriptRoot -Parent
    $projectRoot = Split-Path $claudeDir -Parent
    $cmdsDir     = Join-Path $claudeDir "commands"
    $settingsSrc = Join-Path $claudeDir "settings.json"
    $cfgSrc      = Join-Path $claudeDir "monitor-config.json"

    # Locate the worktree path anywhere in the payload (field name/shape not guaranteed).
    function Find-WorktreePath($obj, [int]$depth = 0) {
        if ($depth -gt 6 -or $null -eq $obj) { return $null }
        if ($obj -is [string]) {
            if ($obj -match ''\.claude[\\/]worktrees[\\/]'') { return $obj }
            return $null
        }
        if ($obj -is [System.Collections.IEnumerable] -and -not ($obj -is [string])) {
            foreach ($item in $obj) {
                $r = Find-WorktreePath $item ($depth + 1)
                if ($r) { return $r }
            }
            return $null
        }
        if ($obj.PSObject -and $obj.PSObject.Properties) {
            foreach ($p in $obj.PSObject.Properties) {
                $r = Find-WorktreePath $p.Value ($depth + 1)
                if ($r) { return $r }
            }
        }
        return $null
    }

    $wtPath = Find-WorktreePath $json
    if (-not $wtPath) { exit 0 }
    if (-not (Test-Path $wtPath)) { exit 0 }
    if ($wtPath -notlike "$projectRoot*") { exit 0 }

    $wtClaudeDir = Join-Path $wtPath ".claude"
    $wtHooksDir  = Join-Path $wtClaudeDir "hooks"
    $wtCmdsDir   = Join-Path $wtClaudeDir "commands"

    # Idempotency: skip if already synced (e.g. re-entering an existing worktree).
    if (Test-Path (Join-Path $wtHooksDir "statusline-monitor.ps1")) { exit 0 }

    New-Item -ItemType Directory -Path $wtHooksDir -Force | Out-Null
    New-Item -ItemType Directory -Path $wtCmdsDir  -Force | Out-Null

    Get-ChildItem -Path $hooksDir -Filter "*.ps1" | ForEach-Object {
        Copy-Item $_.FullName (Join-Path $wtHooksDir $_.Name) -Force
    }
    if (Test-Path $cmdsDir) {
        Get-ChildItem -Path $cmdsDir -Filter "*.md" | ForEach-Object {
            Copy-Item $_.FullName (Join-Path $wtCmdsDir $_.Name) -Force
        }
    }
    if (Test-Path $cfgSrc) {
        Copy-Item $cfgSrc (Join-Path $wtClaudeDir "monitor-config.json") -Force
    }

    $wtSettingsFile = Join-Path $wtClaudeDir "settings.json"
    if (Test-Path $settingsSrc) {
        $srcSettings = Get-Content $settingsSrc -Raw | ConvertFrom-Json
        if (Test-Path $wtSettingsFile) {
            try {
                $existing = Get-Content $wtSettingsFile -Raw | ConvertFrom-Json
                $existing | Add-Member -MemberType NoteProperty -Name "statusLine" -Value $srcSettings.statusLine -Force
                $existing | Add-Member -MemberType NoteProperty -Name "hooks"      -Value $srcSettings.hooks      -Force
                $existing | ConvertTo-Json -Depth 10 | Out-File $wtSettingsFile -Encoding UTF8 -Force
            } catch {
                Copy-Item $settingsSrc $wtSettingsFile -Force
            }
        } else {
            Copy-Item $settingsSrc $wtSettingsFile -Force
        }
    }
} catch {}
'@ | Out-File (Join-Path $hooksDir "post-worktree-sync.ps1") -Encoding UTF8

Write-Host "      post-worktree-sync.ps1" -ForegroundColor Gray
if ($InstallHooks) {
    Write-Host "[OK] All hook scripts created" -ForegroundColor Green
} else {
    Write-Host "[OK] Status bar hooks created (monitor-only: no CONTEXT.md hooks)" -ForegroundColor Green
}

if ($InstallHooks) {
# -----------------------------------------------------------------------
# STEP 4: save-context slash command (local) - full install only
# -----------------------------------------------------------------------
Write-Step "Installing /save-context slash command..."

@'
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

Os títulos de seção são em inglês de propósito: `save-context.ps1` usa exatamente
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
'@ | Out-File (Join-Path $cmdsDir "save-context.md") -Encoding UTF8

Write-Host "[OK] .claude/commands/save-context.md created" -ForegroundColor Green

}   # end of full-install-only slash command

# -----------------------------------------------------------------------
# STEP 5: Write .claude/settings.json
# -----------------------------------------------------------------------
Write-Step "Writing .claude/settings.json..."

$statuslineHook   = Join-Path $hooksDir "statusline-monitor.ps1"
$precompactHook   = Join-Path $hooksDir "pre-compact.ps1"
$stopHook         = Join-Path $hooksDir "stop-hook.ps1"
$worktreeSyncHook = Join-Path $hooksDir "post-worktree-sync.ps1"

$worktreeSyncEntry = @(
    [ordered]@{
        matcher = "EnterWorktree"
        hooks = @(
            [ordered]@{
                type    = "command"
                command = "powershell -NoProfile -NonInteractive -File `"$worktreeSyncHook`""
            }
        )
    }
)

$newSettings = [ordered]@{
    statusLine = [ordered]@{
        type    = "command"
        command = "powershell -NoProfile -NonInteractive -File `"$statuslineHook`""
        # Seconds. The bar otherwise only re-runs on main-session events and goes quiet
        # while that session waits on subagents - when their models are worth showing.
        refreshInterval = 10
    }
    hooks = [ordered]@{ PostToolUse = $worktreeSyncEntry }
}
if ($InstallHooks) {
    $newSettings.hooks = [ordered]@{
        PreCompact = @(
            [ordered]@{
                hooks = @(
                    [ordered]@{
                        type    = "command"
                        command = "powershell -NoProfile -NonInteractive -File `"$precompactHook`""
                    }
                )
            }
        )
        Stop = @(
            [ordered]@{
                hooks = @(
                    [ordered]@{
                        type    = "command"
                        command = "powershell -NoProfile -NonInteractive -File `"$stopHook`""
                    }
                )
            }
        )
        PostToolUse = $worktreeSyncEntry
    }
}

# Monitor-only over an existing settings.json: drop only the hook entries that
# point at our context hooks (matched by our hooks dir, not just the basename, so
# a third-party "my-stop-hook.ps1" survives). Anything else under "hooks" belongs
# to the user; the worktree sync entry is re-added right after.
function Remove-OurHookEntries($obj) {
    if ($null -eq $obj.hooks) { return }
    $ours = '[\\/]hooks[\\/](save-context|pre-compact|stop-hook|post-worktree-sync)\.ps1'
    foreach ($ev in @($obj.hooks.PSObject.Properties.Name)) {
        $groups = @()
        foreach ($g in @($obj.hooks.$ev)) {
            $kept = @($g.hooks | Where-Object { -not ($_.command -match $ours) })
            if ($kept.Count -gt 0) { $g.hooks = $kept; $groups += $g }
        }
        if ($groups.Count -gt 0) { $obj.hooks.$ev = $groups } else { $obj.hooks.PSObject.Properties.Remove($ev) }
    }
    if (@($obj.hooks.PSObject.Properties).Count -eq 0) { $obj.PSObject.Properties.Remove("hooks") }
}

if (Test-Path $settings) {
    try {
        $existing = Get-Content $settings -Raw | ConvertFrom-Json
        $existing | Add-Member -MemberType NoteProperty -Name "statusLine" -Value $newSettings.statusLine -Force
        if ($InstallHooks) {
            $existing | Add-Member -MemberType NoteProperty -Name "hooks" -Value $newSettings.hooks -Force
        } else {
            Remove-OurHookEntries $existing
            if ($null -eq $existing.hooks) {
                $existing | Add-Member -MemberType NoteProperty -Name "hooks" -Value ([PSCustomObject]@{}) -Force
            }
            $postToolUse = @(@($existing.hooks.PostToolUse) + $worktreeSyncEntry | Where-Object { $null -ne $_ })
            $existing.hooks | Add-Member -MemberType NoteProperty -Name "PostToolUse" -Value $postToolUse -Force
        }
        $existing | ConvertTo-Json -Depth 10 | Out-File $settings -Encoding UTF8
        Write-Host "[OK] Merged into existing settings.json" -ForegroundColor Green
    } catch {
        $newSettings | ConvertTo-Json -Depth 10 | Out-File $settings -Encoding UTF8
        Write-Host "[OK] Replaced settings.json" -ForegroundColor Green
    }
} else {
    $newSettings | ConvertTo-Json -Depth 10 | Out-File $settings -Encoding UTF8
    Write-Host "[OK] Created settings.json" -ForegroundColor Green
}

# -----------------------------------------------------------------------
# STEP 6: .gitignore
# -----------------------------------------------------------------------
Write-Step "Updating .gitignore..."
$gitignore = Join-Path $root ".gitignore"
$entries   = @(".claude/threshold-state.json", ".claude/usage-log.json")
if ($InstallHooks) {
    $entries += @(".claude/context-saves.log", ".claude/pending-5h-alert.json", ".claude/pending-context-save.json", ".claude/pending-weekly-alert.json")
}
if (Test-Path $gitignore) {
    $content = Get-Content $gitignore -Raw
    $toAdd   = $entries | Where-Object { $content -notlike "*$_*" }
    if ($toAdd) {
        "`n# Claude Code Token Monitor" | Add-Content $gitignore
        $toAdd | Add-Content $gitignore
        Write-Host "[OK] .gitignore updated" -ForegroundColor Green
    } else {
        Write-Host "[--] .gitignore already ok" -ForegroundColor Gray
    }
} else {
    Write-Host "[--] No .gitignore found, skipping" -ForegroundColor Gray
}

# -----------------------------------------------------------------------
# STEP 7: CLAUDE.md pointer to CONTEXT.md
# -----------------------------------------------------------------------
# CONTEXT.md is not a convention Claude Code knows about - nothing reads it
# automatically. Without a line in CLAUDE.md telling Claude to open it, the file
# can be perfectly written and still never looked at. Always ask first: CLAUDE.md
# is the user's file and appending to it uninvited is not ours to decide.
if ($InstallHooks) {
Write-Step "Checking CLAUDE.md pointer to CONTEXT.md..."

$claudeMd    = Join-Path $root "CLAUDE.md"
$pointerText = @"

## Contexto de sessao

- ``CONTEXT.md`` (raiz) - estado atual do desenvolvimento, atualizado automaticamente
  pelo Claude Code Token Monitor. Leia no inicio de uma nova sessao antes de agir.
"@

$hasPointer = $false
if (Test-Path $claudeMd) {
    try { $hasPointer = ((Get-Content $claudeMd -Raw) -match 'CONTEXT\.md') } catch {}
}

if ($hasPointer) {
    Write-Host "[--] CLAUDE.md already points to CONTEXT.md" -ForegroundColor Gray
} elseif ($NoClaudeMdPrompt) {
    Write-Host "[--] Skipped (-NoClaudeMdPrompt)" -ForegroundColor Gray
} else {
    $where  = if (Test-Path $claudeMd) { "append a pointer to your CLAUDE.md" } else { "create a CLAUDE.md with a pointer" }
    $answer = ""
    try {
        Write-Host ""
        Write-Host "      Nothing reads CONTEXT.md automatically - Claude Code only opens it" -ForegroundColor Gray
        Write-Host "      if CLAUDE.md tells it to." -ForegroundColor Gray
        $answer = Read-Host "      May I $where`? [y/N]"
    } catch {
        # -NonInteractive host: no prompt possible, so make no change
        $answer = ""
    }

    if ($answer -match '^(y|yes|s|sim)$') {
        $pointerText | Add-Content $claudeMd -Encoding UTF8
        Write-Host "[OK] CLAUDE.md updated" -ForegroundColor Green
    } else {
        Write-Host "[--] Left CLAUDE.md untouched" -ForegroundColor Gray
        Write-Host "      Add this line yourself so CONTEXT.md actually gets read:" -ForegroundColor Gray
        Write-Host "      - CONTEXT.md (raiz) - leia no inicio de uma nova sessao" -ForegroundColor Gray
    }
}
}   # end of CLAUDE.md pointer (full install only)

# -----------------------------------------------------------------------
# DONE
# -----------------------------------------------------------------------
Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  DONE - Close and reopen Claude Code to apply     " -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "Mode: $modeLabel"
Write-Host "Created:"
Write-Host "  .claude/settings.json"
Write-Host "  .claude/monitor-config.json             <- display fields + save_on_* flags"
Write-Host "  .claude/hooks/statusline-monitor.ps1   <- status bar"
Write-Host "  .claude/hooks/post-worktree-sync.ps1    <- copies monitor into new EnterWorktree worktrees"
if ($InstallHooks) {
Write-Host "  .claude/hooks/stop-hook.ps1             <- makes Claude write CONTEXT.md / relays the rate-limit alerts"
Write-Host "  .claude/hooks/pre-compact.ps1           <- saves before compaction"
Write-Host "  .claude/hooks/save-context.ps1          <- shared save logic"
Write-Host "  .claude/commands/save-context.md        <- /save-context slash command"
}
Write-Host ""
Write-Host "Status bar format:"
Write-Host "  repo (branch) | level [bar] pct% (used/total) | 5h: Xtok (Y%) | Week: Xtok (Z%) | cost | model"
Write-Host ""
if ($InstallHooks) {
Write-Host "Thresholds: at 70%, 85%, 95% of context used (context_thresholds_pct in monitor-config.json), Claude is asked (via the Stop hook)"
Write-Host "            to rewrite CONTEXT.md with the real session state, not placeholders."
Write-Host "Rate-limit alerts: 5h and weekly, default 96% (rate_limit_5h_threshold_pct /"
Write-Host "                   rate_limit_weekly_threshold_pct in monitor-config.json)"
Write-Host "Manual save: /save-context"
} else {
Write-Host "Monitor-only: no CONTEXT.md hooks. Re-run the installer and answer 'y' to add them."
}
Write-Host ""
