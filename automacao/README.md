# Automações n8n + Evolution API (Simples Sistemas e Gestão)

Todos os fluxos de disparo e atendimento do ERP operam exclusivamente via **n8n**, isolados por `organization_id` (correspondente a `empresa_id` no Postgres) e sem segredos hardcoded.

## Workflows disponíveis

1. `workflows/01_regua_cobranca.json`:
   - Execução diária às 09:00 (`America/Sao_Paulo`).
   - Lê `cobranca_do_dia` no Supabase, gera `chave_idempotencia` determinística (`cobranca-<empresa_id>-<titulo_id>-<etapa>`), envia e-mail no tom de voz da marca e registra o envio em `cobranca_envios` e `comunicacao_mensagens`.
2. `workflows/02_bot_financeiro_whatsapp.json`:
   - Webhook Evolution API v2 por organização (`org-<organization_id>`).
   - Consulta `titulos` e `cobranca_do_dia` filtrando estritamente por `empresa_id = <organization_id>`.
   - Responde pelo endpoint Evolution API v2 (`/message/sendText/org-<organization_id>`).
3. `workflows/03_disparo_comunicacao_erp.json`:
   - Webhook chamado pela Edge Function `supabase/functions/n8n-webhook` (`N8N_WEBHOOK_URL`).
   - Valida `organization_id` e `chave_idempotencia`.
   - Roteia `whatsapp` (Evolution API v2 `org-<organization_id>`) ou `email` (SMTP).
   - Envia callback assinado (`x-n8n-secret` + `x-n8n-callback: 1`) para `callback_url` atualizando `comunicacao_mensagens` para `entregue` ou `erro`.

## Credenciais necessárias no n8n (nunca salvar em JSON)

- **Supabase** (`SUA_CREDENCIAL_SUPABASE_ID`): URL + Service Role Key do Supabase.
- **Evolution API Key** (`SUA_CREDENCIAL_EVOLUTION_ID`): HTTP Header Auth com nome `apikey` e valor de `AUTHENTICATION_API_KEY` (`infra/.env`).
- **SMTP** (`SUA_CREDENCIAL_SMTP_ID`): servidor SMTP da empresa ou Mailpit local.
- **ERP Webhook Secret** (`SUA_CREDENCIAL_N8N_CALLBACK_ID`): HTTP Header Auth com nome `x-n8n-secret` e valor igual a `N8N_WEBHOOK_SECRET` configurado na Edge Function `n8n-webhook`.
