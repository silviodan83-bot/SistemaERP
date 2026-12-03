---
name: erp-banco
description: Molde de tabela com empresa_id, RLS por papel com tem_papel, grant, views e migrações.
---

# Skill: erp-banco

## O que ensina ao agente
- **Molde de tabela**: Todas as tabelas multi-tenant com `empresa_id` obrigatório.
- **Segurança RLS (Row Level Security)**: RLS ativado por papel utilizando funções como `tem_papel()`.
- **Permissões (GRANT)**: Controle explícito de `GRANT SELECT, INSERT, UPDATE, DELETE` por roles de usuário.
- **Views**: Criação de visualizações seguras e consolidadas respeitando permissões.
- **Migrações**: Scripts SQL idempotentes e versionados para evolução segura do esquema.

## Usada em
- **Fases F0 a F7** e **V1 a V4**.
