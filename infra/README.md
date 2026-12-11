# Infra local (n8n + Evolution API + Supabase local)

Pré-requisitos: Docker Desktop rodando (WSL2) e Node.js LTS.

## 1. n8n + Evolution API (`infra/docker-compose.yml`)

### Subir / parar
```powershell
cd infra
copy .env.example .env   # só se .env não existir; preencha com valores aleatórios
docker compose up -d
docker compose ps
docker compose logs -f evolution-api
docker compose down        # para (dados ficam nos volumes)
docker compose down -v     # CUIDADO: apaga os dados
```

### URLs
- **n8n**: http://localhost:5678 (cria o usuário dono no primeiro acesso; `TZ=America/Sao_Paulo`)
- **Evolution API v2**: http://localhost:8080 (header `apikey: <AUTHENTICATION_API_KEY>`)
- **Evolution Manager**: http://localhost:8080/manager

### Conectar Evolution ao n8n (webhook)
1. No n8n crie um workflow com nó **Webhook** (POST), ex. caminho `whatsapp/<organization_id>`.
2. Crie a instância e configure o webhook:
```powershell
$h = @{ apikey = "<AUTHENTICATION_API_KEY>" }
Invoke-RestMethod -Method Post -Uri http://localhost:8080/instance/create -Headers $h -ContentType 'application/json' -Body '{"instanceName":"org-<organization_id>","integration":"WHATSAPP-BAILEYS","qrcode":true}'
Invoke-RestMethod -Method Post -Uri http://localhost:8080/webhook/set/org-<organization_id> -Headers $h -ContentType 'application/json' -Body '{"webhook":{"enabled":true,"url":"http://n8n:5678/webhook/whatsapp/<organization_id>","events":["MESSAGES_UPSERT"]}}'
```
Dentro da rede do compose use `http://n8n:5678`; de fora, `http://localhost:5678`.

> **Importante:** todo webhook deve carregar o `organization_id` (correspondente ao `empresa_id` do ERP, no caminho da URL e/ou no nome da instância) para o n8n gravar no ERP isolando por empresa. Nunca use um webhook compartilhado entre empresas.

Segredos ficam em `infra/.env` (ignorado pelo `.gitignore`).

---

## 2. Supabase local (via Supabase CLI + Docker)

Para subir a stack completa do Supabase localmente (Postgres, Auth/GoTrue, PostgREST, Studio, Edge Functions) aplicando `supabase/migrations/`:

```powershell
.\infra\supabase.ps1 start    # inicializa config.toml (se faltar) e sobe containers Supabase
.\infra\supabase.ps1 status   # exibe API URL, anon key, service_role key e DB URL
.\infra\supabase.ps1 reset    # reaplica todas as migrations do zero + seed
.\infra\supabase.ps1 stop     # para os containers do Supabase local
```

Portas padrão do Supabase CLI:
- API / Kong (`SUPABASE_URL`): http://127.0.0.1:54321
- Postgres (`DB URL`): `postgresql://postgres:postgres@127.0.0.1:54322/postgres`
- Studio: http://127.0.0.1:54323
- Inbucket (e-mails de teste Auth): http://127.0.0.1:54324
