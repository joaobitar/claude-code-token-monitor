# v3.9 — modelos dos subagentes na barra

Design curto (mudança pequena). Data: 2026-12-31.

## Intenção

A barra mostra só o modelo da sessão principal. Quando há subagentes rodando em outro modelo (ex.: principal em Fable, subagente em Haiku), o usuário quer ver qual modelo está trabalhando.

## Fatos (verificados em 2026-12-31, Claude Code 2.1.358)

- O payload do statusLine descreve só a sessão principal: `model` é sempre o dela, e não há campo de subagente. Num teste com um subagente Haiku rodando 4,5 minutos, a barra atualizou 3 vezes, todas com `Fable 5.2`.
- Cada subagente grava `<transcript_path sem .jsonl>/subagents/agent-<id>.meta.json`. O arquivo existe desde o início da execução, traz `model` (o alias pedido, como `haiku` / `fable`, ou o id completo, como `claude-haiku-5-5`) e ganha `"finished": true` ao terminar. O transcript fica ao lado, em `agent-<id>.jsonl`. **Formato interno, sem documentação: pode mudar.**
- Os gatilhos da barra são eventos da sessão principal; a doc diz que eles "can go quiet when the main session is idle, for example while a coordinator waits on background subagents" e indica `refreshInterval` (segundos, mínimo 1) no `statusLine` para reexecutar o comando por timer.
- `subagentStatusLine` existe no binário, não é documentado e está marcado como obsoleto.

## Objetivos

- Com subagentes rodando, o segmento de modelo mostra o modelo principal e os dos subagentes ativos.
- Sem subagentes, a barra fica exatamente como hoje.
- Qualquer falha ao ler os arquivos de subagente cai no comportamento de hoje. A barra nunca quebra por isso.

## Não-objetivos

- Saber qual subagente está aberto na tela (o payload não diz).
- Tokens, contexto ou custo por subagente.
- Usar `subagentStatusLine`.

## Abordagens

| | Abordagem | Veredito |
|---|---|---|
| **A** | Ler os `meta.json` dos subagentes da sessão e listar os modelos dos que estão rodando | **Escolhida pelo usuário.** Funciona em qualquer tela, com dado que já existe em disco |
| B | Trocar o modelo exibido só quando a tela do subagente está aberta | O payload não muda nessa tela, pelo que o teste mostrou; sem esse sinal, impossível |
| C | `subagentStatusLine` | Não documentado e obsoleto |

## Design (abordagem A)

**Exibição** (só quando `show_model` está ligado; sem chave nova):

```
... | Week: 12% | Fable 5.2 + Haiku 5.5
... | Week: 12% | Fable 5.2 + 2x Haiku 5.5 + Opus 5.6
```

Modelo principal sempre primeiro. Subagentes agrupados por modelo, com `Nx` quando há mais de um, em ordem alfabética do nome exibido. `2x` em ASCII de propósito (a barra já teve mojibake).

**Subagente "rodando"** = `meta.json` sem `finished: true` **e** o `.jsonl` dele modificado nos últimos 15 minutos. A segunda condição existe porque um subagente interrompido nunca recebe `finished` e ficaria na barra até o fim da sessão.

**Nome exibido**, a partir do `model` do `meta.json`: tira o prefixo `claude-`, tira sufixo `[...]` e partes de data com 8 dígitos, primeira palavra com inicial maiúscula, partes numéricas unidas por ponto. `claude-haiku-5-5` → `Haiku 5.5`; `haiku` → `Haiku`; `claude-opus-4-6[1m]` → `Opus 4.6`. `meta.json` sem `model` é ignorado.

**Atualização**: os instaladores passam a gravar `"refreshInterval": 10` no `statusLine` (nos dois modos). Sem isso a barra só mudaria no próximo evento da sessão principal — em geral quando o subagente já terminou. Custo: o hook roda a cada 10 s enquanto o Claude Code está aberto (~0,45 s de PowerShell por execução).

**Escopo de arquivos**: `statusline-monitor.ps1` + cópia no `install-v3.ps1`; `settings.json` gerado pelos dois instaladores; caminho python do `statusline-monitor.sh`; testes Pester; README, CLAUDE.md.

## Decisões minhas (revise)

- Segue `show_model`, sem chave de config própria.
- Janela de 15 minutos para considerar um subagente ainda vivo.
- `refreshInterval` fixo em 10 s, regravado a cada instalação junto com o resto do `statusLine`.
- No `.sh`, só o caminho python lê subagentes; o fallback jq continua mostrando só o modelo principal.
- Lê o `model` do `meta.json` (300 bytes), não o transcript (centenas de KB): quando a chamada pede um alias, a barra mostra `Haiku`, sem versão.

## Correção pós-revisão (2026-12-31)

O `refreshInterval` expôs um problema antigo: `threshold-state.json` é por projeto, e a regra de "nova sessão" (`lastPct > 20` e `pct < 5`) fazia uma segunda sessão recém-aberta zerar o estado da primeira. Com o timer, as duas se alternam a cada 10 s e o save de `CONTEXT.md` redisparava sem parar. O estado de contexto passou a ser guardado por sessão (`sessions.<session_id>` = `{firedPct, lastPct, seenAt}`), nos dois hooks; rate limit continua global.

## Para o implementador decidir

- Estrutura da função de formatação do nome.
- Isolamento nos testes: `transcript_path` apontando para um diretório temporário com `meta.json` fabricados.
