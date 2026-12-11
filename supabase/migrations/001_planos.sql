-- ====================================================================
-- MIGRAÇÃO 001: PLANOS SaaS e assinatura por empresa
-- (Stripe é ligado em P8; aqui só o catálogo e o vínculo.)
-- ====================================================================

create table if not exists public.planos (
    id text primary key,                       -- 'gratis', 'essencial', 'pro'
    nome text not null,
    preco_mensal numeric(12,2) not null default 0 check (preco_mensal >= 0),
    limite_usuarios integer,                   -- null = ilimitado
    limite_ia_centavos integer not null default 0 check (limite_ia_centavos >= 0), -- teto mensal OpenRouter
    stripe_price_id text,
    ativo boolean not null default true
);

insert into public.planos (id, nome, preco_mensal, limite_usuarios, limite_ia_centavos) values
    ('gratis',    'Grátis',     0.00,  2,    0),
    ('essencial', 'Essencial', 99.00,  5,  500),
    ('pro',       'Pro',      249.00, null, 2000)
on conflict (id) do nothing;

create table if not exists public.assinaturas (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null unique references public.empresas(id) on delete cascade,
    plano_id text not null references public.planos(id) on delete restrict,
    status text not null default 'trial' check (status in ('trial','ativa','inadimplente','cancelada')),
    inicio date not null default current_date,
    fim_trial date default (current_date + 14),
    stripe_customer_id text,
    stripe_subscription_id text,
    created_at timestamptz not null default now()
);

alter table public.planos      enable row level security;
alter table public.assinaturas enable row level security;

drop policy if exists "Autenticados leem planos ativos" on public.planos;
create policy "Autenticados leem planos ativos" on public.planos
    for select using (ativo);

drop policy if exists "Membros leem assinatura da empresa" on public.assinaturas;
create policy "Membros leem assinatura da empresa" on public.assinaturas
    for select using (public.tem_papel(empresa_id, null::text[]));
-- Escrita só via service_role (webhook Stripe / função de onboarding).

revoke all on public.planos, public.assinaturas from anon;
revoke insert, update, delete, truncate on public.planos, public.assinaturas from authenticated;
grant select on public.planos, public.assinaturas to authenticated;

drop trigger if exists trg_auditar_assinaturas on public.assinaturas;
create trigger trg_auditar_assinaturas after insert or update or delete on public.assinaturas
    for each row execute function public.fn_auditar();
