# ERP.md - Memória do Projeto

## Visão Geral
Documento central de memória do projeto ERP, status do desenvolvimento e histórico de decisões.

## Estado Atual
- **Fase Atual**: F3 (Vendas) e F4 (Compras) - Concluídas
- **Data de Início**: 13/11/2026

## Roteiro de Fases e Versões

| Fase / Versão | Foco Principal | Skills Ativas | Status |
| :--- | :--- | :--- | :--- |
| **F0** | Setup Base, Multi-tenant, Autenticação e Perfis | `erp-fase`, `erp-banco`, `erp-transacoes`, `erp-telas`, `erp-testes` | [X] Concluído |
| **F1** | Cadastros Fundamentais (Pessoas, Produtos, Categorias, Fornecedores) | `erp-fase`, `erp-banco`, `erp-telas`, `erp-testes` | [X] Concluído |
| **F2** | Estoque e Movimentações (RN-02, Kardex, View de Saldo, Trava FOR UPDATE) | `erp-fase`, `erp-banco`, `erp-transacoes`, `erp-telas`, `erp-testes` | [X] Concluído |
| **F3** | Vendas e Pedidos (Faturamento Atômico, Títulos a Receber, Rateio de Centavos) | `erp-fase`, `erp-banco`, `erp-transacoes`, `erp-telas`, `erp-testes` | [X] Concluído |
| **F4** | Compras e Entrada de Notas (Custo Médio Ponderado RN-06, Títulos a Pagar) | `erp-fase`, `erp-banco`, `erp-transacoes`, `erp-telas`, `erp-testes` | [X] Concluído |
| **F5** | Financeiro e Gestão de Custos (Contas a Pagar/Receber, Fluxo, Custos OpenRouter) | `erp-fase`, `erp-banco`, `erp-transacoes`, `erp-telas`, `erp-testes` | [ ] Pendente |
| **F6** | Relatórios e Dashboards (incluindo Custos de IA vs. Receita) | `erp-fase`, `erp-banco`, `erp-telas`, `erp-testes` | [ ] Pendente |
| **F7** | Fechamento de Módulos e Auditoria de Segurança | `erp-fase`, `erp-banco`, `erp-transacoes`, `erp-telas`, `erp-testes`, `erp-revisao` | [ ] Pendente |
| **F8** | Caça-segredos, Ajustes de Produção e Deploy Netlify | `erp-fase`, `erp-publicar`, `erp-testes` | [ ] Pendente |

---

## Entregas Realizadas:
1. **Fase F3 (Vendas)**:
   - Migração [f3_vendas.sql](file:///c:/Users/Aluno/Downloads/SilvioGestaoLoja/gestao-erp/migrations/f3_vendas.sql) com `contadores`, `vendas`, `venda_itens`, `titulos`, funções `faturar_venda` e `cancelar_venda`.
   - Telas: [vendas.html](file:///c:/Users/Aluno/Downloads/SilvioGestaoLoja/gestao-erp/public/vendas.html) e [venda.html](file:///c:/Users/Aluno/Downloads/SilvioGestaoLoja/gestao-erp/public/venda.html).
2. **Fase F4 (Compras)**:
   - Migração [f4_compras.sql](file:///c:/Users/Aluno/Downloads/SilvioGestaoLoja/gestao-erp/migrations/f4_compras.sql) com `compras`, `compra_itens`, funções `receber_compra` e `cancelar_compra`.
   - Telas: [compras.html](file:///c:/Users/Aluno/Downloads/SilvioGestaoLoja/gestao-erp/public/compras.html) e [compra.html](file:///c:/Users/Aluno/Downloads/SilvioGestaoLoja/gestao-erp/public/compra.html).
   - Recálculo automático do custo médio ponderado (RN-06).
3. **Modelagem Consolidada**: [schema.prisma](file:///c:/Users/Aluno/Downloads/SilvioGestaoLoja/gestao-erp/prisma/schema.prisma) sincronizado com todas as tabelas e relacionamentos de F0 a F4.
