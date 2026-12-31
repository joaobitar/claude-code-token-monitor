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
