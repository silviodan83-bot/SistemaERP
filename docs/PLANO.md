# PLANO — Simples Sistemas e Gestão (Fase 0: auditoria da DEMO)

Fonte: [briefing-brandbook.md](briefing-brandbook.md), AGENTS.md, ERP.md, skills `.agents/skills/erp-*`.
Ritual por pacote (erp-fase): ler → conferir → planejar → **aprovação** → aplicar → testar (erp-testes) → registrar ERP.md → guardar (commit).

## 1. Diagnóstico do repositório (nada é apagado; itens marcados "legado" ficam até substituição justificada)

| Item | Estado | Decisão |
|---|---|---|
| `migrations/f1..f4, f7` | SQL idempotente, `empresa_id` + RLS + funções atômicas (faturar/cancelar venda, receber/cancelar compra, custo médio, rateio de centavos) | **Manter** como base; mover para `supabase/migrations/` com prefixo de data no pacote DB |
| **F0 ausente** | `empresas`, `tem_papel()`, perfis/papéis são **referenciados** mas nenhum SQL os cria → banco não sobe do zero | **Bloqueante**: criar `000_f0_base.sql` |
| `supabase/migrations/20261127_f9_cobranca.sql`, seeds, scripts | Cobrança (régua) + seed | Manter; renumerar após F0 |
| `prisma/schema.prisma` | Espelho documental F0–F4; não há runtime Node | Manter como documentação; não é fonte de verdade (SQL é) |
| `public/*.html`, `utils.js`, `styles.css` | Telas HTML/JS puro sem shell, sem `app.js` único, sem marca (fonte do sistema) | Legado: substituir pelo shell + design system; reaproveitar `utils.js` (CPF/CNPJ/BRL) |
| `web` | gitlink de submódulo vazio (commit cita "shadcn/ui", mas não há código) | Perguntar ao usuário; conflita com erp-telas (HTML/JS puro) |
| `automacao/workflows/*.json` | n8n: régua de cobrança e bot WhatsApp | Manter; parametrizar por `empresa_id` e credenciais via env |
| ERP.md | Links apontam para `c:/Users/Aluno/Downloads/...` (outra máquina); roteiro F0–F8 difere do roadmap 0–5 do briefing | Corrigir links e mapear roteiros (abaixo) |
| Segredos | Nenhum encontrado no audit rápido; revisar JSONs n8n no F8 | erp-publicar |

Lacuna de nomenclatura: briefing fala de "organização"; banco usa `empresa_id`. **Proposta: manter `empresa_id`** (evita reescrever F1–F7).

## 2. Mapa de roadmap (briefing → fases ERP)

| Briefing | Conteúdo | Fases ERP |
|---|---|---|
| Fase 0 | Auditoria + diagnóstico | este documento |
| Fase 1 | Auth, organizações, usuários, permissões, planos | F0 (+ planos) |
| Fase 2 | Financeiro: pagar/receber, fluxo, parcelas, conciliação, DRE | F5 (+ custos OpenRouter) |
| Fase 3 | Estoque, NF-e/NFS-e BIPMS, baixa automática | F2/F3/F4 (existentes) + V1 fiscal |
| Fase 4 | CRM, comunicação n8n/WhatsApp, interna, Kanban/Scrum | V2/V3 |
| Fase 5 | IA preditiva, relatórios, API pública, Stripe | F6, V4; F7 revisão; F8 publicar |

## 3. Pacotes de trabalho (posse exclusiva de arquivos)

Contrato comum (definido por P1/P2 **antes** dos demais): papéis `admin, financeiro, vendedor, estoquista, comprador`; `tem_papel(empresa_id, papel)`; `empresa_atual()`; `app.js` exporta `supabase`, `sessao`, `registrarTela(id, {titulo, papeis, render})`, `fmt.*`.

| Pacote | Dono exclusivo de | Depende de | Entrega |
|---|---|---|---|
| **P1 DB-base** | `supabase/migrations/000_f0_base.sql`, `001_planos.sql`; renomeação de `migrations/*` → `supabase/migrations/0xx_*` | — | empresas, perfis, membros/papéis, `tem_papel`, auditoria, planos; testes SQL por papel |
| **P2 Shell + Design System** | `public/index.html`, `public/app.js`, `public/css/tokens.css`, `public/css/base.css`, `public/login.html`, `public/assets/` | contrato | Schibsted Grotesk/Public Sans, tokens da marca, menu por papel, estados (carregando/vazio/erro), login Supabase |
| **P3 DB-financeiro** | `supabase/migrations/010_financeiro*.sql` (contas, parcelas, conciliação, DRE view, `custos_ia`) | P1 | funções tudo-ou-nada baixar/estornar título |
| **P4 Telas financeiro** | `public/telas/financeiro/*` | P2, P3 | pagar, receber, fluxo, conciliação, DRE |
| **P5 Telas legado migradas** | `public/telas/{cadastros,estoque,vendas,compras}/*` (porta de `public/*.html`) | P2 | mesmas funções no shell novo; legado só removido após paridade |
| **P6 Fiscal BIPMS** | `supabase/functions/fiscal-*`, `supabase/migrations/020_fiscal.sql`, `public/telas/fiscal/*` | P1, credenciais | emissão NF-e/NFS-e, baixa automática |
| **P7 CRM/Comunicação/Kanban** | `supabase/migrations/030_crm*.sql`, `public/telas/crm/*`, `automacao/` | P1, P2 | funil, kanban/scrum, n8n por empresa |
| **P8 IA + Stripe + API** | `supabase/functions/{ia-*,stripe-*,api-*}`, `040_*.sql`, `public/telas/relatorios/*` | P3 | OpenRouter server-side com teto/registro de tokens por `empresa_id`; assinaturas |
| **P9 Revisão/Publicar** | `docs/REVISAO.md`, `netlify.toml` | todos | erp-revisao + erp-publicar |

Regras: ninguém edita `app.js`/CSS base fora de P2 (pedir no board); só o coordenador edita `ERP.md`.
Paralelismo inicial: **P1 ∥ P2**, depois **P3 ∥ P5 ∥ P7**, então P4, P6, P8, P9.

## 4. Faltando (credenciais/decisões)
1. Projeto Supabase (URL, anon key; service role só em functions) — ou rodar local via Supabase CLI?
2. BIPMS: conta, credenciais, ambiente homologação, certificado A1.
3. Stripe: chaves teste, planos/preços.
4. OpenRouter: chave (server-side) e teto de gasto por empresa.
5. n8n/WAHA: URL da instância e número WhatsApp.
6. Pasta `web` (shadcn): descartar e seguir HTML/JS puro (erp-telas)?
7. Confirmar `empresa_id` (não renomear para organização) e lista de papéis.
8. Logotipo definitivo (brandbook diz provisório); Netlify como hospedagem?

Obs.: `npx` indisponível na máquina — o skill "using-superpowers" não pôde ser baixado; Node.js precisa ser instalado se for exigido.
