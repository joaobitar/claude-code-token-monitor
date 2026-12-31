# Claude Code Token Monitor — CLAUDE.md

## O que é este projeto

Sistema de monitoramento de tokens para Claude Code CLI. Instala hooks que:
1. Exibem uma barra de status em tempo real no rodapé do Claude Code
2. Salvam `CONTEXT.md` automaticamente em thresholds configuráveis (default 70%, 85% e 95%) do caminho até a compactação automática
3. Salvam `CONTEXT.md` antes de compactação automática de sessão (pre-compact hook)
4. Disponibilizam o slash command `/save-context` para save manual
5. Ao cruzar um limite configurável (default 96%) do rate limit de 5h, salvam `CONTEXT.md` e forçam Claude a avisar o usuário e perguntar sobre agendar reinício automático (Stop hook)
6. Ao cruzar um limite configurável (default 96%) do rate limit semanal, salvam `CONTEXT.md` e forçam Claude a avisar o usuário com a data/hora em que a janela renova (Stop hook, sem pergunta de reinício)

**Versão atual**: 3.9 — o segmento de modelo da barra mostra também os modelos dos **subagentes rodando** (`Fable 5.2 + 2x Haiku 5.5`), lidos dos `agent-<id>.meta.json` que o Claude Code grava ao lado do transcript da sessão; e os instaladores gravam `"refreshInterval": 10` no `statusLine`, porque a barra só reexecuta em eventos da sessão principal. Suíte foi de 181 para 203 testes.

**Versão anterior**: 3.8 — a barra e os thresholds de contexto passam a ser medidos contra o **gatilho de compactação automática** do Claude Code (janela de autocompact resolvida a cada refresh a partir de env var e settings, menos `autocompact_buffer_tokens`), não contra `context_window_size`; os thresholds viram configuráveis (`context_thresholds_pct`, 1 a 3 valores, default `[70, 85, 95]`); o estado `t70`/`t85`/`t95` vira um inteiro `firedPct`; e os thresholds rearmam depois de uma compactação. Suíte foi de 131 para 181 testes.

---

## Estrutura do projeto

```
token_monitor/
├── install-v3.ps1                    ← Instalador Windows (escreve todos os arquivos abaixo)
├── install-v3.sh                     ← Instalador Linux/macOS
├── README.md                         ← Documentação completa
├── CONTEXT.md                        ← Estado atual do projeto (gerado/atualizado)
├── dump-statusline.ps1               ← Diagnóstico: despeja payload bruto do statusLine
├── dump-hook.ps1                     ← Diagnóstico: despeja payload bruto de Stop hook
└── .claude/
    ├── settings.json                 ← statusLine + hooks (versionado)
    ├── threshold-state.json          ← Estado runtime dos thresholds (gitignored)
    ├── context-saves.log             ← Log de saves (gitignored)
    ├── save-done.txt                 ← Marcador temporário de conclusão de save (runtime)
    ├── pending-5h-alert.json         ← Marcador runtime: alerta de 5h pendente pro stop-hook.ps1 consumir (gitignored)
    ├── pending-context-save.json     ← Marcador runtime: threshold de contexto cruzado, stop-hook.ps1 consome (gitignored)
    ├── pending-weekly-alert.json     ← Marcador runtime: alerta semanal pendente pro stop-hook.ps1 consumir (gitignored)
    ├── monitor-config.json           ← Configuração de campos do display (editável pelo usuário)
    ├── hooks/
    │   ├── statusline-monitor.ps1   ← Status bar + thresholds de contexto + 5h + semanal (ponto central)
    │   ├── save-context.ps1         ← Snapshot de git + preserve das seções de prosa do CONTEXT.md
    │   ├── pre-compact.ps1          ← Hook PreCompact
    │   └── stop-hook.ps1            ← Hook Stop — converte os marcadores em decision:block pro modelo
    └── commands/
        └── save-context.md          ← Slash command /save-context
```

**Importante**: os arquivos em `.claude/hooks/` e `.claude/commands/` são gerados pelos instaladores (`install-v3.ps1` / `install-v3.sh`). A fonte-da-verdade é o instalador — ao editar hooks, edite o instalador E o arquivo de hook simultaneamente.

---

## Arquitetura e decisões técnicas

### Fluxo de execução

```
Claude Code (a cada mensagem)
  → statusline-monitor.ps1 (stdin: JSON payload)
      ├── Resolve o gatilho de compactação (janela de autocompact − autocompact_buffer_tokens)
      ├── Calcula pct = ceil((total_input_tokens + total_output_tokens) / gatilho × 100)
      ├── Verifica thresholds de contexto (context_thresholds_pct, default 70/85/95%) vs threshold-state.json
      │     └── Se cruzado → Start-Process save-context.ps1 (background, só snapshot git) +
      │         escreve .claude/pending-context-save.json
      ├── Verifica threshold de rate limit 5h (default 96%, configurável) vs pct5h do payload
      │     └── Se cruzado → Start-Process save-context.ps1 (background) +
      │         escreve .claude/pending-5h-alert.json
      ├── Verifica threshold de rate limit semanal (default 96%, configurável) vs pctWeek do payload
      │     └── Se cruzado → Start-Process save-context.ps1 (background) +
      │         escreve .claude/pending-weekly-alert.json
      └── Imprime status bar no stdout
      (cada um dos três blocos acima é desligado pela sua chave save_on_* no monitor-config.json;
       no modo monitor-only as três são false e só a barra é impressa)

Claude Code (PreCompact)
  → pre-compact.ps1
      └── Chama save-context.ps1 diretamente (preserve: só atualiza os blocos de git)

Claude Code (Stop — a cada vez que Claude terminaria o turno)
  → stop-hook.ps1
      ├── Se .claude/pending-context-save.json existe → consome, apaga, e manda
      │     Claude reescrever o CONTEXT.md com o estado real da sessão
      ├── Se .claude/pending-5h-alert.json existe → consome, apaga, e manda avisar
      │     o usuário e perguntar sobre agendar reinício
      ├── Se .claude/pending-weekly-alert.json existe → consome, apaga, e manda avisar
      │     o usuário com a data/hora em que a janela semanal renova (sem pergunta de reinício)
      ├── Se algum marcador existia → responde {"decision":"block","reason":"..."}
      │     no stdout (os reasons são concatenados se mais de um disparar)
      └── Senão → exit 0 normal

Claude Code (/save-context)
  → Claude executa o slash command (salvo em .claude/commands/save-context.md)
      └── Claude gera CONTEXT.md com conteúdo real (não apenas placeholders)
```

### Regras de threshold (contexto: `context_thresholds_pct`, default 70/85/95%)

- Os thresholds vêm de `monitor-config.json` → `context_thresholds_pct`: lista (ou número solto) com 1 a 3 inteiros de 1 a 100. `ConvertTo-ThresholdList` normaliza: descarta inválidos e `bool`, colapsa duplicatas, ordena, fica com os 3 maiores; se não sobra nada, vale `70, 85, 95`
- Estado persistido em `.claude/threshold-state.json`, **por sessão**: `sessions.<session_id>` = `{firedPct, lastPct, seenAt}` (`_` quando o payload não traz `session_id`). `firedPct` é um inteiro = maior threshold já disparado no ciclo (`0` = nenhum). O arquivo é por projeto, e duas sessões abertas no mesmo projeto não podem zerar nem redisparar uma à outra — com o `refreshInterval` da v3.9 isso viraria um save de `CONTEXT.md` a cada 10 s. Os campos de rate limit (`t5h`, `tWeek`, ...) continuam globais: rate limit é da conta. Sessões não vistas há 30 dias são removidas do arquivo. Um arquivo pré-v3.9 (`firedPct`/`lastPct` no topo) vira o estado da sessão que o ler primeiro. Não existem mais `t70`/`t85`/`t95`; um state file antigo é lido como `firedPct = 0` (no máximo um save repetido após o upgrade)
- Dispara quando o maior threshold `≤ pct` é maior que `firedPct`. Isso é a regra antiga ("dispara o mais alto cruzado, marca os menores como feitos") com um número só: 60% → 87% dispara apenas o 85
- `firedPct` volta a `0` em dois casos: **nova sessão** (`lastPct > 20` e `pct < 5`) e **compactação** (`lastPct ≥ min` e `pct < min − 20`, `min` = menor threshold; no default, de ≥ 70% para < 50%). O segundo existe porque uma sessão longa compacta mais de uma vez e cada ciclo precisa do seu save; subir `/autocompact` no meio da sessão cai na mesma regra, corretamente
- O trigger é `threshold_<N>pct_used` e o marcador leva `threshold = N`. `stop-hook.ps1` e `save-context.ps1` tratam os dois como texto livre — não criem lista fixa de nomes
- Os rótulos `ATN`/`WARN`/`CRIT` e o gradiente da barra continuam em 70/85/95 **fixos de propósito**: são display, não gatilho de save
- Em reinstall, o state file é deletado → todos os thresholds disparam do zero
- Ao disparar, faz **duas** coisas: roda `save-context.ps1` em background (snapshot de git garantido) e escreve `.claude/pending-context-save.json` com `{pct, threshold, trigger, createdAt}` — é esse marcador que faz o `stop-hook.ps1` obrigar Claude a escrever a prosa. Ver "Quem escreve o CONTEXT.md" abaixo.
- Se o marcador continuar em disco por mais de 1h (turno nunca terminou), a próxima invocação do statusline o apaga — evita um alerta disparar fora de contexto muito depois.

### Quem escreve o CONTEXT.md (a decisão central da v3.6)

**O problema**: `save-context.ps1` é PowerShell. Não tem acesso ao transcript da conversa. Ele só consegue preencher os blocos de git (`Git Log`, `Pending Changes`, `Git Status`); as seções de prosa (`Current Status`, `In Progress`, `Technical Decisions`, `Relevant Files`, `Next Steps`, `Known Issues`) saíam sempre como placeholders `[entre colchetes]`. Pior: como o script escrevia com `-Force`, um `CONTEXT.md` bom escrito por Claude era destruído no threshold seguinte. Nos momentos que mais importam (95%, pre-compact, rate limit 5h) a feature entregava um esqueleto inútil.

**A solução**: separar as responsabilidades por quem tem a informação.

| Quem | O que pode escrever | Como é acionado |
|---|---|---|
| `save-context.ps1` | Blocos de git + timestamps | Direto (pre-compact, background do threshold) |
| Claude na conversa | Seções de prosa | `decision:block` vindo do `stop-hook.ps1` |

`save-context.ps1` roda em **modo preserve**: lê o `CONTEXT.md` existente, extrai as seções `## Nome` (ignorando `##` dentro de blocos cercados por ```), e mantém o corpo de cada seção de prosa que não esteja vazia. "Vazia" = todas as linhas em branco ou no formato `[placeholder]` / `1. [placeholder]` / `- [placeholder]`. Links markdown (`[texto](url)`) e task items (`- [ ] item`) não casam, porque não terminam em `]`.

O contador de seções preservadas vai pro stdout e pro `context-saves.log` (`prose sections preserved: N`) — é o jeito rápido de ver se o preserve funcionou.

**Schema único**: os títulos de seção são em inglês tanto no script quanto no `/save-context`. Isso não é estética — o parser do preserve casa por nome, então divergência entre os dois caminhos faria a prosa ser perdida no próximo save. O conteúdo dentro das seções segue o idioma do projeto.

**Limitações conhecidas** (documentadas de propósito, não são bugs a "consertar" sem pensar):
- Sem turno, sem save: o Stop hook só roda quando Claude termina de responder. Threshold cruzado + usuário fecha o terminal = marcador fica esperando a próxima mensagem.
- PreCompact continua sem prosa: quando a compactação automática começa, não existe turno pra Claude escrever nada. O threshold de 95% dispara antes; o preserve garante que o pre-compact não destrua o que já foi escrito.
- `decision:block` injeta instrução, não executa código — é altíssima confiabilidade, não 100%. O snapshot de git em background é a rede de segurança.

### Regra de threshold (rate limit 5h)

- Campo separado no mesmo `threshold-state.json`: `t5h` (disparado?) e `last5hResetsAt` (janela atual)
- Threshold configurável via `monitor-config.json` → `rate_limit_5h_threshold_pct` (default `96`) e `save_on_5h_threshold` (default `true`, liga/desliga a feature inteira)
- **Rearme por janela, não por queda de porcentagem**: como `pct5h` pode oscilar sem a janela realmente resetar, o rearme (`t5h = false`) só acontece quando `rate_limits.five_hour.resets_at` muda de valor — isto é, quando uma nova janela de 5h realmente começa. Isso evita duplicar o alerta dentro da mesma janela.
- Ao cruzar o threshold: roda `save-context.ps1` em background (trigger `threshold_5h_ratelimit`) e escreve `.claude/pending-5h-alert.json` com `{pct5h, threshold, resetsAt, resetStr}` para o `stop-hook.ps1` consumir

### Regra de threshold (rate limit semanal)

Espelho do 5h, com nomes próprios para nada colidir:
- Estado: `tWeek` e `lastWeekResetsAt` no mesmo `threshold-state.json`; rearme só quando `rate_limits.seven_day.resets_at` muda
- Config: `save_on_weekly_threshold` (default `true`) e `rate_limit_weekly_threshold_pct` (default `96`)
- Ao cruzar: `save-context.ps1` em background (trigger `threshold_weekly_ratelimit`) + `.claude/pending-weekly-alert.json` com `{pctWeek, threshold, resetsAt, resetStr}`
- `resetStr` é `dd/MM HH:mm` (não só `HH:mm`): o reset semanal fica dias à frente, só a hora não diz nada
- O `reason` do `stop-hook.ps1` **não** pergunta sobre agendar reinício — não faz sentido agendar algo para daqui a dias. Ele avisa quando a janela renova e deixa o usuário decidir como distribuir o trabalho

### Cálculo de porcentagem (a decisão central da v3.8)

**O problema**: o payload do statusLine só traz `context_window.context_window_size`, a janela **máxima do modelo** (1M em Fable/Opus). O Claude Code compacta muito antes — em modelos 1M nativos, `auto` = 400K — e não expõe esse ponto ao status line. Medindo contra 1M, a barra mostrava `/1000k` e 70% = 700k nunca chegava: o save por threshold estava morto em sessões 1M.

**A solução**: o denominador é o **gatilho de compactação**. 100% na barra = a compactação roda agora.

```
W       = janela de autocompact (resolvida abaixo), limitada a context_window_size
gatilho = W − autocompact_buffer_tokens          (default 33000)
calcPct = ceil((total_input_tokens + total_output_tokens) / gatilho × 100)
apiPct  = ceil(tokens do Claude Code / gatilho × 100)
          tokens do Claude Code = current_usage.input_tokens + cache_creation_input_tokens + cache_read_input_tokens
          sem current_usage: apiPct = used_percentage, cru
pct     = Max(calcPct, apiPct)
```

Resolução de `W` (`Resolve-CompactTrigger`, a cada invocação — é o que faz um `/autocompact` no meio da sessão aparecer no refresh seguinte):

1. `CLAUDE_CODE_AUTO_COMPACT_WINDOW`, se válido
2. Settings, do escopo mais forte ao mais fraco: managed (`%ProgramFiles%\ClaudeCode\managed-settings.json`), `<projeto>/.claude/settings.local.json`, `<projeto>/.claude/settings.json`, user (`$CLAUDE_CONFIG_DIR` ou `~/.claude`)`/settings.json`. Em cada arquivo, `modelSettings[<model.id>].autoCompactWindow` (id exato, depois sem sufixo `[...]`) vence `autoCompactWindow`. **O primeiro arquivo com valor vence**, inclusive `"auto"`
3. Nada, ou `auto`: `400000` se `context_window_size ≥ 1000000`, senão `context_window_size`
4. `autoCompactEnabled: false` (mesma ordem): gatilho = `context_window_size`, sem folga

Valores aceitos (`ConvertTo-WindowTokens`): número, `500k`/`1M`, `100`–`1000` = milhares, `auto`. Abaixo de 100000 ou não numérico conta como não definido. Arquivo de settings malformado é pulado — a barra nunca quebra por isso.

`total_input_tokens` já inclui os tokens de cache (verificado por dump) — não some os campos `cache_*` por cima.

**`used_percentage` nunca é reescalado.** Desde o Claude Code 2.1.336 ele é `total_input_tokens` sobre a janela de autocompact (antes era sobre `context_window_size`). Multiplicar por `context_window_size` mostrava 137% para um uso real de ~55% em modelo 1M. Usado cru ele é um piso seguro nas duas versões — e, na nova, um cross-check: se o Claude Code estiver usando uma janela menor que a que o hook resolveu (ex: `--autocompact`), o `Max` puxa a barra para o valor dele.

**Limitações conhecidas**:
- A folga de 33K é observada (400K → ~367K, 1M → ~967K), não documentada. Por isso é config (`autocompact_buffer_tokens`), e vale para todo modelo: errar para baixo dispara o save mais cedo, nunca tarde. A barra pode passar de 100%; isso não é bug
- `--autocompact` (flag de linha de comando) não é lido: exigiria inspecionar o processo pai a cada refresh
- `CLAUDE_MONITOR_MANAGED_SETTINGS` (caminho completo do arquivo managed) existe só para a suíte: o Windows reseta `ProgramFiles` em todo processo filho, então não dá para redirecioná-lo num teste

### Modelos dos subagentes na barra (v3.9)

**O problema**: o payload do statusLine só descreve a sessão principal — `model` é sempre o dela, e nenhum campo identifica subagente (verificado com dump numa sessão com subagente rodando: 3 refreshes em 4,5 minutos, todos com o modelo principal). Não há como saber qual subagente está aberto na tela.

**A solução**: `Get-SubagentModelSuffix` deriva `<transcript_path sem .jsonl>\subagents` e lê os `agent-<id>.meta.json` dali. Cada meta tem `model` (o alias pedido na chamada, como `haiku`, ou o id completo, como `claude-haiku-5-5`) e ganha `"finished": true` quando o subagente termina. O sufixo ` + Haiku 5.5 + 2x Opus 5.6` é colado no segmento de modelo; `Format-ModelName` faz a conversão do nome.

- **Rodando** = meta sem `finished: true` **e** meta ou `.jsonl` modificado nos últimos 15 minutos. A janela existe porque subagente interrompido nunca recebe `finished`.
- **Só timestamps para os antigos**: os arquivos velhos nunca são abertos (`DirectoryInfo.GetFiles`, não `Get-ChildItem`). Uma sessão longa acumula centenas de metas; medido com 200 antigos + 2 ativos: sem subagente ativo o custo é zero, com ativos fica em +45 a +80 ms por refresh.
- **Formato não documentado**: é interno do Claude Code. Tudo dentro de `try/catch`; qualquer surpresa = sem sufixo, barra igual à de antes.
- **`refreshInterval: 10`** no `statusLine` (gravado pelos instaladores nos dois modos): sem timer, a barra fica parada enquanto a sessão principal espera os subagentes — exatamente quando o sufixo importa. A doc do Claude Code recomenda o campo para esse caso.
- `subagentStatusLine` existe no binário do Claude Code, não é documentado e está marcado como obsoleto. Não use.
- No `.sh`, só o caminho python (`subagent_suffix`); o fallback jq mostra só o modelo principal.

### Resolução de paths

Todos os paths são derivados de `$PSScriptRoot` (path absoluto do script em execução):
```powershell
$hooksDir    = $PSScriptRoot                     # .claude/hooks/
$claudeDir   = Split-Path $PSScriptRoot -Parent  # .claude/
$projectRoot = Split-Path $claudeDir -Parent     # raiz do projeto
```

Nunca use `Get-Location` ou paths do payload JSON para escrever arquivos — são não-confiáveis.

### Configuração de display

O arquivo `.claude/monitor-config.json` controla quais campos aparecem na barra. É lido a cada invocação do `statusline-monitor.ps1`; qualquer campo ausente tem `true` como default. O instalador cria o arquivo com todos os campos habilitados e, em reinstalls, só acrescenta chaves que faltam — com uma exceção deliberada, descrita abaixo.

Campos disponíveis: `show_repo`, `show_branch`, `show_context`, `show_5h`, `show_reset`, `show_week`, `show_cost`, `show_model`.

Campos de feature (não são de display, mas moram no mesmo arquivo):
- `save_on_context_threshold` (bool, default `true`) — liga/desliga o save de `CONTEXT.md` nos thresholds de contexto. O estado dos thresholds continua sendo rastreado; só o spawn do `save-context.ps1` e o marcador deixam de acontecer
- `save_on_5h_threshold` (bool, default `true`) e `rate_limit_5h_threshold_pct` (int, default `96`) — alerta de rate limit 5h
- `save_on_weekly_threshold` (bool, default `true`) e `rate_limit_weekly_threshold_pct` (int, default `96`) — alerta de rate limit semanal
- `context_thresholds_pct` (lista de 1 a 3 inteiros, default `[70, 85, 95]`) e `autocompact_buffer_tokens` (int, default `33000`) — **chaves do usuário**: o instalador só acrescenta se faltarem e nunca regrava, como os `show_*`

**As três chaves `save_on_*` pertencem ao modo de instalação**, não ao usuário: o instalador as regrava a cada execução (`true` no modo completo, `false` no monitor-only). Motivo: um projeto monitor-only não tem `save-context.ps1` nem Stop hook, então um `save_on_*` ligado ali faria o statusline spawnar um script inexistente e deixar marcadores que ninguém consome. E o caminho inverso (monitor-only → completo) precisa religar tudo sem o usuário lembrar de editar o JSON. Se o usuário desligar um `save_on_*` à mão, reinstalar liga de volta — está documentado no README.

### Modo monitor-only do instalador

Primeira pergunta do `install-v3.ps1` / `install-v3.sh`: `Install the CONTEXT.md hooks? [Y/n]`. Em host não-interativo (a suíte de testes roda com `-NonInteractive`; no `.sh`, sem TTY) a resposta é sim. `-NoHooks` / `--no-hooks` força monitor-only sem perguntar.

No monitor-only, o instalador escreve `statusline-monitor.ps1`, `post-worktree-sync.ps1`, `monitor-config.json` (com `save_on_*` = false) e, no `settings.json`, o `statusLine` mais o hook `PostToolUse` do worktree sync; o `.gitignore` recebe só `threshold-state.json`/`usage-log.json`; os passos 4 (slash command) e 7 (ponteiro no CLAUDE.md) não rodam, e a numeração `[n/N]` é dinâmica (`Write-Step`). Se havia instalação completa antes, o STEP 1 apaga os três hooks de contexto (`save-context`, `pre-compact`, `stop-hook`), o `commands/save-context.md` e os marcadores pendentes, e o STEP 5 remove de `settings.json.hooks` **só** as entradas cujo `command` aponta para `hooks/<nosso arquivo>` (`Remove-OurHookEntries`, ancorado no diretório para não pegar um `my-stop-hook.ps1` de terceiro) — hooks de terceiros ficam.

**`post-worktree-sync` é feature do monitor, não de contexto** — ele copia hooks, `monitor-config.json` e o `statusLine` para worktrees novas. Por isso fica nos dois modos; removê-lo no monitor-only apagaria a barra dentro de worktrees sem aviso.

**Guarda estrutural**: `statusline-monitor.ps1` só spawna `save-context.ps1` e só deixa marcador se `Test-Path` no script passar. Isso vale para os três gatilhos (contexto, 5h, semanal). É o que garante o invariante do monitor-only mesmo se o usuário ligar um `save_on_*` à mão no JSON.

### Notificação de save-context

Quando um threshold dispara, `statusline-monitor.ps1` imprime uma linha extra acima da barra de status:
```
Context at 86% - asking Claude to write CONTEXT.md (trigger: threshold_85pct_used)...
```
A redação importa: o statusline não salva o arquivo, ele pede. Dizer "Saving CONTEXT.md" (como era até a v3.5) mentia sobre o que estava acontecendo. As linhas de rate limit dizem `asking Claude to update CONTEXT.md` pelo mesmo motivo. `$saveNotify` é um array: se contexto e rate limit cruzarem na mesma invocação, as duas linhas saem.

Quando `save-context.ps1` conclui, escreve `.claude/save-done.txt` com o horário (`HH:mm:ss`). Na próxima invocação do status bar, o arquivo é lido, exibido como `CONTEXT.md saved at HH:MM:SS`, e deletado.

### O padrão marcador + decision:block (usado por 5h e por contexto)

**Problema de arquitetura que esse padrão resolve**: `statusLine` é a única invocação com `context_window` e `rate_limits` no payload, mas seu stdout é só renderizado no rodapé do terminal — **invisível pro modelo**. Não existe forma de o statusLine "falar" com Claude. Só hooks como `Stop`, `PreToolUse`, `UserPromptSubmit` etc. têm o stdout lido de volta pelo Claude Code e injetado na conversa.

**Solução adotada**: divisão de responsabilidade entre dois hooks via arquivos-ponte.

1. `statusline-monitor.ps1` (tem os dados) detecta a condição e escreve um marcador em `.claude/`:
   - `pending-context-save.json` quando cruza um threshold de contexto (`context_thresholds_pct`)
   - `pending-5h-alert.json` quando `pct5h >= rate_limit_5h_threshold_pct`
2. `stop-hook.ps1` (é lido pelo modelo) roda no fim de cada turno — exatamente o momento em que Claude tentaria devolver o controle ao usuário. Consome os marcadores que existirem, apaga cada um, e responde:
   ```json
   {"decision": "block", "reason": "A janela de contexto atingiu 86% (threshold 85%). Antes de encerrar o turno, reescreva o arquivo CONTEXT.md ... Nao deixe nenhum placeholder entre colchetes."}
   ```
   Se os dois marcadores estiverem presentes, os dois `reason` são concatenados num único block. `decision:block` impede Claude de encerrar o turno normalmente — o `reason` é injetado como se fosse uma instrução. Na chamada seguinte (marcadores já apagados), o Stop hook volta a `exit 0` sem interferir.

**Os `reason` são escritos sem acento de propósito** — eles atravessam uma fronteira JSON/stdout que já quebrou neste projeto antes. Não "corrija" a acentuação.

O `stop-hook.ps1` nunca calcula nada: ele não recebe `context_window` nem `rate_limits` no payload do `Stop`. Toda detecção mora no `statusline-monitor.ps1`.
3. **"Agendar reinício automático" é responsabilidade do Claude na conversa, não do hook** — o PowerShell não agenda nada sozinho. Se o usuário responder que sim, é o próprio Claude (usando skills como `/schedule`, `ScheduleWakeup` ou orientando o usuário a rodar `claude remote-control` no horário sugerido) quem cuida disso na sessão. O hook só garante que a pergunta seja feita no momento certo.

Payload do `Stop` hook continua sem `context_window`/`rate_limits` — por isso a detecção em si permanece 100% no `statusline-monitor.ps1`; o `stop-hook.ps1` só consome o marcador, nunca calcula pct sozinho.

---

## Como testar mudanças

1. Edite o hook relevante em `.claude/hooks/`
2. **Se a mudança for permanente**, replique no instalador (`install-v3.ps1` e/ou `install-v3.sh`)
3. Para testar o status bar manualmente, use `dump-statusline.ps1` para ver o payload real
4. Para testar o threshold, edite temporariamente `threshold-state.json` (`firedPct`, `lastPct`) para forçar um threshold a disparar
4b. Para ver o denominador mudar sem mexer em settings: num shell, `$env:CLAUDE_CODE_AUTO_COMPACT_WINDOW = '300k'` e pipe de um payload para uma **cópia** do hook em diretório temporário — deve mostrar `/267k`. Não rode o hook do repo: ele grava o `threshold-state.json` da sua sessão real
5. Para testar o alerta de 5h isolado (sem esperar o rate limit real chegar em 96%): crie manualmente `.claude/pending-5h-alert.json` com `{"pct5h":97,"threshold":96,"resetsAt":0,"resetStr":"HH:MM"}` e rode `.claude\hooks\stop-hook.ps1` — deve imprimir o JSON `{"decision":"block","reason":"..."}` e apagar o arquivo
6. Para testar o save de contexto isolado: crie `.claude/pending-context-save.json` com `{"pct":86,"threshold":85,"trigger":"threshold_85pct_used","createdAt":0}` e rode `.claude\hooks\stop-hook.ps1` — mesmo comportamento, com o `reason` mandando reescrever o CONTEXT.md
6b. Para o alerta semanal: `.claude/pending-weekly-alert.json` com `{"pctWeek":97,"threshold":96,"resetsAt":0,"resetStr":"02/10 14:30"}` — o `reason` fala em "janela semanal" e não menciona reinício
6c. Para o modo monitor-only do instalador: rode `install-v3.ps1 -NoHooks` num diretório temporário e confira que só `statusline-monitor.ps1` existe em `.claude/hooks/` e que `settings.json` não tem a chave `hooks`
7. Para testar o preserve: escreva prosa real numa seção do `CONTEXT.md`, rode `.claude\hooks\save-context.ps1 -Trigger manual -ProjectRoot <raiz>` e confira que o stdout diz `N prose sections preserved` com `N >= 1` e que a prosa continua no arquivo

### Suíte de testes (Pester)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-Tests.ps1
```

203 testes em 7 arquivos. Regras dos testes:
- `Invoke-Installer.Tests.ps1` compara os hooks gerados pelo instalador com os de `.claude/hooks/` (`statusline-monitor.ps1` e `stop-hook.ps1`). Se você editar um hook e esquecer o instalador (ou vice-versa), esse teste falha — é a rede de segurança da regra "edite os dois".
- `tests/helpers/New-TestPayload.ps1` monta o payload — mantenha os nomes de campo iguais aos do payload real (`context_window_size`, não `budget_tokens`). Divergência aqui faz todo teste de porcentagem passar a ver budget 0 e falhar em bloco.
- Os testes que executam `statusline-monitor.ps1` ou `stop-hook.ps1` copiam o script para um `.claude/hooks/` temporário com `monitor-config.json` próprio. Nunca rode o script do repo real numa asserção: `$PSScriptRoot` faria ele ler a config da máquina do dev (ex: `show_cost: false`), escrever `threshold-state.json` no projeto e consumir marcadores de verdade.
- Todo teste que executa `statusline-monitor.ps1` isola a resolução do autocompact: `CLAUDE_CONFIG_DIR` e `CLAUDE_MONITOR_MANAGED_SETTINGS` apontando para caminhos temporários e `CLAUDE_CODE_AUTO_COMPACT_WINDOW` removida do ambiente do processo filho. Sem isso, o `~/.claude/settings.json` do dev (ex: `autoCompactWindow: 500000`) muda o denominador de todo teste. Fixtures antigos (payload 200K) usam `autocompact_buffer_tokens: 0` para continuar medindo contra 200000 — **inclusive `Describe`s que reescrevem o `monitor-config.json`**
- Pester 5 rejeita `BeforeEach` no container raiz de um `.Tests.ps1`. Defina um helper no `BeforeAll` e chame `BeforeEach { Helper }` dentro de cada `Describe` (ver `Invoke-StopHook.Tests.ps1`).
- Testes de threshold precisam apagar `threshold-state.json` **e** `pending-context-save.json` no `BeforeEach`: os dois carregam estado entre testes e um `Describe` anterior que chegou a 95% deixa todos os thresholds marcados como disparados.

### Diagnóstico do payload

```powershell
# Copie dump-statusline.ps1 para .claude/hooks/ e configure em settings.json:
# "statusLine": { "type": "command", "command": "powershell -NoProfile -File \".claude\\hooks\\dump-statusline.ps1\"" }
# O payload fica salvo em .claude/statusline-dump.json
```

---

## Convenções de código

- **PowerShell 5.1** (Windows nativo) — sem dependências extras
- Sempre use `[Console]::InputEncoding = [System.Text.Encoding]::UTF8` no topo de scripts que leem stdin
- Tratamento de erro silencioso com `try {} catch {}` — os hooks não devem quebrar o Claude Code
- `Start-Process powershell -WindowStyle Hidden` para rodar save-context em background (não bloqueia o status bar)
- Encoding de arquivos: sempre `-Encoding UTF8` no `Out-File`
- **`install-v3.ps1` precisa manter o BOM UTF-8.** PowerShell 5.1 lê `.ps1` sem BOM como ANSI (Windows-1252): cada byte de um caractere acentuado vira um char separado e o `Out-File -Encoding UTF8` reencoda, produzindo mojibake (`obrigatórios` → `obrigatÃ³rios`) nos arquivos gerados. Foi assim que `.claude/commands/save-context.md` ficou corrompido até a v3.5. Se seu editor salvar sem BOM, o teste `writes accented text without mojibake` pega.
- Texto acentuado dentro dos arquivos de teste deve ser construído por code point (`[char]0xF3`) — os `.Tests.ps1` não têm BOM, então um literal acentuado ali é lido errado e a asserção passa a testar o mojibake em vez de detectá-lo.
- Formatação de números para exibição: use `InvariantCulture`, não o operador `-f`, que segue a locale da máquina (em pt-BR imprimia `$1,234` para 1.234 USD)

---

## O que NÃO fazer

- Não use `Get-Location` ou `$env:CLAUDE_PROJECT_DIR` para resolver o path do projeto dentro dos hooks — use `$PSScriptRoot`
- Não edite apenas os arquivos de hook sem replicar no instalador — o instalador sobrescreve os hooks no próximo `install-v3.ps1`
- Não adicione lógica pesada no status bar — ele é chamado a cada mensagem e atrasos são perceptíveis
- Não commite `threshold-state.json`, `context-saves.log`, `pending-5h-alert.json`, `pending-weekly-alert.json` ou `pending-context-save.json` — estão no `.gitignore`
- Não transforme os `save_on_*` em "preservados no reinstall" como os `show_*` — eles pertencem ao modo de instalação (ver "Configuração de display"). Quem quiser desligar uma feature sem reinstalar edita o JSON; quem reinstala escolhe o modo
- Não volte a medir a barra ou os thresholds contra `context_window_size`. É a janela máxima do modelo, não o ponto onde a sessão compacta; em modelos 1M isso mata o save por threshold (ver "Cálculo de porcentagem")
- Não amarre os rótulos `ATN`/`WARN`/`CRIT` a `context_thresholds_pct` — com 1 threshold não há como mapear 3 rótulos, e foi decisão explícita mantê-los fixos
- Não leia o transcript do subagente (`agent-<id>.jsonl`) a cada refresh para descobrir a versão do modelo — são centenas de KB por subagente e o hook roda a cada 10 s. O `meta.json` tem ~300 bytes; o preço é mostrar `Haiku` em vez de `Haiku 5.5` quando a chamada usou alias
- Não remova o `refreshInterval` do `statusLine` gerado pelos instaladores sem tirar junto os modelos de subagente: um depende do outro
- Não faça o `stop-hook.ps1` calcular pct sozinho — ele não tem `context_window` nem `rate_limits` no payload; ele só consome os marcadores que o `statusline-monitor.ps1` escreveu
- **Não volte a gerar as seções de prosa do `CONTEXT.md` dentro do script.** Já foi tentado até a v3.5 e é o bug que a v3.6 conserta: o script não vê a conversa, então o resultado é sempre `[placeholder]` — e, com `-Force`, destruindo o que Claude tinha escrito. Se precisar de mais conteúdo no arquivo, mude o `reason` do `stop-hook.ps1`, não o template do script.
- Não mude os nomes das seções em só um dos lados (`save-context.ps1` / `save-context.sh` / `.claude/commands/save-context.md`) — o preserve casa por nome, e divergência faz a prosa ser perdida silenciosamente no próximo save
- Não acrescente ao `CLAUDE.md` do projeto do usuário sem perguntar — o STEP 7 dos instaladores pergunta de propósito

---

## Referências

- `README.md` — documentação completa com exemplos de output e troubleshooting
- `CONTEXT.md` — estado atual do desenvolvimento (leia no início de uma nova sessão)
- Claude Code hooks: `statusLine`, `PreCompact`, `Stop`
- Payload do statusLine contém: `context_window`, `cost`, `model`, `rate_limits`, `workspace`
