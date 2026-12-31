---
trigger: manual
saved_at: 2026-12-31T16:34:00Z
---

# Context -- token_monitor

> Saved at: 2026-12-31T16:34:00Z
> Trigger: manual

## Git Log (last 15)
```
eb33183 docs: v3.9 ÔÇö subagent models in the status bar; cheaper subagent scan
83124dc feat(sh): subagent models in the bash status bar (python path)
7c045e8 feat: refresh the status line every 10s so subagent models stay current
b977fbc feat: show the models of running subagents in the status bar
08a455a docs: design and plan for v3.9 ÔÇö subagent models in the status bar
bcaaf6a docs: record the two post-review rule changes in the v3.8 spec
4bd9910 fix: session-scoped re-arm and unscaled used_percentage
afb3bb9 docs: v3.8 ÔÇö context measured against the auto-compact trigger, configurable thresholds
8b64fa0 feat(sh): auto-compact trigger, configurable thresholds and re-arm in the bash installer
d52ca1a feat: configurable context thresholds, re-armed after a compaction
27998d7 feat: measure context against Claude Code's auto-compact trigger
58f6137 docs: v3.8 addendum ÔÇö configurable context thresholds
111abb5 docs: implementation plan for v3.8 autocompact window
ac9fcf3 docs: design for v3.8 ÔÇö measure context against the autocompact trigger
4048df9 feat: v3.7 ÔÇö weekly rate-limit alert and monitor-only install mode
```

## Pending Changes
```
 .claude/hooks/statusline-monitor.ps1               | 46 ++++++++++++----
 .claude/settings.json                              |  9 +--
 CLAUDE.md                                          |  7 +--
 CONTEXT.md                                         | 64 +++++++++-------------
 README.md                                          |  4 +-
 .../specs/2026-12-31-subagent-models-design.md     |  4 ++
 install-v3.ps1                                     | 46 ++++++++++++----
 install-v3.sh                                      | 39 ++++++++-----
 tests/Invoke-SubagentModels.Tests.ps1              |  8 +++
 tests/Invoke-ThresholdLogic.Tests.ps1              | 36 ++++++++++--
 tests/README.md                                    |  2 +-
 11 files changed, 173 insertions(+), 92 deletions(-)
```

## Git Status
```
 M .claude/hooks/post-worktree-sync.ps1
 M .claude/hooks/pre-compact.ps1
 M .claude/hooks/statusline-monitor.ps1
 M .claude/settings.json
 M CLAUDE.md
 M CONTEXT.md
 M README.md
 M docs/superpowers/specs/2026-12-31-subagent-models-design.md
 M install-v3.ps1
 M install-v3.sh
 M tests/Invoke-SubagentModels.Tests.ps1
 M tests/Invoke-ThresholdLogic.Tests.ps1
 M tests/README.md
```

## Current Status

**v3.8 está em `master`** (merge fast-forward em 2026-12-31, `bcaaf6a`; 9 commits à frente de `origin/master`, **sem push**). Branch `feat/v3.8-autocompact-window` apagada. Suíte: 181/181. O usuário confirmou na sessão real que a barra mostra `/467k` (Fable, `autoCompactWindow: 500000`), e o threshold de 70% disparou de verdade contra o gatilho de compactação.

O que a v3.8 entregou:

1. **Barra e thresholds medidos contra o gatilho de compactação** (`27998d7`): denominador = janela de autocompact do Claude Code menos `autocompact_buffer_tokens` (default 33000), não `context_window_size`. Resolução a cada refresh: env var → managed → project-local → project → user settings, per-model antes do geral.
2. **Thresholds de contexto configuráveis** (`d52ca1a`): `context_thresholds_pct` no `monitor-config.json`, 1 a 3 inteiros de 1 a 100, default `[70, 85, 95]`. Estado virou um inteiro `firedPct`; trigger `threshold_<N>pct_used`; rearme depois de uma compactação.
3. **Mesma lógica no `install-v3.sh`** (`8b64fa0`): caminho python validado à mão; fallback jq escrito mas não exercitado.
4. **Correções da revisão final** (`4bd9910`): o rearme pós-compactação só vale dentro do mesmo `session_id` (duas sessões no mesmo projeto rearmavam uma à outra); `used_percentage` deixou de ser reescalado (desde o Claude Code 2.1.336 ele já é relativo à janela de autocompact).

## In Progress

**v3.9 — modelos dos subagentes na barra**: implementada, revisada e corrigida na branch `feat/v3.9-subagent-models` (não mergeada, não pushada). Suíte: 203/203. O usuário confirmou em sessão real que a barra mostra o modelo do subagente. **Falta só a decisão de integração da branch** (merge local, PR ou manter).

O que a v3.9 faz:

1. **Sufixo de subagentes no segmento de modelo** (`b977fbc`, ajuste de desempenho em `eb33183`): `Get-SubagentModelSuffix` em `.claude/hooks/statusline-monitor.ps1` lê `<transcript_path sem .jsonl>\subagents\agent-<id>.meta.json` e acrescenta os modelos dos subagentes ainda rodando: `Fable 5.2 + 2x Haiku 5.5`. "Rodando" = sem `finished: true` e meta ou `.jsonl` modificado nos últimos 15 minutos.
2. **`refreshInterval: 10` no `statusLine`** (`7c045e8`): gravado pelos dois instaladores, nos dois modos.
3. **Mesma lógica no caminho python do `statusline-monitor.sh`** (`83124dc`); o fallback jq mostra só o modelo principal.
4. **Correção da revisão final**: estado dos thresholds de contexto passou a ser **por sessão** (`sessions.<session_id>` = `{firedPct, lastPct, seenAt}` em `threshold-state.json`), nos dois hooks. Motivo: com o timer de 10 s, duas sessões abertas no mesmo projeto zeravam o estado uma da outra pela regra de "nova sessão" e o save de `CONTEXT.md` redisparava sem parar. Mais um teste que fixa o caso do subagente rodando há mais de 15 minutos.

O `.claude/settings.json` local (não commitado) ganhou `"refreshInterval": 10`.

## Technical Decisions

**Por que o gatilho e não a janela configurada:** o usuário decidiu "100% na barra = a compactação roda agora". O Claude Code compacta ~33K antes da janela de autocompact (observado, não documentado), então uma janela de 500K aparece como `/467k`. A folga é config (`autocompact_buffer_tokens`) justamente por não ser documentada.

**Por que resolver a config a cada refresh em vez de cachear:** um `/autocompact` no meio da sessão precisa aparecer no refresh seguinte. Custo medido: +24 a +50 ms de mediana sobre ~400–480 ms.

**Por que `firedPct` em vez de `t70`/`t85`/`t95`:** nomes de estado presos a valores não sobrevivem a thresholds configuráveis. Um inteiro ("maior threshold já disparado") expressa a regra antiga inteira.

**Por que os rótulos `ATN`/`WARN`/`CRIT` ficaram em 70/85/95 fixos:** são display, não gatilho de save, e com um único threshold configurado não há como mapear três rótulos.

**Por que `used_percentage` é usado cru:** o significado mudou no Claude Code 2.1.336 (de % da janela cheia para % da janela de autocompact). Reescalar mostrava 137% para ~55% reais. Cru, é piso seguro nas duas versões.

**Por que existe `CLAUDE_MONITOR_MANAGED_SETTINGS`:** o Windows reseta `ProgramFiles` em todo processo filho (verificado com probe), então a suíte não consegue redirecionar o caminho do managed settings de outro jeito.

**Subagentes — o que foi descartado e por quê:** (B) trocar o modelo só quando a tela do subagente está aberta: o payload do statusLine só descreve a sessão principal; num teste com subagente Haiku rodando 4,5 minutos a barra atualizou 3 vezes, sempre com `Fable 5.2`. (C) setting `subagentStatusLine`: existe no binário 2.1.358, não é documentado e está marcado como obsoleto ("deprecated in favor of mods").

**v3.9 — por que ler `meta.json` e não o payload:** o payload do statusLine não tem nenhum campo de subagente; a única fonte é o que o Claude Code grava em disco por subagente. Por que o `meta.json` e não o transcript: ~300 bytes contra centenas de KB, num hook que roda a cada 10 s. O preço: com alias na chamada a barra mostra `Haiku`, sem versão.

**v3.9 — por que `refreshInterval: 10`:** a barra só reexecuta em evento da sessão principal e fica parada enquanto ela espera subagentes, que é quando o sufixo importa. O usuário aprovou o custo (uma execução do hook a cada 10 s).

**v3.9 — por que a janela de 15 minutos:** subagente interrompido nunca recebe `finished: true`; sem a janela ele ficaria na barra até o fim da sessão.

**v3.9 — por que a latência acima do orçamento foi aceita:** o plano pedia até +50 ms; medido +45 a +80 ms com 200 metas antigos + 2 ativos, e ~0 sem subagente ativo. Troquei `Get-ChildItem` por `DirectoryInfo.GetFiles` e arquivos antigos nunca são abertos; extrair o modelo por regex para ganhar mais foi rejeitado por ser frágil.

## Relevant Files

- `.claude/hooks/statusline-monitor.ps1` — v3.9: `Format-ModelName` e `Get-SubagentModelSuffix` (logo depois de `Format-Budget`), usados na última linha de `$parts`
- `install-v3.sh` — v3.9: `model_label` e `subagent_suffix` no bloco python do statusline; `refreshInterval` em três pontos do `settings.json`
- `tests/Invoke-SubagentModels.Tests.ps1` (novo, 18 testes); `tests/Invoke-Installer.Tests.ps1` (asserções de `refreshInterval`)
- `docs/superpowers/specs/2026-12-31-subagent-models-design.md` e `docs/superpowers/plans/2026-12-31-subagent-models.md` — design e plano da v3.9 (commitados em `08a455a`)
- `.superpowers/sdd/2026-12-31-subagent-models/progress.md` — ledger de execução da v3.9 (gitignored; tasks 1–3 completas, task 4 aguardando suíte + commit)

- `.claude/hooks/statusline-monitor.ps1` — `ConvertTo-ThresholdList`, `ConvertTo-WindowTokens`, `Get-ClaudeSettingsFiles`, `Resolve-CompactTrigger`; bloco de thresholds com `firedPct` e `sessionId`; segmento de modelo na última linha de `$parts` (é onde a v3.9 mexe)
- `install-v3.ps1` / `install-v3.sh` — cópia embutida do hook, defaults do `monitor-config.json`, escrita do `statusLine` no `settings.json` (onde entraria `refreshInterval`)
- `tests/Invoke-AutocompactWindow.Tests.ps1`, `tests/Invoke-ThresholdLogic.Tests.ps1`, `tests/helpers/New-TestPayload.ps1` (tem `-SessionId`, `-ModelId`, `-CurrentUsage`)
- `docs/superpowers/specs/2026-12-02-autocompact-window-design.md` — spec da v3.8, com adendo e correções pós-revisão

## Next Steps

1. Decidir integração da branch `feat/v3.9-subagent-models` e o push de `master` (9 commits locais da v3.8).
2. Menores da revisão da v3.9, adiados (ver Known Issues).
3. Exercitar o fallback jq do `statusline-monitor.sh` numa máquina com `jq`.

## Known Issues

- Três arquivos seguem modificados e fora dos commits, por serem alterações locais do usuário: `.claude/settings.json` (paths absolutos de instalação local), `.claude/hooks/post-worktree-sync.ps1`, `.claude/hooks/pre-compact.ps1`.
- Menores da revisão final da v3.9, adiados: ids de Bedrock/Vertex ficam ilegíveis em `Format-ModelName` (`us.anthropic.claude-sonnet-4-5-20250929-v1:0`); o hook grava o state antes do marcador, então um cancelamento pelo timer entre os dois perderia o pedido de save (não reproduzido); `threshold-state.json` é regravado a cada 10 s mesmo sem mudança; a linha `CONTEXT.md saved at` some em até 10 s; `transcript_path` em UNC inacessível trava a barra ~10 s; o caminho python do `.sh` não tem teste automatizado; `CLAUDE.md` ainda diz que o hook roda "a cada mensagem"; o `.claude/settings.json` commitado não tem `refreshInterval`.
- O formato `subagents/agent-<id>.meta.json` é interno do Claude Code (2.1.358), sem documentação: pode mudar e a barra voltaria a mostrar só o modelo principal. Com alias na chamada, a barra mostra `Haiku` sem versão.
- Latência da v3.9: sem subagente ativo, igual à `master`; com 200 metas antigos + 2 ativos, +45 a +80 ms por refresh (acima do orçamento de +50 ms do plano no pior caso; aceito porque só custa enquanto há subagente ativo).
- Sobraram dois diretórios temporários de verificação do `.sh` que uma checagem de segurança não me deixou apagar no mesmo comando: `/tmp/tmp.NHRWUmxEOC` , `/tmp/tmp.WOyBTmVttc` e `/tmp/tmp.GHJ51dsppO` (caminhos do Git Bash).
- Fallback jq do `statusline-monitor.sh` (resolução do gatilho, thresholds) nunca rodou: `jq` não está instalado nesta máquina.
- A flag `--autocompact` da linha de comando não é visível para o status line; só `/autocompact`, settings e a variável de ambiente.
- Menores da revisão final da v3.8, adiados: `CLAUDE_CODE_AUTO_COMPACT_WINDOW` é interpretada com as regras das settings (na doc, um número solto na env var são tokens, com piso de 100k); um valor inválido em outra chave numérica do `monitor-config.json` faz `context_thresholds_pct` cair no default; `autocompact_buffer_tokens` negativo é aceito; a regra de rearme não cobre menor threshold < 25 nem queda em dois passos (96 → 55 → 30); o teste de settings malformado só quebra o último arquivo lido; no fallback jq, `jq.exe` nativo no Git Bash emite CRLF e um buffer não inteiro quebra a aritmética.
- A folga de 33K é a mesma para modelos 200K (gatilho 167K) sem confirmação de que eles compactam aí; a barra pode passar de 100% nesses modelos.
- Pester 5.7.1 mora no OneDrive como placeholder: com o cliente OneDrive fechado, `Import-Module Pester` falha. Foi aberto nesta sessão (`OneDrive.exe /background`) e segue aberto.

---
Last updated: 2026-12-31T16:34:00Z
Generated by Claude Code Token Monitor (manual)
