# Claude Code Token Monitor

Sistema de monitoramento de tokens para Claude Code CLI com save-context automático.

---

## Funcionalidades

**Barra de status em tempo real**
- Porcentagem de uso do contexto medida contra o ponto em que o Claude Code **compacta a sessão**, não contra a janela máxima do modelo: 100% na barra = a compactação roda agora
- Barra de progresso colorida: verde → amarelo → vermelho
- Uso de rate limit nas últimas 5h e na semana, horário de reset, custo e modelo
- Com subagentes rodando, o modelo de cada um aparece ao lado do principal: `Fable 5.2 + 2x Haiku 5.5`

**Save-context automático — com conteúdo real, não placeholders**
- Dispara em 70%, 85% e 95% por default — você escolhe de 1 a 3 pontos em `context_thresholds_pct` (ex.: `[90, 95, 97]`, ou só `[93]`)
- Se o uso pular de 60% para 87%, dispara apenas em 85% (evita duplicatas)
- Depois de uma compactação os thresholds rearmam, então a segunda compactação da sessão também tem save
- Ao disparar, **o próprio Claude reescreve o `CONTEXT.md`** com o estado real da sessão: o que foi feito, o que ficou pela metade, as decisões e o porquê. Um script não consegue fazer isso — ele não vê a conversa
- Nada sobrescreve um `CONTEXT.md` bom com um vazio: as seções já preenchidas são preservadas nos saves seguintes
- Antes de compactação automática de sessão (pre-compact hook)
- Manualmente via `/save-context`
- Notificação visível no status bar quando o save é acionado e quando conclui

**Alertas de rate limit (5h e semanal)**
- Ao atingir um limite configurável (default **96%**) do rate limit de 5h, atualiza o `CONTEXT.md` e força Claude a avisar você e perguntar se quer agendar um reinício automático, sugerindo o horário do próximo reset
- Ao atingir o mesmo limite (default **96%**) do rate limit **semanal**, atualiza o `CONTEXT.md` e força Claude a avisar você com a data/hora em que a janela renova — sem pergunta de reinício, porque o reset fica dias à frente
- Cada alerta é configurável separadamente via `monitor-config.json` (liga/desliga e ajusta o percentual)
- Nenhum dos dois repete dentro da mesma janela — só rearmam quando uma nova janela realmente começa

**Modo monitor-only**
- O instalador pergunta se você quer os hooks de `CONTEXT.md`. Respondendo não (ou passando `-NoHooks` / `--no-hooks`), só a barra de status é instalada — útil em projetos onde você quer ver os números sem a máquina de save-context

**Porcentagem precisa**
- O denominador é o **gatilho de compactação**: a janela de autocompact do Claude Code menos uma folga (`autocompact_buffer_tokens`, default 33000). O payload do status line só traz a janela máxima do modelo (`context_window_size`, 1M em Fable/Opus), e o Claude Code compacta muito antes — em modelos 1M, `auto` = 400K. Medir contra 1M deixava a barra em `/1000k` e os thresholds inalcançáveis
- A janela de autocompact é resolvida a cada refresh, na mesma ordem do Claude Code: `CLAUDE_CODE_AUTO_COMPACT_WINDOW` → managed settings → `.claude/settings.local.json` → `.claude/settings.json` → `~/.claude/settings.json`. Em cada arquivo, `modelSettings.<model id>.autoCompactWindow` (o que `/autocompact` grava) vence o `autoCompactWindow` geral. Sem valor, ou com `auto`: 400K em modelos 1M, a janela inteira nos demais. `autoCompactEnabled: false` = janela inteira, sem folga
- Um `/autocompact` no meio da sessão aparece na barra no refresh seguinte
- Usa `Max(calcPct, apiPct)`, os dois sobre o gatilho:
  - `calcPct = ceil((total_input_tokens + total_output_tokens) / gatilho × 100)`
  - `apiPct` = contagem do próprio Claude Code: `current_usage` sobre o gatilho; sem `current_usage`, o `used_percentage` do payload como veio (desde o Claude Code 2.1.336 ele já é relativo à janela de autocompact)
- Limitação: a flag `--autocompact` da linha de comando não é visível para o status line. Use `/autocompact`, settings ou a variável de ambiente

**Sem dependências extras**
- Windows: PowerShell 5.1+ (nativo)
- Linux/macOS: bash + python3 (padrão em qualquer distro) ou jq

---

## Instalação

Execute na raiz do projeto onde o Claude Code é usado:

**Windows (PowerShell):**
```powershell
powershell -ExecutionPolicy Bypass -File install-v3.ps1
# só a barra de status, sem hooks de CONTEXT.md:
powershell -ExecutionPolicy Bypass -File install-v3.ps1 -NoHooks
```

**Linux / macOS:**
```bash
bash install-v3.sh
# só a barra de status, sem hooks de CONTEXT.md:
bash install-v3.sh --no-hooks
```

A primeira pergunta do installer é o **modo**: instalar os hooks de `CONTEXT.md` (`[Y/n]`) ou só a barra de status. Em execução não-interativa a resposta é sim; `-NoHooks` / `--no-hooks` força o modo monitor-only sem perguntar.

O installer completo:
1. Remove versões anteriores (arquivos antigos de hooks, state file)
2. Cria `.claude/hooks/` e `.claude/commands/`
3. Escreve os scripts de hook
4. Instala o slash command `/save-context`
5. Escreve `.claude/settings.json`
6. Atualiza o `.gitignore` com os arquivos de runtime
7. **Pergunta** se pode adicionar ao `CLAUDE.md` do projeto uma linha apontando para o `CONTEXT.md`

No modo **monitor-only** ficam só os passos 1, 2, 3, 5 e 6 — e cada um faz menos: só `statusline-monitor.ps1`/`.sh` e `post-worktree-sync.ps1`/`.sh` são escritos (este último leva a barra de status para worktrees criadas com `EnterWorktree`, por isso fica), `settings.json` recebe o `statusLine` e só o hook `PostToolUse` do worktree sync, o `.gitignore` recebe só `threshold-state.json`/`usage-log.json`, e os três `save_on_*` do `monitor-config.json` são gravados como `false`. Se antes havia uma instalação completa, os hooks de contexto (`save-context`, `pre-compact`, `stop-hook`), o slash command e as entradas correspondentes em `settings.json.hooks` são removidos — entradas de hooks que não são nossas ficam intactas. Rodar o installer de novo e responder sim reativa tudo.

Mesmo com um `save_on_*` ligado à mão, o statusline só dispara save/alerta se `save-context.ps1`/`.sh` existir ao lado dele — numa instalação monitor-only não existe, então nada é spawnado e nenhum marcador fica órfão.

O passo 7 pergunta porque o `CLAUDE.md` é seu. Mas vale aceitar: `CONTEXT.md` não é uma convenção que o Claude Code conheça — sem essa linha, o arquivo é gerado e nunca lido. Se você recusar, o instalador mostra a linha para você adicionar manualmente depois. Em execução não-interativa (sem TTY, ou com `-NoClaudeMdPrompt` no Windows / `NO_CLAUDE_MD_PROMPT=1` no Unix) o passo é pulado sem alterar nada.

Reiniciar o Claude Code após instalar.

---

## Estrutura instalada

```
seu-projeto/
├── CONTEXT.md                      ← Gerado/atualizado automaticamente
├── .claude/
│   ├── settings.json               ← statusLine + hooks (versionado)
│   ├── monitor-config.json         ← Campos do display + flags save_on_* (editável)
│   ├── threshold-state.json        ← Estado dos thresholds (runtime, gitignore)
│   ├── context-saves.log           ← Log de saves (runtime, gitignore)
│   ├── save-done.txt               ← Marcador temporário de conclusão de save (runtime)
│   ├── pending-5h-alert.json       ← Marcador do alerta de 5h pendente (runtime, gitignore)
│   ├── pending-weekly-alert.json   ← Marcador do alerta semanal pendente (runtime, gitignore)
│   ├── pending-context-save.json   ← Marcador do save de contexto pendente (runtime, gitignore)
│   ├── commands/
│   │   └── save-context.md         ← Slash command /save-context
│   └── hooks/
│       ├── statusline-monitor.ps1  ← Status bar + thresholds de contexto + 5h + semanal (Windows)
│       ├── statusline-monitor.sh   ← Status bar + thresholds de contexto + 5h + semanal (Unix)
│       ├── save-context.ps1/.sh    ← Snapshot de git + preserve das seções de prosa
│       ├── pre-compact.ps1/.sh     ← Hook pré-compactação
│       └── stop-hook.ps1/.sh       ← Faz Claude escrever o CONTEXT.md / relaia os alertas de rate limit
```

---

## Display

```
token_monitor (master) | ATN [###############-----] 73% (340k/467k) | 5h: 45%  reset 14:30 | Week: 12% | $0.042 | Claude Sonnet 4.6
```

| Campo | Chave config | Descrição |
|-------|-------------|-----------|
| `repo` | `show_repo` | Nome do repositório git |
| `(branch)` | `show_branch` | Branch atual |
| `FREE/OK/ATN/WARN/CRIT [bar] pct% (usados/total)` | `show_context` | Nível de alerta, barra, % até a compactação e tokens usados/gatilho de compactação |
| `5h: X%` | `show_5h` | Uso do rate limit de 5h |
| `reset HH:MM` | `show_reset` | Horário de reset do rate limit |
| `Week: X%` | `show_week` | Uso do rate limit semanal |
| `$X.XXX` | `show_cost` | Custo total da sessão (relevante para planos de API) |
| `model` | `show_model` | Modelo da sessão principal e, enquanto houver subagentes rodando, o modelo deles (`Fable 5.2 + Haiku 5.5`) |

### Modelos dos subagentes

O Claude Code só informa ao status line o modelo da sessão principal. Para mostrar os subagentes, o monitor lê os arquivos que o próprio Claude Code grava para cada um, ao lado do transcript da sessão (`<sessão>/subagents/agent-<id>.meta.json`):

- Aparecem os subagentes **ainda rodando**: sem `finished: true` no arquivo e com atividade nos últimos 15 minutos (um subagente interrompido nunca é marcado como terminado; a janela de 15 minutos tira ele da barra).
- Vários subagentes no mesmo modelo são agrupados: `2x Haiku 5.5`. Um subagente no mesmo modelo da sessão principal aparece como `Fable 5.2 + Fable 5.2`.
- O nome vem do que foi pedido na chamada: um subagente lançado com o alias `haiku` aparece como `Haiku`, sem versão.
- O instalador grava `"refreshInterval": 10` no `statusLine`. Sem isso a barra só é redesenhada em eventos da sessão principal, e fica parada justamente enquanto ela espera os subagentes. O custo é uma execução do hook a cada 10 segundos.
- Esse formato de arquivo é interno do Claude Code, sem documentação. Se mudar numa versão futura, a barra volta a mostrar só o modelo principal — não quebra.
- No `statusline-monitor.sh` isso depende de `python3`; no fallback `jq` aparece só o modelo principal.

---

## Configuração do display

O arquivo `.claude/monitor-config.json` controla quais campos aparecem na barra de status e as flags das features de save/alerta. É criado automaticamente pelo instalador com todos os campos habilitados.

```json
{
  "show_repo":    true,
  "show_branch":  true,
  "show_context": true,
  "show_5h":      true,
  "show_reset":   true,
  "show_week":    true,
  "show_cost":    true,
  "show_model":   true,
  "save_on_context_threshold":       true,
  "save_on_5h_threshold":            true,
  "rate_limit_5h_threshold_pct":     96,
  "save_on_weekly_threshold":        true,
  "rate_limit_weekly_threshold_pct": 96,
  "autocompact_buffer_tokens":       33000,
  "context_thresholds_pct":          [70, 85, 95]
}
```

| Chave | Efeito |
|---|---|
| `save_on_context_threshold` | Liga/desliga o save de `CONTEXT.md` nos thresholds de contexto |
| `context_thresholds_pct` | Em quais porcentagens o save de contexto dispara: de 1 a 3 inteiros entre 1 e 100, ex. `[90, 95, 97]` ou `[93]` (um número solto também vale). Valores inválidos são ignorados; com mais de 3, ficam os 3 maiores; sem nenhum válido, vale `[70, 85, 95]` |
| `autocompact_buffer_tokens` | Folga entre a janela de autocompact e o ponto em que a compactação realmente roda (default `33000`). Se a barra passar de 100% sem compactar, diminua; se compactar antes de 100%, aumente |
| `save_on_5h_threshold` / `rate_limit_5h_threshold_pct` | Liga/desliga o alerta de 5h e define o percentual |
| `save_on_weekly_threshold` / `rate_limit_weekly_threshold_pct` | Liga/desliga o alerta semanal e define o percentual |

Basta editar o arquivo e salvar — a mudança entra em vigor na próxima mensagem, sem reiniciar o Claude Code. Reinstalar não sobrescreve os campos de display nem `context_thresholds_pct` / `autocompact_buffer_tokens`; os três `save_on_*` são regravados de acordo com o modo escolhido (`true` na instalação completa, `false` no monitor-only) — se você desligou um deles à mão, reinstalar liga de volta.

Quando um save é acionado, uma linha extra aparece acima da barra:

```
Context at 86% - asking Claude to write CONTEXT.md (trigger: threshold_85pct_used)...
```

Na mensagem seguinte, após a conclusão do snapshot:

```
CONTEXT.md saved at 14:22:07
```

---

## Quem escreve o CONTEXT.md

Esta é a parte que mais gera confusão, então vale explicitar.

Um hook é um script (PowerShell ou bash). Ele consegue rodar `git log`, `git diff` e `git status` — e é só isso que ele sabe sobre o seu projeto. Ele **não tem acesso à conversa**, então nunca vai conseguir escrever "implementei o parser de seções, faltou cobrir o caso de fence aninhado". Até a v3.5 o monitor tentava mesmo assim, e o resultado eram seções assim:

```markdown
## In Progress
[What was being developed - be specific: which file, which feature, where you stopped]
```

A v3.6 separa as responsabilidades:

| Quem | Escreve o quê | Quando |
|---|---|---|
| `save-context.ps1`/`.sh` | Blocos de git + timestamps | Imediatamente, em background |
| **Claude** | Seções de prosa (o que importa) | No fim do turno, via `Stop` hook |

Ao cruzar um threshold, o statusline deixa um marcador (`.claude/pending-context-save.json`). No fim do turno, o `Stop` hook lê esse marcador e responde ao Claude Code com `decision:block` — o que impede Claude de encerrar antes de reescrever o `CONTEXT.md` de verdade. É o mesmo mecanismo do alerta de 5h.

**O que isso garante e o que não garante:**

- ✅ As seções de prosa param de sair vazias
- ✅ Um `CONTEXT.md` bom nunca é sobrescrito por um vazio (modo preserve)
- ⚠️ Sem turno, sem save: se você cruzar o threshold e fechar o terminal, o save acontece na próxima vez que você mandar uma mensagem
- ⚠️ Na compactação automática ainda sai só o esqueleto — quando ela começa, não há turno disponível. O threshold de 95% dispara antes, então na prática já existe um arquivo bom
- ⚠️ `decision:block` injeta uma instrução, não executa código. Na prática funciona; o snapshot de git em background é a rede de segurança

---

## Como o threshold funciona

O estado dos thresholds é persistido em `.claude/threshold-state.json`. A cada mensagem:

1. Calcula `pct = Max(calcPct, apiPct)` contra o gatilho de compactação
2. Lê os thresholds de `context_thresholds_pct` (default `70, 85, 95`)
3. Pega o threshold mais alto que `pct` já alcançou (≥). Se ele for maior que `firedPct` — o maior threshold já disparado neste ciclo — dispara e grava `firedPct`
4. Zera `firedPct` (rearma tudo) em dois casos: nova sessão (`pct` abaixo de 5% após ter sido > 20%) ou compactação (`pct` cai para mais de 20 pontos abaixo do menor threshold, vindo de cima dele — com o default, de ≥ 70% para < 50%). O estado é guardado por sessão (`sessions.<session_id>` no `threshold-state.json`): duas sessões abertas no mesmo projeto não zeram nem redisparam os thresholds uma da outra

**Exemplo de pulo de boundary:**
```
lastPct=65%  →  pct=87%
→ Dispara threshold_85pct_used
→ Grava firedPct=85 (70% não dispara separadamente)
```

Os rótulos `ATN` / `WARN` / `CRIT` e as cores da barra continuam em 70/85/95 fixos: são display, não gatilho de save.

---

## Alertas de rate limit (5h e semanal)

Diferente dos thresholds de contexto, os rate limits de 5h e semanal não são apenas exibidos — quando cruzam o limite configurado, eles **interrompem o fluxo normal** para avisar você.

**Como funciona:**

1. `statusline-monitor.ps1`/`.sh` (o único ponto com acesso aos dados de `rate_limits` do payload) detecta `5h% >= rate_limit_5h_threshold_pct`, roda o snapshot de git (trigger `threshold_5h_ratelimit`) e escreve `.claude/pending-5h-alert.json`
2. No fim do turno atual, o hook `Stop` (`stop-hook.ps1`/`.sh`) lê esse marcador e responde ao Claude Code com `{"decision": "block", "reason": "..."}` — isso é o que força Claude a continuar em vez de encerrar normalmente
3. Claude atualiza o `CONTEXT.md` com o estado real, relaia o aviso para você e pergunta se quer agendar um reinício automático, sugerindo o horário do próximo reset
4. O marcador é apagado no consumo — o alerta não se repete dentro da mesma janela de 5h. Uma nova janela (detectada pela mudança do horário de reset) rearma o alerta

O alerta **semanal** segue o mesmo caminho com `seven_day.used_percentage`, trigger `threshold_weekly_ratelimit`, marcador `.claude/pending-weekly-alert.json` e o estado `tWeek`/`lastWeekResetsAt`. Duas diferenças de propósito: o `resetStr` traz data e hora (`dd/MM HH:mm`), porque o reset fica dias à frente; e o `reason` não pergunta sobre agendar reinício — só avisa quando a janela renova, para você decidir como distribuir o trabalho restante.

**Por que via `Stop` hook e não pela barra de status?** A barra de status (`statusLine`) só é renderizada no terminal — o texto nunca chega ao modelo. O hook `Stop` é o oposto: seu stdout é lido de volta pelo Claude Code e injetado na conversa. Por isso a detecção acontece num hook e o aviso é entregue pelo outro.

**Agendar o reinício** é conversacional — não é automatizado por script. Se você confirmar, é o próprio Claude quem cuida disso na hora (por exemplo com `/schedule` ou lembrando você de rodar `claude remote-control` no horário sugerido).

---

## CONTEXT.md gerado

```markdown
---
trigger: threshold_85pct_used
saved_at: 2026-06-25T14:22:10Z
---

# Context -- meu-projeto

> Saved at: 2026-06-25T14:22:10Z
> Trigger: threshold_85pct_used

## Git Log (last 15)
...

## Pending Changes
...

## Git Status
...

## Current Status
[O que está funcionando e concluído nesta sessão]

## In Progress
[O que estava sendo desenvolvido — arquivo, feature, onde parou]

## Technical Decisions
[Escolhas de arquitetura e POR QUÊ]

## Relevant Files
[Arquivos mais importantes desta sessão, um por linha]

## Next Steps
1. [Ação concreta e específica]
2. ...

## Known Issues
[Bugs, débitos técnicos, limitações]
```

Os colchetes acima são só o esqueleto. Ao cruzar um threshold, é Claude quem preenche essas seções com o conteúdo real da sessão — ver [Quem escreve o CONTEXT.md](#quem-escreve-o-contextmd).

Os títulos de seção são em inglês de propósito: o modo preserve casa por nome exato para saber o que manter. Se você renomear uma seção, o texto dela é perdido no save seguinte.

Triggers possíveis: `threshold_<N>pct_used` (`N` = threshold de contexto que disparou, ex. `threshold_85pct_used`), `threshold_5h_ratelimit`, `threshold_weekly_ratelimit`, `pre_compact`, `manual`.

---

## Diagnóstico

Para inspecionar o payload bruto que o Claude Code envia ao hook:

```powershell
# Windows: copie dump-statusline.ps1 para .claude/hooks/ e configure temporariamente em settings.json:
# "statusLine": { "type": "command", "command": "powershell -NoProfile -File \".claude\\hooks\\dump-statusline.ps1\"" }
# O payload fica salvo em .claude/statusline-dump.json
```

Útil para verificar os campos disponíveis (`budget_tokens`, `used_percentage`, `cache_creation_input_tokens`, etc.) e confirmar que o cálculo está correto.

Para testar o alerta de 5h isoladamente, sem esperar o rate limit real subir: crie `.claude/pending-5h-alert.json` com `{"pct5h":97,"threshold":96,"resetsAt":0,"resetStr":"HH:MM"}` e rode `stop-hook.ps1`/`.sh` manualmente — deve imprimir `{"decision":"block","reason":"..."}` e apagar o arquivo. Para o semanal, o marcador é `.claude/pending-weekly-alert.json` com `{"pctWeek":97,"threshold":96,"resetsAt":0,"resetStr":"dd/MM HH:MM"}`.

---

## Troubleshooting

**Monitor não aparece no rodapé**
- Confirme que `.claude/settings.json` tem a chave `statusLine`
- Reinicie o Claude Code após instalar

**CONTEXT.md não é gerado ao atingir threshold**
- Verifique `.claude/context-saves.log` para confirmar se o save foi executado
- No Windows, confirme que a ExecutionPolicy permite executar scripts PowerShell

**CONTEXT.md sai com as seções de prosa vazias (`[entre colchetes]`)**
- Esse era o comportamento até a v3.5. Se ainda acontece na v3.6, o `Stop` hook não está rodando: confirme que `.claude/settings.json` tem a entrada `hooks.Stop` apontando para `stop-hook.ps1`/`.sh`
- Confirme que `.claude/pending-context-save.json` está sendo criado ao cruzar o threshold. Se não é criado, o problema está no statusline; se é criado e nunca some, o problema está no `Stop` hook
- Lembre que o save só acontece no fim de um turno: se você cruzou o threshold e não mandou mais nenhuma mensagem, ele fica pendente
- No `.sh`, o modo preserve depende de `python3`. Sem ele, o fallback reescreve o arquivo com placeholders

**CONTEXT.md está bom mas Claude parece nunca lê-lo**
- `CONTEXT.md` não é convenção do Claude Code — nada o abre automaticamente. É preciso uma linha no `CLAUDE.md` do projeto mandando ler
- O instalador oferece adicionar essa linha (passo 7) e pergunta antes. Se você recusou, adicione manualmente

**Porcentagem diferente do indicador interno do Claude Code**
- É esperado desde a v3.8: o indicador do Claude Code mede contra a janela máxima do modelo; o monitor mede contra o ponto de compactação, que vem antes
- Se ainda houver dúvida, execute o dump-statusline para ver os campos do payload

**A barra passa de 100% e nada compacta (ou compacta antes de 100%)**
- A folga entre a janela de autocompact e o gatilho real não é documentada pelo Claude Code; o default de 33000 vem de observação. Ajuste `autocompact_buffer_tokens` em `monitor-config.json`
- Se você iniciou o Claude Code com `--autocompact`, o status line não enxerga a flag — configure por `/autocompact` ou settings
- Com `autoCompactEnabled: false`, 100% é o limite duro do modelo

**Alerta de 5h / semanal não dispara**
- Confirme `save_on_5h_threshold: true` (ou `save_on_weekly_threshold: true`) em `monitor-config.json` — uma instalação monitor-only grava os três `save_on_*` como `false`
- Confirme que `rate_limit_5h_threshold_pct` / `rate_limit_weekly_threshold_pct` está de fato abaixo do uso atual
- Se já disparou nesta janela, `threshold-state.json` tem `t5h: true` / `tWeek: true` — só rearma quando o horário de reset muda

**Save de contexto não dispara nos thresholds**
- Confirme `save_on_context_threshold: true` em `monitor-config.json`; reinstalar em modo completo liga de volta
- Confira `context_thresholds_pct`: valores fora de 1–100 são ignorados
- Se já disparou neste ciclo, `threshold-state.json` tem `firedPct` igual ao threshold em `sessions.<id da sessão>` — só rearma em nova sessão ou depois de uma compactação

**Modelo do subagente não aparece**
- Confirme que `.claude/settings.json` tem `"refreshInterval": 10` dentro de `statusLine` (reinstale para gravar). Sem ele a barra não atualiza enquanto a sessão principal espera
- Confirme `show_model: true` em `monitor-config.json`
- O subagente só aparece enquanto roda; um que terminou some no refresh seguinte

**Reinstalar / atualizar**
```powershell
# Windows
powershell -ExecutionPolicy Bypass -File install-v3.ps1
```
O installer remove o `threshold-state.json` existente, então os thresholds disparam do zero após reinstalar.

---

## Plataformas

| Plataforma | Requisitos |
|------------|------------|
| Windows | PowerShell 5.1+ (nativo no Windows 10/11) |
| Linux / macOS | bash + python3 **ou** bash + jq |
| Claude Code | Qualquer versão com suporte a `statusLine` e hooks `PreCompact`/`Stop` |

---

**Versão**: 3.6
**Plataformas**: Windows (PowerShell), Linux/macOS (bash)
