---
trigger: manual
saved_at: 2026-12-31T14:52:49Z
---

# Context -- token_monitor

> Saved at: 2026-12-31T14:52:49Z
> Trigger: manual

## Git Log (last 15)
```
afb3bb9 docs: v3.8 ÔÇö context measured against the auto-compact trigger, configurable thresholds
8b64fa0 feat(sh): auto-compact trigger, configurable thresholds and re-arm in the bash installer
d52ca1a feat: configurable context thresholds, re-armed after a compaction
27998d7 feat: measure context against Claude Code's auto-compact trigger
58f6137 docs: v3.8 addendum ÔÇö configurable context thresholds
111abb5 docs: implementation plan for v3.8 autocompact window
ac9fcf3 docs: design for v3.8 ÔÇö measure context against the autocompact trigger
4048df9 feat: v3.7 ÔÇö weekly rate-limit alert and monitor-only install mode
ce388a4 feat: v3.6 ÔÇö CONTEXT.md gets real content at thresholds, not placeholders
0c14be0 fix: kill the mojibake and locale-dependent cost bugs
c8f5b93 docs: refresh CONTEXT.md for v3.5 and document test isolation rules
e9dcb67 fix: repair test suite and cover the used/total token counter (v3.5)
ce6dc0c chore: drop accidentally committed worktree gitlink, ignore .claude/worktrees/
269ec1b feat: show context window size alongside tokens used in status bar
26c0941 corre├º├úo de bugs
```

## Pending Changes
```
 .claude/hooks/statusline-monitor.ps1     | 22 +++++++++++++++------
 .claude/settings.json                    |  8 ++++----
 CLAUDE.md                                | 11 +++++++----
 CONTEXT.md                               |  6 ++++--
 README.md                                |  4 ++--
 install-v3.ps1                           | 22 +++++++++++++++------
 install-v3.sh                            | 34 +++++++++++++++++++++-----------
 tests/Invoke-AutocompactWindow.Tests.ps1 |  9 +++++----
 tests/Invoke-ThresholdLogic.Tests.ps1    | 24 +++++++++++++++++++++-
 tests/README.md                          |  2 +-
 tests/helpers/New-TestPayload.ps1        |  6 +++++-
 11 files changed, 105 insertions(+), 43 deletions(-)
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
 M install-v3.ps1
 M install-v3.sh
 M tests/Invoke-AutocompactWindow.Tests.ps1
 M tests/Invoke-ThresholdLogic.Tests.ps1
 M tests/README.md
 M tests/helpers/New-TestPayload.ps1
```

## Current Status

v3.8 implementada na branch `feat/v3.8-autocompact-window` (não mergeada, não pushada). Suíte: 181/181.

1. **Barra e thresholds medidos contra o gatilho de compactação** (`27998d7`): o denominador deixou de ser `context_window_size` (janela máxima do modelo, `/1000k` em Fable/Opus) e passou a ser a janela de autocompact do Claude Code menos `autocompact_buffer_tokens` (default 33000). Com `autoCompactWindow: 500000` no Fable a barra mostra `/467k`. A janela é resolvida a cada refresh: env var → managed → project-local → project → user settings, per-model antes do geral.
2. **Thresholds de contexto configuráveis** (`d52ca1a`): `context_thresholds_pct` no `monitor-config.json`, 1 a 3 inteiros de 1 a 100, default `[70, 85, 95]`. Estado virou um inteiro `firedPct` (no lugar de `t70`/`t85`/`t95`), trigger virou `threshold_<N>pct_used`, e os thresholds rearmam depois de uma compactação (`lastPct ≥ min` e `pct < min − 20`).
3. **Mesma lógica no `install-v3.sh`** (`8b64fa0`): caminho python validado à mão; fallback jq escrito mas não exercitado.
4. Docs: README, CLAUDE.md, tests/README.md.
5. **Correções da revisão final**: o rearme pós-compactação só vale dentro da mesma sessão (`session_id` gravado no state) — duas sessões no mesmo projeto rearmavam uma à outra; e `used_percentage` deixou de ser reescalado (desde o Claude Code 2.1.336 ele já é relativo à janela de autocompact). Suíte: 181/181.

## In Progress

- Pedido do usuário ainda aberto: **mostrar na barra o modelo do subagente** quando a tela de um subagente está aberta. Parado por falta de dado: o payload documentado do statusLine só descreve a sessão principal (`model` é sempre o da principal; `agent.name` só existe com `--agent`). Próximo passo é capturar o payload real com `dump-statusline.ps1` enquanto o usuário está na tela de um subagente e ver se `transcript_path`/`session_id` mudam. Se não mudarem, o script não tem como saber qual subagente está na tela.

## Technical Decisions

**Por que o gatilho e não a janela configurada:** o usuário decidiu "100% na barra = a compactação roda agora". O Claude Code compacta ~33K antes da janela de autocompact (observado: 400K → ~367K, 1M → ~967K; não documentado), então a barra mostra `/467k` para uma janela de 500K. A folga é config (`autocompact_buffer_tokens`) justamente por não ser documentada.

**Por que resolver a config a cada refresh em vez de cachear:** um `/autocompact` no meio da sessão precisa aparecer no refresh seguinte. Custo medido: +24 a +50 ms de mediana sobre ~400–480 ms (20 execuções, master vs branch).

**Por que `firedPct` em vez de `t70`/`t85`/`t95`:** nomes de estado presos a valores não sobrevivem a thresholds configuráveis. Um inteiro ("maior threshold já disparado") expressa a regra antiga inteira e continua correto se o usuário mudar a lista no meio da sessão.

**Por que os rótulos `ATN`/`WARN`/`CRIT` ficaram em 70/85/95 fixos:** são display, não gatilho de save, e com um único threshold configurado não há como mapear três rótulos.

**Por que existe `CLAUDE_MONITOR_MANAGED_SETTINGS`:** o plano isolava os testes redirecionando `ProgramFiles` no processo filho, mas o Windows reseta essa variável em todo processo (verificado com um probe). A variável é o único jeito de a suíte testar a precedência do managed settings sem escrever em `C:\Program Files`.

## Relevant Files

- `.claude/hooks/statusline-monitor.ps1` — `ConvertTo-ThresholdList`, `ConvertTo-WindowTokens`, `Get-ClaudeSettingsFiles`, `Resolve-CompactTrigger`; bloco de thresholds com `firedPct`
- `install-v3.ps1` / `install-v3.sh` — cópia embutida do hook, defaults de `autocompact_buffer_tokens` e `context_thresholds_pct`
- `tests/Invoke-AutocompactWindow.Tests.ps1` (novo), `tests/Invoke-ThresholdLogic.Tests.ps1` (migrado para `firedPct`)
- `docs/superpowers/specs/2026-12-02-autocompact-window-design.md` (com o adendo de 2026-12-31) e `docs/superpowers/plans/2026-12-02-autocompact-window.md`

## Next Steps

1. Usuário confirmar o que a barra mostra numa sessão real (Fable com `autoCompactWindow: 500000` deve dar `/467k`) e se a compactação acontece perto de 100%; ajustar `autocompact_buffer_tokens` se não.
2. Decidir merge da branch em `master`.
3. Exercitar o fallback jq do `statusline-monitor.sh` numa máquina com `jq`.
4. Dump do payload na tela de um subagente para destravar o item do modelo do subagente.

## Known Issues

- Fallback jq do `statusline-monitor.sh` (resolução do gatilho, thresholds) nunca rodou: `jq` não está instalado na máquina de desenvolvimento.
- A flag `--autocompact` da linha de comando não é visível para o status line; só `/autocompact`, settings e a variável de ambiente.
- Menores da revisão final, adiados: `CLAUDE_CODE_AUTO_COMPACT_WINDOW` é interpretada com as regras das settings (na doc, um número solto na env var são tokens, com piso de 100k); um valor inválido em outra chave numérica do `monitor-config.json` faz `context_thresholds_pct` cair no default; `autocompact_buffer_tokens` negativo é aceito; a regra de rearme não cobre menor threshold < 25 nem queda em dois passos (96 → 55 → 30); o teste de settings malformado só quebra o último arquivo lido; no fallback jq, `jq.exe` nativo no Git Bash emite CRLF e um buffer não inteiro quebra a aritmética.
- A folga de 33K é a mesma para modelos 200K (gatilho 167K) sem confirmação de que eles compactam aí; a barra pode passar de 100% nesses modelos.

---
Last updated: 2026-12-31T14:52:49Z
Generated by Claude Code Token Monitor (manual)
