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
