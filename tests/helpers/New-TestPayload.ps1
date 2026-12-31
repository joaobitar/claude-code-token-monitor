function New-TestPayload {
    param(
        [long]$BudgetTokens     = 200000,
        [long]$InputTokens      = 0,
        [long]$OutputTokens     = 0,
        [long]$CacheWriteTokens = 0,
        [long]$CacheReadTokens  = 0,
        [int]$UsedPercentage    = 0,
        [int]$Pct5h             = 0,
        [int]$PctWeek           = 0,
        [long]$ResetsAt         = 0,
        [long]$ResetsAtWeek     = 0,
        [double]$TotalCostUsd   = 0,
        [string]$ModelName      = "Claude Sonnet 4.6",
        [string]$ModelId        = "",
        [string]$SessionId      = "",
        [string]$TranscriptPath = "",
        [hashtable]$CurrentUsage = $null,
        [string]$ProjectDir     = ""
    )

    # context_window_size is the field the hooks read (not budget_tokens).
    # The cache_* fields exist in the real payload but are NOT summed by the hooks:
    # total_input_tokens already includes them.
    $cw = @{
        context_window_size          = $BudgetTokens
        total_input_tokens           = $InputTokens
        total_output_tokens          = $OutputTokens
        cache_creation_input_tokens  = $CacheWriteTokens
        cache_read_input_tokens      = $CacheReadTokens
        used_percentage              = $UsedPercentage
    }
    # The real payload nests the current context's token counts here
    if ($CurrentUsage) { $cw.current_usage = $CurrentUsage }

    # model.id is what modelSettings in Claude Code's settings is keyed by
    $modelObj = @{ display_name = $ModelName }
    if ($ModelId) { $modelObj.id = $ModelId }

    $payload = @{
        context_window = $cw
        cost = @{
            total_cost_usd = $TotalCostUsd
        }
        model = $modelObj
        rate_limits = @{
            five_hour = @{
                used_percentage = $Pct5h
                resets_at       = $ResetsAt
            }
            seven_day = @{
                used_percentage = $PctWeek
                resets_at       = $ResetsAtWeek
            }
        }
        workspace = @{
            project_dir = $ProjectDir
        }
    }
    # Two Claude Code sessions in one project share threshold-state.json; this tells them apart
    if ($SessionId) { $payload.session_id = $SessionId }
    # Subagent metadata lives next to the session transcript: <transcript minus .jsonl>\subagents\
    if ($TranscriptPath) { $payload.transcript_path = $TranscriptPath }
    return $payload
}
