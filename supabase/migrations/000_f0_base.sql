-- ====================================================================
-- MIGRAÇÃO F0: BASE MULTI-TENANT (empresas, perfis, membros/papéis,
-- tem_papel(), empresa_atual(), auditoria)
-- Idempotente. Pré-requisito de todas as migrações 0xx seguintes.
-- Papéis aceitos: contrato novo (admin, financeiro, vendedor, estoquista,
-- comprador) + legados usados por F1–F7 (dono, gerente, estoque).
-- ====================================================================

create extension if not exists pgcrypto;

-- 1. EMPRESAS --------------------------------------------------------
create table if not exists public.empresas (
    id uuid primary key default gen_random_uuid(),
    nome text not null,
    cnpj text,
    endereco text,
    telefone text,
    email text,
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_empresas_cnpj unique (cnpj)
);

-- 2. PERFIS (1:1 com auth.users) -------------------------------------
create table if not exists public.perfis (
    id uuid primary key references auth.users(id) on delete cascade,
    nome text,
    email text,
    empresa_padrao_id uuid references public.empresas(id) on delete set null,
    created_at timestamptz not null default now()
);

-- 3. MEMBROS (usuário x empresa x papel) -----------------------------
-- Coluna user_id alinhada a public/app.js e prisma/schema.prisma.
create table if not exists public.membros (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    user_id uuid not null references auth.users(id) on delete cascade,
    papel text not null check (papel in (
        'admin', 'financeiro', 'vendedor', 'estoquista', 'comprador',
        'dono', 'gerente', 'estoque')),
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_membros unique (empresa_id, user_id, papel)
);
create index if not exists idx_membros_user on public.membros(user_id) where ativo;

-- 4. FUNÇÕES DE ACESSO -----------------------------------------------
-- tem_papel(empresa, papeis text[]) e sobrecarga tem_papel(empresa, papel text):
--   empresa NULL => fail-closed (retorna FALSE; impede vazamento em colunas nullable)
--   papeis  NULL => qualquer papel (basta ser membro ativo da empresa informada)
--   Equivalências entre contrato novo e políticas legadas F1–F7:
--     admin ⇔ dono/gerente; estoquista ⇔ estoque; comprador ⇒ estoque (F4 compras).
create or replace function public.tem_papel(p_empresa_id uuid, p_papeis text[])
returns boolean
language sql stable security definer set search_path = public, pg_temp
as $$
    select exists (
        select 1
          from public.membros m
          join public.empresas e on e.id = m.empresa_id and e.ativo
         where m.user_id = auth.uid()
           and m.ativo
           and p_empresa_id is not null
           and m.empresa_id = p_empresa_id
           and (
                p_papeis is null
             or m.papel = any(p_papeis)
             or (m.papel = 'admin'       and p_papeis && array['dono','gerente'])
             or (m.papel in ('dono','gerente') and p_papeis && array['admin'])
             or (m.papel = 'estoquista'  and p_papeis && array['estoque'])
             or (m.papel = 'estoque'     and p_papeis && array['estoquista'])
             or (m.papel = 'comprador'   and p_papeis && array['estoque'])
           )
    );
$$;

create or replace function public.tem_papel(p_empresa_id uuid, p_papel text)
returns boolean
language sql stable security definer set search_path = public, pg_temp
as $$
    select public.tem_papel(
        p_empresa_id,
        case when p_papel is null then null::text[] else array[p_papel] end
    );
$$;

create or replace function public.empresa_atual()
returns uuid
language sql stable security definer set search_path = public, pg_temp
as $$
    select coalesce(
        (select p.empresa_padrao_id from public.perfis p
          where p.id = auth.uid()
            and exists (select 1 from public.membros m
                         join public.empresas e on e.id = m.empresa_id and e.ativo
                         where m.user_id = p.id and m.empresa_id = p.empresa_padrao_id and m.ativo)),
        (select m.empresa_id from public.membros m
          join public.empresas e on e.id = m.empresa_id and e.ativo
          where m.user_id = auth.uid() and m.ativo
          order by m.created_at limit 1)
    );
$$;

revoke all on function public.tem_papel(uuid, text[]) from public, anon;
revoke all on function public.tem_papel(uuid, text)   from public, anon;
revoke all on function public.empresa_atual()         from public, anon;
grant execute on function public.tem_papel(uuid, text[]) to authenticated;
grant execute on function public.tem_papel(uuid, text)   to authenticated;
grant execute on function public.empresa_atual()         to authenticated;

-- 5. PERFIL AUTOMÁTICO NO SIGNUP -------------------------------------
create or replace function public.fn_criar_perfil()
returns trigger language plpgsql security definer set search_path = public, pg_temp
as $$
begin
    insert into public.perfis (id, email, nome)
    values (new.id, new.email, coalesce(new.raw_user_meta_data->>'nome', new.email))
    on conflict (id) do nothing;
    return new;
end;
$$;
revoke all on function public.fn_criar_perfil() from public, anon, authenticated;

drop trigger if exists trg_criar_perfil on auth.users;
create trigger trg_criar_perfil after insert on auth.users
    for each row execute function public.fn_criar_perfil();

-- 6. AUDITORIA -------------------------------------------------------
create table if not exists public.auditoria (
    id bigint generated always as identity primary key,
    empresa_id uuid references public.empresas(id) on delete cascade,
    user_id uuid default auth.uid(),
    tabela text not null,
    registro_id text,
    acao text not null check (acao in ('INSERT','UPDATE','DELETE')),
    dados_antes jsonb,
    dados_depois jsonb,
    criado_em timestamptz not null default now()
);
create index if not exists idx_auditoria_empresa on public.auditoria(empresa_id, criado_em desc);

create or replace function public.fn_auditar()
returns trigger language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_old jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
    v_new jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
    v_row jsonb := coalesce(v_new, v_old);
begin
    insert into public.auditoria (empresa_id, user_id, tabela, registro_id, acao, dados_antes, dados_depois)
    values (
        case when tg_table_name = 'empresas' then (v_row->>'id')::uuid
             else (v_row->>'empresa_id')::uuid end,
        auth.uid(),
        tg_table_name, v_row->>'id', tg_op, v_old, v_new);
    return coalesce(new, old);
end;
$$;
revoke all on function public.fn_auditar() from public, anon, authenticated;

drop trigger if exists trg_auditar_empresas on public.empresas;
create trigger trg_auditar_empresas after insert or update or delete on public.empresas
    for each row execute function public.fn_auditar();
drop trigger if exists trg_auditar_membros on public.membros;
create trigger trg_auditar_membros after insert or update or delete on public.membros
    for each row execute function public.fn_auditar();

-- 7. ONBOARDING ATÔMICO (erp-transacoes) -----------------------------
-- Permite que usuário autenticado crie nova empresa + vínculo admin tudo-ou-nada.
create or replace function public.criar_empresa(
    p_nome text,
    p_cnpj text default null,
    p_endereco text default null
)
returns uuid
language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_uid uuid := auth.uid();
    v_emp uuid;
begin
    if v_uid is null then
        raise exception 'Usuário não autenticado.';
    end if;
    if p_nome is null or btrim(p_nome) = '' then
        raise exception 'Nome da empresa é obrigatório.';
    end if;

    insert into public.empresas (nome, cnpj, endereco)
    values (btrim(p_nome), nullif(btrim(p_cnpj), ''), nullif(btrim(p_endereco), ''))
    returning id into v_emp;

    insert into public.membros (empresa_id, user_id, papel)
    values (v_emp, v_uid, 'admin');

    update public.perfis
       set empresa_padrao_id = coalesce(empresa_padrao_id, v_emp)
     where id = v_uid;

    return v_emp;
end;
$$;
revoke all on function public.criar_empresa(text, text, text) from public, anon;
grant execute on function public.criar_empresa(text, text, text) to authenticated;

-- 8. RLS -------------------------------------------------------------
alter table public.empresas  enable row level security;
alter table public.perfis    enable row level security;
alter table public.membros   enable row level security;
alter table public.auditoria enable row level security;

drop policy if exists "Membros leem a empresa" on public.empresas;
create policy "Membros leem a empresa" on public.empresas
    for select using (public.tem_papel(id, null::text[]));
drop policy if exists "Admin edita a empresa" on public.empresas;
create policy "Admin edita a empresa" on public.empresas
    for update using (public.tem_papel(id, array['admin']))
    with check (public.tem_papel(id, array['admin']));

drop policy if exists "Usuário lê o próprio perfil e colegas" on public.perfis;
create policy "Usuário lê o próprio perfil e colegas" on public.perfis
    for select using (
        id = auth.uid()
        or exists (select 1 from public.membros m
                    where m.user_id = perfis.id and public.tem_papel(m.empresa_id, null::text[])));
drop policy if exists "Usuário edita o próprio perfil" on public.perfis;
create policy "Usuário edita o próprio perfil" on public.perfis
    for update using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists "Membros leem membros da empresa" on public.membros;
create policy "Membros leem membros da empresa" on public.membros
    for select using (user_id = auth.uid() or public.tem_papel(empresa_id, null::text[]));
drop policy if exists "Admin gerencia membros" on public.membros;
create policy "Admin gerencia membros" on public.membros
    for all using (public.tem_papel(empresa_id, array['admin']))
    with check (public.tem_papel(empresa_id, array['admin']));

drop policy if exists "Admin lê auditoria" on public.auditoria;
create policy "Admin lê auditoria" on public.auditoria
    for select using (public.tem_papel(empresa_id, array['admin']));

-- 9. GRANTS E DEFAULT PRIVILEGES -------------------------------------
-- F1–F4 assumem os default privileges padrão do Supabase para `authenticated`
-- (e revogam explicitamente o que não pode, ex.: contadores, update/delete em estoque_movimentos).
-- Aqui garantimos isso mesmo em Postgres puro e bloqueamos `anon` por padrão.
alter default privileges in schema public revoke all on tables from anon;
alter default privileges in schema public grant select, insert, update, delete on tables to authenticated;
alter default privileges in schema public grant usage, select on sequences to authenticated;

revoke all on public.empresas, public.perfis, public.membros, public.auditoria from anon;
revoke insert, delete, truncate on public.empresas, public.perfis from authenticated;
revoke insert, update, delete, truncate on public.auditoria from authenticated;
grant select, update on public.empresas to authenticated;
grant select, update on public.perfis to authenticated;
grant select, insert, update, delete on public.membros to authenticated;
grant select on public.auditoria to authenticated;
