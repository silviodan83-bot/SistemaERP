-- ====================================================================
-- MIGRAÇÃO F1: CADASTROS BÁSICOS & CONTROLE DE ACESSO MULTI-TENANT
-- ====================================================================

-- 1. ENUMS (se ainda não existirem)
do $$
begin
    if not exists (select 1 from pg_type where typname = 'tipo_item') then
        create type tipo_item as enum ('produto', 'servico');
    end if;
end $$;

-- 2. TABELA CATEGORIAS
create table if not exists public.categorias (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    nome text not null,
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_categorias_empresa_nome unique (empresa_id, nome)
);

-- 3. TABELA CLIENTES
create table if not exists public.clientes (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    nome text not null,
    documento text not null,
    telefone text,
    email text,
    cidade text,
    ativo boolean not null default true,
    created_at timestamptz not null default now()
);

-- 4. TABELA FORNECEDORES
create table if not exists public.fornecedores (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    nome text not null,
    contato text,
    documento text not null,
    telefone text,
    email text,
    cidade text,
    ativo boolean not null default true,
    created_at timestamptz not null default now()
);

-- 5. TABELA PRODUTOS
create table if not exists public.produtos (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    categoria_id uuid references public.categorias(id) on delete restrict,
    sku text not null,
    nome text not null,
    unidade text not null default 'UN',
    tipo text not null check (tipo in ('produto', 'servico')),
    preco_venda numeric(12,2) not null check (preco_venda >= 0),
    custo_medio numeric(12,2) not null default 0.00 check (custo_medio >= 0),
    estoque_minimo numeric(12,2) not null default 0.00 check (estoque_minimo >= 0),
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_produtos_empresa_sku unique (empresa_id, sku)
);

-- ====================================================================
-- HABILITAÇÃO DE ROW LEVEL SECURITY (RLS)
-- ====================================================================
alter table public.categorias enable row level security;
alter table public.clientes enable row level security;
alter table public.fornecedores enable row level security;
alter table public.produtos enable row level security;

-- ====================================================================
-- POLÍTICAS RLS (erp-banco com tem_papel)
-- ====================================================================

-- LEITURA: Todos os membros ativos da empresa leem
drop policy if exists "Todos leem categorias da empresa" on public.categorias;
create policy "Todos leem categorias da empresa" on public.categorias
    for select using (public.tem_papel(empresa_id, null));

drop policy if exists "Todos leem clientes da empresa" on public.clientes;
create policy "Todos leem clientes da empresa" on public.clientes
    for select using (public.tem_papel(empresa_id, null));

drop policy if exists "Todos leem fornecedores da empresa" on public.fornecedores;
create policy "Todos leem fornecedores da empresa" on public.fornecedores
    for select using (public.tem_papel(empresa_id, null));

drop policy if exists "Todos leem produtos da empresa" on public.produtos;
create policy "Todos leem produtos da empresa" on public.produtos
    for select using (public.tem_papel(empresa_id, null));

-- CLIENTES: Dono, Gerente e Vendedor inserem e editam
drop policy if exists "Dono, Gerente e Vendedor inserem clientes" on public.clientes;
create policy "Dono, Gerente e Vendedor inserem clientes" on public.clientes
    for insert with check (public.tem_papel(empresa_id, array['dono', 'gerente', 'vendedor']));

drop policy if exists "Dono, Gerente e Vendedor editam clientes" on public.clientes;
create policy "Dono, Gerente e Vendedor editam clientes" on public.clientes
    for update using (public.tem_papel(empresa_id, array['dono', 'gerente', 'vendedor']));

-- CATEGORIAS: Dono, Gerente e Estoque gerenciam
drop policy if exists "Dono, Gerente e Estoque gerenciam categorias" on public.categorias;
create policy "Dono, Gerente e Estoque gerenciam categorias" on public.categorias
    for all using (public.tem_papel(empresa_id, array['dono', 'gerente', 'estoque']));

-- FORNECEDORES: Dono, Gerente e Estoque gerenciam
drop policy if exists "Dono, Gerente e Estoque gerenciam fornecedores" on public.fornecedores;
create policy "Dono, Gerente e Estoque gerenciam fornecedores" on public.fornecedores
    for all using (public.tem_papel(empresa_id, array['dono', 'gerente', 'estoque']));

-- PRODUTOS: Dono, Gerente e Estoque gerenciam (insert, update, delete)
drop policy if exists "Dono, Gerente e Estoque gerenciam produtos" on public.produtos;
create policy "Dono, Gerente e Estoque gerenciam produtos" on public.produtos
    for all using (public.tem_papel(empresa_id, array['dono', 'gerente', 'estoque']));

-- ====================================================================
-- REGRA RN-07: PROTEÇÃO DO PREÇO DE VENDA CONTRA EDIÇÃO DE VENDEDOR
-- ====================================================================
create or replace function public.fn_proteger_preco_venda_vendedor()
returns trigger as $$
begin
    if public.tem_papel(new.empresa_id, array['vendedor']) 
       and not public.tem_papel(new.empresa_id, array['dono', 'gerente', 'estoque']) then
        if new.preco_venda <> old.preco_venda then
            raise exception 'RN-07: Vendedor não possui permissão para alterar o preço de venda.';
        end if;
    end if;
    return new;
end;
$$ language plpgsql security definer;

drop trigger if exists trg_proteger_preco_venda on public.produtos;
create trigger trg_proteger_preco_venda
    before update on public.produtos
    for each row execute function public.fn_proteger_preco_venda_vendedor();

