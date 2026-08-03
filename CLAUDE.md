# Claude Code Token Monitor — CLAUDE.md

## O que é este projeto

Sistema de monitoramento de tokens para Claude Code CLI. Instala hooks que:
1. Exibem uma barra de status em tempo real no rodapé do Claude Code
2. Salvam `CONTEXT.md` automaticamente em 70%, 85% e 95% de uso da janela de contexto
3. Salvam `CONTEXT.md` antes de compactação automática de sessão (pre-compact hook)
4. Disponibilizam o slash command `/save-context` para save manual
5. Ao cruzar um limite configurável (default 96%) do rate limit de 5h, salvam `CONTEXT.md` e forçam Claude a avisar o usuário e perguntar sobre agendar reinício automático (Stop hook)

**Versão atual**: 3.6 — `CONTEXT.md` deixa de ser salvo vazio nos thresholds. O hook não escreve mais as seções de prosa (ele não vê a conversa); ele deixa um marcador que o `stop-hook.ps1` converte em `decision:block`, obrigando Claude a reescrever o arquivo com o estado real da sessão. `save-context.ps1` passou a modo preserve, o instalador oferece adicionar o ponteiro de `CONTEXT.md` no `CLAUDE.md` do projeto, e a suíte foi de 58 para 89 testes.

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
    ├── monitor-config.json           ← Configuração de campos do display (editável pelo usuário)
    ├── hooks/
    │   ├── statusline-monitor.ps1   ← Status bar + threshold check 70/85/95 + 5h (ponto central)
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
      ├── Calcula pct = ceil((input+output+cache_write+cache_read) / budget_tokens × 100)
      ├── Verifica thresholds de contexto (70/85/95%) vs threshold-state.json
      │     └── Se cruzado → Start-Process save-context.ps1 (background, só snapshot git) +
      │         escreve .claude/pending-context-save.json
      ├── Verifica threshold de rate limit 5h (default 96%, configurável) vs pct5h do payload
      │     └── Se cruzado → Start-Process save-context.ps1 (background) +
      │         escreve .claude/pending-5h-alert.json
      └── Imprime status bar no stdout

Claude Code (PreCompact)
  → pre-compact.ps1
      └── Chama save-context.ps1 diretamente (preserve: só atualiza os blocos de git)

Claude Code (Stop — a cada vez que Claude terminaria o turno)
  → stop-hook.ps1
      ├── Se .claude/pending-context-save.json existe → consome, apaga, e manda
      │     Claude reescrever o CONTEXT.md com o estado real da sessão
      ├── Se .claude/pending-5h-alert.json existe → consome, apaga, e manda avisar
      │     o usuário e perguntar sobre agendar reinício
      ├── Se algum marcador existia → responde {"decision":"block","reason":"..."}
      │     no stdout (os dois reasons são concatenados se ambos dispararem)
      └── Senão → exit 0 normal

Claude Code (/save-context)
  → Claude executa o slash command (salvo em .claude/commands/save-context.md)
      └── Claude gera CONTEXT.md com conteúdo real (não apenas placeholders)
```

### Regras de threshold (contexto: 70/85/95%)

- Estado persistido em `.claude/threshold-state.json` (reseta se `pct < 5%` após `pct > 20%` = nova sessão)
- Dispara o threshold mais alto cruzado; marca todos os menores como feitos (evita duplicatas em jumps, ex: 60% → 87% dispara apenas o 85%)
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

### Cálculo de porcentagem

```
calcPct = ceil((total_input_tokens + total_output_tokens + cache_creation_input_tokens + cache_read_input_tokens) / budget_tokens × 100)
apiPct  = used_percentage  (campo do payload, calculado internamente pelo Claude Code)
pct     = Max(calcPct, apiPct)
```

`budget_tokens` vem de `context_window.context_window_size` no payload — **dinâmico, não fixo**. Varia por modelo/sessão (ex: 200k em modelos padrão, 1M em sessões com contexto estendido como Sonnet 5 long-context). Nunca assuma 200k ao interpretar o pct exibido — sempre confira `context_window_size` do payload real (`dump-statusline.ps1`) antes de comparar tokens consumidos com a porcentagem da barra. Claude Code compacta antes de esgotar o budget; `used_percentage` reflete o budget efetivo — tomamos o maior dos dois (`calcPct`, `apiPct`) para nunca subestimar o uso real. Antes da v3.2, apenas `calcPct` era usado, o que gerava disparidade de ~15pp.

### Resolução de paths

Todos os paths são derivados de `$PSScriptRoot` (path absoluto do script em execução):
```powershell
$hooksDir    = $PSScriptRoot                     # .claude/hooks/
$claudeDir   = Split-Path $PSScriptRoot -Parent  # .claude/
$projectRoot = Split-Path $claudeDir -Parent     # raiz do projeto
```

Nunca use `Get-Location` ou paths do payload JSON para escrever arquivos — são não-confiáveis.

### Configuração de display

O arquivo `.claude/monitor-config.json` controla quais campos aparecem na barra. É lido a cada invocação do `statusline-monitor.ps1`; qualquer campo ausente tem `true` como default. O instalador cria o arquivo com todos os campos habilitados, mas **não sobrescreve** se já existir — configuração do usuário é preservada em reinstalls.

Campos disponíveis: `show_repo`, `show_branch`, `show_context`, `show_5h`, `show_reset`, `show_week`, `show_cost`, `show_model`.

Campos de feature (não são de display, mas moram no mesmo arquivo): `save_on_5h_threshold` (bool, default `true`) e `rate_limit_5h_threshold_pct` (int, default `96`) — controlam o alerta de rate limit 5h descrito abaixo.

### Notificação de save-context

Quando um threshold dispara, `statusline-monitor.ps1` imprime uma linha extra acima da barra de status:
```
Context at 86% - asking Claude to write CONTEXT.md (trigger: threshold_85pct_used)...
```
A redação importa: o statusline não salva o arquivo, ele pede. Dizer "Saving CONTEXT.md" (como era até a v3.5) mentia sobre o que estava acontecendo.

Quando `save-context.ps1` conclui, escreve `.claude/save-done.txt` com o horário (`HH:mm:ss`). Na próxima invocação do status bar, o arquivo é lido, exibido como `CONTEXT.md saved at HH:MM:SS`, e deletado.

### O padrão marcador + decision:block (usado por 5h e por contexto)

**Problema de arquitetura que esse padrão resolve**: `statusLine` é a única invocação com `context_window` e `rate_limits` no payload, mas seu stdout é só renderizado no rodapé do terminal — **invisível pro modelo**. Não existe forma de o statusLine "falar" com Claude. Só hooks como `Stop`, `PreToolUse`, `UserPromptSubmit` etc. têm o stdout lido de volta pelo Claude Code e injetado na conversa.

**Solução adotada**: divisão de responsabilidade entre dois hooks via arquivos-ponte.

1. `statusline-monitor.ps1` (tem os dados) detecta a condição e escreve um marcador em `.claude/`:
   - `pending-context-save.json` quando cruza 70/85/95% da janela de contexto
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
4. Para testar o threshold, edite temporariamente `threshold-state.json` para forçar um threshold a disparar
5. Para testar o alerta de 5h isolado (sem esperar o rate limit real chegar em 96%): crie manualmente `.claude/pending-5h-alert.json` com `{"pct5h":97,"threshold":96,"resetsAt":0,"resetStr":"HH:MM"}` e rode `.claude\hooks\stop-hook.ps1` — deve imprimir o JSON `{"decision":"block","reason":"..."}` e apagar o arquivo
6. Para testar o save de contexto isolado: crie `.claude/pending-context-save.json` com `{"pct":86,"threshold":85,"trigger":"threshold_85pct_used","createdAt":0}` e rode `.claude\hooks\stop-hook.ps1` — mesmo comportamento, com o `reason` mandando reescrever o CONTEXT.md
7. Para testar o preserve: escreva prosa real numa seção do `CONTEXT.md`, rode `.claude\hooks\save-context.ps1 -Trigger manual -ProjectRoot <raiz>` e confira que o stdout diz `N prose sections preserved` com `N >= 1` e que a prosa continua no arquivo

### Suíte de testes (Pester)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-Tests.ps1
```

89 testes em 5 arquivos. Regras dos testes:
- `tests/helpers/New-TestPayload.ps1` monta o payload — mantenha os nomes de campo iguais aos do payload real (`context_window_size`, não `budget_tokens`). Divergência aqui faz todo teste de porcentagem passar a ver budget 0 e falhar em bloco.
- Os testes que executam `statusline-monitor.ps1` ou `stop-hook.ps1` copiam o script para um `.claude/hooks/` temporário com `monitor-config.json` próprio. Nunca rode o script do repo real numa asserção: `$PSScriptRoot` faria ele ler a config da máquina do dev (ex: `show_cost: false`), escrever `threshold-state.json` no projeto e consumir marcadores de verdade.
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
- Não commite `threshold-state.json`, `context-saves.log`, `pending-5h-alert.json` ou `pending-context-save.json` — estão no `.gitignore`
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
