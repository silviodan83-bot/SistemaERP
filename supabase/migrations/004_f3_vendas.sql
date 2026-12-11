-- ====================================================================
-- MIGRAÇÃO F3: VENDAS, FATURAMENTO, TÍTULOS E TRANSAÇÕES SEGURAS
-- ====================================================================

-- 1. ENUMS
do $$
begin
    if not exists (select 1 from pg_type where typname = 'status_venda') then
        create type status_venda as enum ('orcamento', 'pedido', 'faturada', 'cancelada');
    end if;
    if not exists (select 1 from pg_type where typname = 'tipo_titulo') then
        create type tipo_titulo as enum ('receber', 'pagar');
    end if;
    if not exists (select 1 from pg_type where typname = 'origem_titulo') then
        create type origem_titulo as enum ('venda', 'compra', 'avulso');
    end if;
    if not exists (select 1 from pg_type where typname = 'status_titulo') then
        create type status_titulo as enum ('aberto', 'pago', 'cancelado');
    end if;
end $$;

-- 2. TABELA CONTADORES
create table if not exists public.contadores (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    tipo text not null,
    ultimo_numero integer not null default 0,
    constraint uk_contadores_empresa_tipo unique (empresa_id, tipo)
);
alter table public.contadores enable row level security;
revoke all on public.contadores from public, authenticated;

create or replace function public.fn_obter_proximo_numero(p_empresa_id uuid, p_tipo text)
returns integer as $$
declare
    v_num integer;
begin
    insert into public.contadores (empresa_id, tipo, ultimo_numero)
    values (p_empresa_id, p_tipo, 1)
    on conflict (empresa_id, tipo)
    do update set ultimo_numero = public.contadores.ultimo_numero + 1
    returning ultimo_numero into v_num;
    return v_num;
end;
$$ language plpgsql security definer;

-- 3. TABELA VENDAS
create table if not exists public.vendas (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    numero integer not null,
    cliente_id uuid not null references public.clientes(id) on delete restrict,
    vendedor_id uuid not null references auth.users(id) on delete restrict,
    status status_venda not null default 'orcamento',
    desconto numeric(12,2) not null default 0.00 check (desconto >= 0),
    parcelas integer not null default 1 check (parcelas between 1 and 12),
    forma_pagamento text not null,
    total numeric(12,2) not null default 0.00 check (total >= 0),
    faturada_em timestamptz,
    observacao text,
    created_at timestamptz not null default now(),
    constraint uk_vendas_empresa_numero unique (empresa_id, numero)
);
alter table public.vendas enable row level security;

create or replace function public.fn_venda_atribuir_numero()
returns trigger as $$
begin
    if new.numero is null or new.numero <= 0 then
        new.numero := public.fn_obter_proximo_numero(new.empresa_id, 'venda');
    end if;
    return new;
end;
$$ language plpgsql security definer;

drop trigger if exists trg_venda_atribuir_numero on public.vendas;
create trigger trg_venda_atribuir_numero
    before insert on public.vendas
    for each row execute function public.fn_venda_atribuir_numero();

-- 4. TABELA VENDA_ITENS
create table if not exists public.venda_itens (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    venda_id uuid not null references public.vendas(id) on delete cascade,
    produto_id uuid not null references public.produtos(id) on delete restrict,
    quantidade numeric(12,4) not null check (quantidade > 0),
    preco_unitario numeric(12,2) not null check (preco_unitario >= 0),
    subtotal numeric(12,2) not null generated always as (quantidade * preco_unitario) stored,
    created_at timestamptz not null default now()
);
alter table public.venda_itens enable row level security;

create or replace function public.fn_bloquear_itens_venda_fechada()
returns trigger as $$
declare
    v_status status_venda;
    v_empresa uuid;
begin
    v_empresa := coalesce(new.empresa_id, old.empresa_id);
    select status into v_status from public.vendas where id = coalesce(new.venda_id, old.venda_id);
    
    if v_status in ('faturada', 'cancelada') then
        raise exception 'Itens não podem ser alterados em venda %.', v_status;
    end if;
    
    if TG_OP = 'INSERT' then
        select preco_venda into new.preco_unitario from public.produtos where id = new.produto_id and empresa_id = v_empresa;
    end if;
    return new;
end;
$$ language plpgsql security definer;

drop trigger if exists trg_bloquear_itens_venda_fechada on public.venda_itens;
create trigger trg_bloquear_itens_venda_fechada
    before insert or update or delete on public.venda_itens
    for each row execute function public.fn_bloquear_itens_venda_fechada();

-- 5. TABELA TITULOS
create table if not exists public.titulos (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    tipo tipo_titulo not null,
    origem origem_titulo not null,
    origem_id uuid,
    cliente_id uuid references public.clientes(id) on delete restrict,
    fornecedor_id uuid references public.fornecedores(id) on delete restrict,
    descricao text not null,
    parcela integer not null default 1,
    valor numeric(12,2) not null check (valor > 0),
    vencimento date not null,
    status status_titulo not null default 'aberto',
    pago_em timestamptz,
    valor_pago numeric(12,2) check (valor_pago is null or valor_pago >= 0),
    forma text,
    created_at timestamptz not null default now()
);
alter table public.titulos enable row level security;

-- POLÍTICAS RLS
drop policy if exists "Todos leem vendas da sua empresa" on public.vendas;
create policy "Todos leem vendas da sua empresa" on public.vendas
    for select using (public.tem_papel(empresa_id, null));

drop policy if exists "Dono, Gerente e Vendedor inserem e editam vendas" on public.vendas;
create policy "Dono, Gerente e Vendedor inserem e editam vendas" on public.vendas
    for all using (public.tem_papel(empresa_id, array['dono', 'gerente', 'vendedor']))
    with check (status in ('orcamento', 'pedido'));

drop policy if exists "Todos leem itens de venda da sua empresa" on public.venda_itens;
create policy "Todos leem itens de venda da sua empresa" on public.venda_itens
    for select using (public.tem_papel(empresa_id, null));

drop policy if exists "Dono, Gerente e Vendedor inserem e editam itens de venda" on public.venda_itens;
create policy "Dono, Gerente e Vendedor inserem e editam itens de venda" on public.venda_itens
    for all using (public.tem_papel(empresa_id, array['dono', 'gerente', 'vendedor']));

drop policy if exists "Dono, Gerente e Financeiro leem todos os titulos" on public.titulos;
create policy "Dono, Gerente e Financeiro leem todos os titulos" on public.titulos
    for select using (public.tem_papel(empresa_id, array['dono', 'gerente', 'financeiro']));

drop policy if exists "Vendedor le apenas titulos a receber" on public.titulos;
create policy "Vendedor le apenas titulos a receber" on public.titulos
    for select using (public.tem_papel(empresa_id, array['vendedor']) and tipo = 'receber');

-- 6. PROTEÇÃO DE STATUS
create or replace function public.fn_proteger_status_vendas()
returns trigger as $$
begin
    if old.status = 'cancelada' then
        raise exception 'Venda já está cancelada e não pode mudar de status.';
    end if;
    if old.status = 'faturada' and new.status <> 'cancelada' then
        raise exception 'Venda faturada só pode transitar para cancelada.';
    end if;
    if old.status = 'orcamento' and new.status not in ('orcamento', 'pedido', 'cancelada') then
        raise exception 'Orçamento deve ser confirmado para pedido antes de faturar.';
    end if;
    return new;
end;
$$ language plpgsql security definer;

drop trigger if exists trg_proteger_status_vendas on public.vendas;
create trigger trg_proteger_status_vendas
    before update of status on public.vendas
    for each row execute function public.fn_proteger_status_vendas();

-- 7. FATURAR VENDA (TUDO OU NADA)
create or replace function public.faturar_venda(p_venda_id uuid)
returns json as $$
declare
    v_venda record;
    v_item record;
    v_valor_parcela numeric(12,2);
    v_centavos_sobra numeric(12,2);
    v_i integer;
begin
    select * into v_venda from public.vendas where id = p_venda_id for update;
    if not found then raise exception 'Venda não encontrada.'; end if;
    if v_venda.status <> 'pedido' then
        raise exception 'Apenas vendas em estado "pedido" podem ser faturadas. Status: %', v_venda.status;
    end if;
    if v_venda.total <= 0 then raise exception 'Total da venda inválido.'; end if;

    for v_item in (select vi.*, p.tipo from public.venda_itens vi join public.produtos p on p.id = vi.produto_id where vi.venda_id = p_venda_id) loop
        if v_item.tipo = 'produto' then
            insert into public.estoque_movimentos (
                empresa_id, produto_id, tipo, quantidade, custo_unitario,
                origem, origem_id, motivo, criado_por
            ) values (
                v_venda.empresa_id, v_item.produto_id, 'saida', -v_item.quantidade, 0.00,
                'venda', v_venda.id, 'Faturamento da Venda #' || v_venda.numero, auth.uid()
            );
        end if;
    end loop;

    v_valor_parcela := trunc(v_venda.total / v_venda.parcelas, 2);
    v_centavos_sobra := v_venda.total - (v_valor_parcela * v_venda.parcelas);

    for v_i in 1..v_venda.parcelas loop
        insert into public.titulos (
            empresa_id, tipo, origem, origem_id, cliente_id,
            descricao, parcela, valor, vencimento, status, forma
        ) values (
            v_venda.empresa_id, 'receber', 'venda', v_venda.id, v_venda.cliente_id,
            'Venda #' || v_venda.numero || ' - Parcela ' || v_i || '/' || v_venda.parcelas,
            v_i,
            case when v_i = 1 then v_valor_parcela + v_centavos_sobra else v_valor_parcela end,
            current_date + (v_i * interval '30 days'),
            'aberto',
            v_venda.forma_pagamento
        );
    end loop;

    update public.vendas set status = 'faturada', faturada_em = now() where id = p_venda_id;
    return json_build_object('sucesso', true, 'venda_id', p_venda_id, 'status', 'faturada');
end;
$$ language plpgsql security definer;

-- 8. CANCELAR VENDA
create or replace function public.cancelar_venda(p_venda_id uuid, p_motivo text)
returns json as $$
declare
    v_venda record;
    v_item record;
begin
    select * into v_venda from public.vendas where id = p_venda_id for update;
    if not found then raise exception 'Venda não encontrada.'; end if;
    if v_venda.status = 'cancelada' then raise exception 'Venda já está cancelada.'; end if;

    if v_venda.status = 'faturada' then
        for v_item in (select vi.*, p.tipo from public.venda_itens vi join public.produtos p on p.id = vi.produto_id where vi.venda_id = p_venda_id) loop
            if v_item.tipo = 'produto' then
                insert into public.estoque_movimentos (
                    empresa_id, produto_id, tipo, quantidade, origem, origem_id, motivo, criado_por
                ) values (
                    v_venda.empresa_id, v_item.produto_id, 'entrada', v_item.quantidade,
                    'cancelamento', v_venda.id, 'Cancelamento da Venda #' || v_venda.numero || ': ' || coalesce(p_motivo, ''), auth.uid()
                );
            end if;
        end loop;

        update public.titulos set status = 'cancelado' where origem = 'venda' and origem_id = v_venda.id and status = 'aberto';
    end if;

    update public.vendas
    set status = 'cancelada',
        observacao = coalesce(observacao || ' | ', '') || 'Cancelada: ' || coalesce(p_motivo, '')
    where id = p_venda_id;

    return json_build_object('sucesso', true, 'venda_id', p_venda_id, 'status', 'cancelada');
end;
$$ language plpgsql security definer;

