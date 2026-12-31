# v3.8 — barra e thresholds medidos contra o autocompact do Claude Code

Design curto (mudança pequena). Data: 2026-12-02.

## Intenção

Hoje a barra e os thresholds 70/85/95% são medidos contra `context_window_size` do payload, que é a janela **máxima do modelo** (1M em Fable/Opus 5.5). O Claude Code compacta bem antes: em modelos 1M nativos, `auto` = 400K (compacta em ~367K); o usuário configurou `autoCompactWindow: 500000` para Fable via `/autocompact`. Resultado: a barra mostra `/1000k`, e 70% = 700k nunca é atingido — **o save de `CONTEXT.md` por threshold está morto em sessões 1M**.

Objetivo do usuário: **100% na barra = compactação roda agora.**

## Fatos (doc oficial, verificado em 2026-12-02)

- Payload do statusLine **não** expõe o autocompact. `context_window_size` = janela máxima; `used_percentage` é sobre a janela cheia ("doesn't indicate when compaction will run").
- Config: `CLAUDE_CODE_AUTO_COMPACT_WINDOW` (env) > `--autocompact` (flag) > settings. Nas settings, `modelSettings.<model>.autoCompactWindow` vence o `autoCompactWindow` geral **no mesmo arquivo**. `/autocompact` grava em user settings, `modelSettings.<model id>`. Valores: número, `500k`/`1M`, `100`–`1000` = milhares, `auto`. Claude Code limita ao tamanho da janela do modelo.
- `auto` em 1M nativo (Fable, Sonnet 5+, Haiku 5.5, Opus 4.7+) = 400K. Em 200K: "compacta no limite do modelo" (sem número exato).
- Gatilho real não tem fórmula documentada. Pontos observados: 400K → ~367K, 1M → ~967K. Daí a folga de ~33K.
- `autoCompactEnabled: false` desliga a compactação automática.
- `model.id` no payload tem o mesmo formato da chave de `modelSettings` (`claude-opus-5-5`, confirmado no transcript).

## Objetivos

- Denominador da barra e de todos os thresholds de contexto = ponto onde a compactação roda.
- Refletir `/autocompact` no meio da sessão (próximo refresh).
- Thresholds rearmam depois de uma compactação, para a segunda compactação da sessão também ter save.

## Não-objetivos

- Ler `--autocompact` (exigiria inspecionar a linha de comando do processo pai: 100–300ms por refresh em PS 5.1). Limitação documentada.
- `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`: comportamento não verificável na doc. Ignorado.
- Mudar os alertas de rate limit. (Os thresholds de contexto passaram a ser configuráveis em 2026-12-31 — ver "Adendo".)

## Anti-objetivos

- Statusline perceptivelmente mais lento.
- Testes lendo a config real do dev (`~/.claude/settings.json`, env da sessão).

## Abordagens

| | Abordagem | Veredito |
|---|---|---|
| **A** | Statusline resolve a config do Claude Code a cada refresh | **Escolhida.** Sempre fresca, pega `/autocompact` no meio da sessão. Custo: 2–4 leituras de JSON pequeno |
| B | Resolver uma vez (instalador/SessionStart) e cachear | Fica velho no primeiro `/autocompact` |
| C | Valor manual no `monitor-config.json` | Duplica config, dessincroniza; contra o pedido |
| D | Inferir o gatilho observando quedas do pct | Frágil; a primeira compactação passa sem proteção |

## Design (abordagem A)

**Resolução da janela de autocompact (`W`)**, a cada invocação do `statusline-monitor.ps1`:

1. `CLAUDE_CODE_AUTO_COMPACT_WINDOW`, se definido e válido.
2. Settings, por escopo, do mais forte ao mais fraco: managed, `<projeto>/.claude/settings.local.json`, `<projeto>/.claude/settings.json`, user (`$CLAUDE_CONFIG_DIR` ou `~/.claude`)`/settings.json`. Em cada arquivo: `modelSettings[model.id].autoCompactWindow` (tenta o id exato e o id sem sufixo `[...]`), depois `autoCompactWindow`. **O primeiro escopo com valor vence** — inclusive `"auto"`.
3. Nada encontrado ou `auto`: `400000` se `context_window_size ≥ 1000000`, senão `context_window_size`.
4. Limita `W` a `context_window_size`. Valores inválidos ou `< 100000` contam como não definidos.
5. `autoCompactEnabled: false` (mesma ordem de escopo): `W = context_window_size`, folga 0 (100% = limite duro do modelo).

**Gatilho** `T = W − autocompact_buffer_tokens` (nova chave no `monitor-config.json`, default `33000`). Se `context_window_size` = 0 ou `T ≤ 0`: comportamento atual (fallback para `used_percentage`).

**Porcentagem**: `calcPct = ceil(tokensUsed × 100 / T)`. O termo da API deixa de usar `used_percentage` cru: usa a soma de `current_usage` (input + cache_creation + cache_read) sobre `T`; sem `current_usage`, reescala `used_percentage × context_window_size / T`. `pct = Max` dos dois, como hoje.

**Display**: `144k/367k` (denominador = `T`, formatado em k como hoje).

**Rearme pós-compactação**: além da regra atual (`lastPct > 20` e `pct < 5`), rearma `t70/t85/t95` quando `lastPct ≥ 70` e `pct < 50`. Mudança de `/autocompact` para cima no meio da sessão também cai aqui — correto, há espaço novo.

## Escopo de arquivos

- `.claude/hooks/statusline-monitor.ps1` + cópia embutida no `install-v3.ps1` (teste de paridade obriga).
- `install-v3.sh`: caminho python e fallback jq com a mesma lógica; managed path por SO (Windows `C:\Program Files\ClaudeCode`, macOS `/Library/Application Support/ClaudeCode`, Linux `/etc/claude-code`).
- Instalador acrescenta `autocompact_buffer_tokens` ao `monitor-config.json` se faltar (chave do usuário, preservada no reinstall — não é `save_on_*`).
- Testes Pester; README; CLAUDE.md (seções "Cálculo de porcentagem", "Configuração de display", versão 3.8); CONTEXT.md.

## Decisões minhas (revise)

- **Folga de 33K vale para todo modelo**, inclusive 200K (gatilho = 167K). A doc não diz se 200K compacta em 200K ou antes; errar para baixo dispara o save mais cedo, nunca tarde. Se a barra passar de 100% sem compactar, o usuário ajusta `autocompact_buffer_tokens`.
- Ordem entre escopos (user `modelSettings` vs project `autoCompactWindow` geral) não é documentada; escolhi "primeiro escopo com valor vence", igual à precedência geral de settings do Claude Code.
- Rearme pós-compactação incluído (você escolheu A e não respondeu sobre ele — risque aqui se não quiser).
- Spec não commitado até você mandar (estou na `master`).

## Adendo (2026-12-31): thresholds de contexto configuráveis

Aprovado pelo usuário em 2026-12-31, junto com a retomada da v3.8.

**Intenção**: com a barra medida contra o gatilho de compactação, 70/85/95 fixos deixam de servir para todo mundo. O usuário quer escolher de 1 a 3 pontos de disparo (ex.: `90, 95, 97`, ou só `93`).

**Abordagens**

| | Abordagem | Veredito |
|---|---|---|
| **A** | Uma chave lista `context_thresholds_pct` + estado `firedPct` (um inteiro) | **Escolhida.** Uma chave, qualquer quantidade de 1 a 3, estado não depende dos valores |
| B | Três chaves escalares (`context_threshold_1_pct`...) | Verboso; ordem e "desligar um" ficam ambíguos |
| C | Manter `t70/t85/t95` no estado e mapear por posição | Nomes presos aos valores antigos; quebra se a config muda no meio da sessão |

**Design**

- `monitor-config.json` → `"context_thresholds_pct": [70, 85, 95]` (default). Chave do usuário: o instalador só acrescenta se faltar, nunca regrava (não é `save_on_*`).
- Aceita lista ou um número solto. Cada valor: inteiro de 1 a 100. Valores inválidos são descartados; duplicatas colapsam; se sobrar mais de 3, valem os 3 maiores; se não sobrar nenhum (ou a chave faltar), vale o default.
- A porcentagem comparada é a mesma da barra (contra o gatilho `T`).
- Estado: `t70/t85/t95` saem de `threshold-state.json`; entra `firedPct` (maior threshold já disparado no ciclo, `0` = nenhum). Disparo: `crossed` = maior threshold `≤ pct`; dispara se `crossed > firedPct` e grava `firedPct = crossed`. É a regra atual ("dispara o mais alto cruzado, marca os menores") com um número só. State file antigo sem `firedPct` conta como `0`.
- Trigger: `threshold_<N>pct_used`, com `N` = threshold disparado. `stop-hook.ps1` e `save-context.ps1` já tratam o valor como texto livre; o marcador `pending-context-save.json` leva `threshold = N`.
- Reset de `firedPct` (= rearme): nova sessão (`lastPct > 20` e `pct < 5`, como hoje) **ou** pós-compactação: `lastPct ≥ min` e `pct < min − 20`, onde `min` é o menor threshold configurado. No default dá os mesmos 70/50 da seção "Rearme pós-compactação" acima, que este adendo substitui.

**Decisões minhas**

- Rótulos `ATN/WARN/CRIT` e o gradiente da barra continuam em 70/85/95 fixos: são display, não gatilho de save.
- Sem pergunta nova no instalador; quem quer outros valores edita o JSON.
- Mais de 3 valores: ficam os 3 maiores (os mais próximos da compactação são os que importam).

**Escopo extra**: mesma lógica no `statusline-monitor.sh` do `install-v3.sh`; `tests/Invoke-ThresholdLogic.Tests.ps1` migra de `t70/t85/t95` para `firedPct`; README e CLAUDE.md documentam a chave.

## Correções pós-revisão (2026-12-31)

Duas regras acima mudaram na revisão final da branch; o código e o CLAUDE.md seguem estas:

- **`used_percentage` não é reescalado.** A seção "Porcentagem" mandava reescalar `used_percentage × context_window_size / T`. A premissa ("`used_percentage` é sobre a janela cheia") deixou de valer no Claude Code 2.1.336: ele passou a ser `total_input_tokens` sobre a janela de autocompact. Sem `current_usage`, o hook usa `used_percentage` cru como piso do `Max`.
- **Rearme pós-compactação só dentro da mesma sessão.** `threshold-state.json` é por projeto; o state ganhou `sessionId` (do `session_id` do payload) e a regra `lastPct ≥ min` e `pct < min − 20` só se aplica quando ele bate. Sem isso, duas sessões no mesmo projeto rearmavam uma à outra.

## Para o implementador decidir

- Estrutura interna das funções de parse (`k`/`M`, bare 100–1000).
- Isolamento nos testes: apontar `CLAUDE_CONFIG_DIR` para temp e limpar `CLAUDE_CODE_AUTO_COMPACT_WINDOW` em cada teste; testes antigos (orçamento 200K) recebem `autocompact_buffer_tokens: 0` no `monitor-config.json` de fixture para manter as expectativas atuais, e testes novos cobrem a folga.
- Verificação real ao fim: `dump-statusline.ps1` numa sessão para confirmar `model.id` e `context_window_size` atuais.
