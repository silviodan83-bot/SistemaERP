# AGENTS.md - Regras Gerais para o Agente ERP

Este arquivo define as regras e diretrizes permanentes para o desenvolvimento do sistema ERP.

## Matriz de Habilidades (Skills) por Passo

| Skill | O que ensina ao agente | Usada em |
| :--- | :--- | :--- |
| **erp-fase** | O ritual de cada fase: ler, conferir, planejar, esperar aprovação, aplicar, testar, registrar e guardar. | F0 a F8 e V1 a V4 |
| **erp-banco** | Molde de tabela com `empresa_id`, RLS por papel com `tem_papel`, grant, views e migrações. | F0 a F7 e V1 a V4 |
| **erp-transacoes**| Funções tudo ou nada, proteção de status, numeração e auditoria. | F0, F2, F3, F4, F5, F7, V1 a V3 |
| **erp-telas** | HTML e JS puro, o app.js único, menu por papel, formatos brasileiros e estados da tela. | F0 a F7 e V1 a V4 |
| **erp-testes** | Contas por papel, o que cada bloqueio devolve, testes pelo console e pelo SQL. | Todas as fases e o Socorro |
| **erp-revisao** | Revisão de segurança só leitura, com as consultas prontas e o relatório. | F7, antes de publicar e a Revisão |
| **erp-publicar**| Caça-segredos, Netlify, URLs do login e o fechamento. | F8 |

---

## Ciclo de Vida Obrigatório por Fase (erp-fase)
1. **Ler**: Entender o objetivo da fase atual.
2. **Conferir**: Validar dependências da fase anterior.
3. **Planejar**: Estruturar plano e arquivos a criar/alterar.
4. **Esperar aprovação**: Não aplicar mudanças sem alinhamento com o usuário.
5. **Aplicar**: Implementar (banco, regras, telas).
6. **Testar**: Executar testes por papel (SQL e console).
7. **Registrar**: Atualizar `ERP.md`.
8. **Guardar**: Consolidar alterações.

---

## Regra de Gestão de Custos e Créditos de IA (OpenRouter)

O agente e o sistema devem gerenciar o consumo e custos de IA via OpenRouter seguindo as diretrizes obrigatórias abaixo:

1. **Rastreamento de Créditos e Saldo**:
   - Consultar o endpoint de chave/crédito do OpenRouter (`GET https://openrouter.ai/api/v1/auth/key`) para monitorar o saldo de créditos (`usage`, `limit`, `is_free_tier`).
2. **Relacionamento com Custos Operacionais**:
   - Cada chamada aos modelos de IA deve registrar o consumo de tokens (`prompt_tokens`, `completion_tokens`) e o custo estimado/real na auditoria e no módulo financeiro do ERP.
   - Os custos de IA devem ser correlacionados com o `empresa_id` correspondente, permitindo rateio e controle por empresa/departamento.
3. **Proteção de Orçamento e Limites**:
   - Respeitar tetos de consumo pré-definidos para evitar estouro de créditos.
   - Em caso de saldo insuficiente ou alerta de cota, a operação deve registrar falha amigável sem comprometer o fluxo financeiro principal do ERP.
4. **Segurança de Credenciais**:
   - A chave de API do OpenRouter (`OPENROUTER_API_KEY`) nunca deve ser exposta no frontend nem versionada em repositório público.
