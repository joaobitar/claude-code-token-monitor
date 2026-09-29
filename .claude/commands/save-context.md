---
description: Salva o estado atual do desenvolvimento em CONTEXT.md
---

Analise o estado atual do projeto e reescreva o arquivo `CONTEXT.md` na raiz.

## Passos obrigatórios

1. Execute `git log --oneline -15` para ver os commits recentes
2. Execute `git diff HEAD --stat` para ver arquivos com mudanças pendentes
3. Execute `git status --short` para ver arquivos novos ou não rastreados
4. Leia os arquivos principais que foram modificados recentemente
5. Gere o CONTEXT.md com a estrutura abaixo

## Estrutura do CONTEXT.md

Os títulos de seção são em inglês de propósito: `save-context.ps1` usa exatamente
os mesmos nomes para preservar seu texto quando atualiza os blocos de git. O
conteúdo dentro delas deve seguir o idioma do projeto.

```
---
trigger: manual
saved_at: [timestamp ISO]
---

# Context -- [nome do projeto]

> Saved at: [timestamp ISO]
> Trigger: [manual | threshold_70pct_used | threshold_85pct_used | threshold_95pct_used | threshold_5h_ratelimit | threshold_weekly_ratelimit | pre_compact]

## Git Log (last 15)
[saída de git log --oneline -15, dentro de bloco de código]

## Pending Changes
[saída de git diff HEAD --stat, dentro de bloco de código]

## Git Status
[saída de git status --short, dentro de bloco de código]

## Current Status
[O que está funcionando e foi concluído]

## In Progress
[O que estava sendo desenvolvido nesta sessão — seja específico: qual arquivo, qual feature, onde parou]

## Technical Decisions
[Escolhas de arquitetura, libs escolhidas e POR QUÊ, abordagens descartadas]

## Relevant Files
[Arquivos mais importantes desta sessão, uma linha de descrição cada]

## Next Steps
[Lista ordenada do que falta fazer, do mais urgente ao menos urgente]

## Known Issues
[Bugs identificados, débitos técnicos, limitações]

---
Last updated: [timestamp ISO]
```

## Instruções importantes

- Seja específico e direto — este arquivo será lido no início de uma nova sessão
- Não deixe nenhuma seção com placeholder entre colchetes: se não houver nada a dizer, escreva explicitamente (ex: "Nada em andamento")
- Na seção "Technical Decisions", documente o raciocínio, não apenas a conclusão
- Na seção "Next Steps", escreva ações concretas (ex: "Implementar validação do campo email em src/forms/UserForm.tsx"), não vagas ("melhorar formulário")
- Se o CONTEXT.md já existir, substitua o conteúdo completamente com as informações atualizadas
- Confirme ao final: "CONTEXT.md atualizado em [timestamp]"
