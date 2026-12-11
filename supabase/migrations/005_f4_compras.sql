-- ====================================================================
-- MIGRAÇÃO F4: COMPRAS, ENTRADA DE NOTAS E CUSTO MÉDIO PONDERADO
-- ====================================================================

-- 1. ENUM STATUS COMPRA
do $$
begin
    if not exists (select 1 from pg_type where typname = 'status_compra') then
        create type status_compra as enum ('rascunho', 'pedida', 'recebida', 'cancelada');
    end if;
end $$;

-- 2. TABELA COMPRAS
create table if not exists public.compras (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    numero integer not null,
    fornecedor_id uuid not null references public.fornecedores(id) on delete restrict,
    status status_compra not null default 'rascunho',
    total numeric(12,2) not null default 0.00 check (total >= 0),
    recebida_em timestamptz,
    observacao text,
    created_at timestamptz not null default now(),
    constraint uk_compras_empresa_numero unique (empresa_id, numero)
);
alter table public.compras enable row level security;

-- Trigger para atribuir número sequencial à compra
create or replace function public.fn_compra_atribuir_numero()
returns trigger as $$
begin
    if new.numero is null or new.numero <= 0 then
        new.numero := public.fn_obter_proximo_numero(new.empresa_id, 'compra');
    end if;
    return new;
end;
$$ language plpgsql security definer;

drop trigger if exists trg_compra_atribuir_numero on public.compras;
create trigger trg_compra_atribuir_numero
    before insert on public.compras
    for each row execute function public.fn_compra_atribuir_numero();

-- 3. TABELA COMPRA_ITENS
create table if not exists public.compra_itens (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    compra_id uuid not null references public.compras(id) on delete cascade,
    produto_id uuid not null references public.produtos(id) on delete restrict,
    quantidade numeric(12,4) not null check (quantidade > 0),
    custo_unitario numeric(12,2) not null check (custo_unitario >= 0),
    subtotal numeric(12,2) not null generated always as (quantidade * custo_unitario) stored,
    created_at timestamptz not null default now()
);
alter table public.compra_itens enable row level security;

-- 4. POLÍTICAS RLS PARA COMPRAS E ITENS
drop policy if exists "Todos da empresa leem compras" on public.compras;
create policy "Todos da empresa leem compras" on public.compras
    for select using (public.tem_papel(empresa_id, null));

drop policy if exists "Dono, Gerente e Estoque gerenciam compras" on public.compras;
create policy "Dono, Gerente e Estoque gerenciam compras" on public.compras
    for all using (public.tem_papel(empresa_id, array['dono', 'gerente', 'estoque']));

drop policy if exists "Todos da empresa leem itens de compra" on public.compra_itens;
create policy "Todos da empresa leem itens de compra" on public.compra_itens
    for select using (public.tem_papel(empresa_id, null));

drop policy if exists "Dono, Gerente e Estoque gerenciam itens de compra" on public.compra_itens;
create policy "Dono, Gerente e Estoque gerenciam itens de compra" on public.compra_itens
    for all using (public.tem_papel(empresa_id, array['dono', 'gerente', 'estoque']));

-- 5. PROTEÇÃO DE MÁQUINA DE ESTADOS EM COMPRAS
create or replace function public.fn_proteger_status_compras()
returns trigger as $$
begin
    if old.status = 'cancelada' then
        raise exception 'Compra já está cancelada e não pode sofrer alterações.';
    end if;
    if old.status = 'recebida' then
        raise exception 'Compra recebida é imutável e não pode ser cancelada nem alterada.';
    end if;
    return new;
end;
$$ language plpgsql security definer;

drop trigger if exists trg_proteger_status_compras on public.compras;
create trigger trg_proteger_status_compras
    before update of status on public.compras
    for each row execute function public.fn_proteger_status_compras();

-- 6. TRANSAÇÃO ATÔMICA: receber_compra (ERP-TRANSACOES)
create or replace function public.receber_compra(
    p_compra_id uuid,
    p_vencimentos date[]
)
returns json as $$
declare
    v_compra record;
    v_item record;
    v_produto record;
    v_saldo_anterior numeric(12,4);
    v_custo_anterior numeric(12,2);
    v_novo_custo_medio numeric(12,2);
    v_qtd_total_nova numeric(12,4);
    v_num_parcelas integer;
    v_valor_parcela numeric(12,2);
    v_sobra_centavos numeric(12,2);
    v_i integer;
begin
    -- 1. Permissão: papel estoque, gerente ou dono
    if not public.tem_papel(null, array['dono', 'gerente', 'estoque']) then
        raise exception 'Acesso negado: apenas Dono, Gerente e Estoque podem receber compras.';
    end if;

    -- 2. Trava pessimista da compra
    select * into v_compra from public.compras where id = p_compra_id for update;
    if not found then raise exception 'Compra não encontrada.'; end if;
    if v_compra.status <> 'pedida' then
        raise exception 'Apenas compras com status "pedida" podem ser recebidas. Status atual: %', v_compra.status;
    end if;

    -- 3. Atualizar estoque e recalcular custo médio para cada item
    for v_item in (
        select ci.*, p.tipo, p.nome
        from public.compra_itens ci
        join public.produtos p on p.id = ci.produto_id
        where ci.compra_id = p_compra_id
    ) loop
        if v_item.tipo = 'produto' then
            -- Trava o produto
            select * into v_produto from public.produtos where id = v_item.produto_id for update;

            -- Saldo anterior acumulado
            select coalesce(sum(quantidade), 0) into v_saldo_anterior
            from public.estoque_movimentos
            where produto_id = v_item.produto_id and empresa_id = v_compra.empresa_id;

            v_custo_anterior := coalesce(v_produto.custo_medio, 0.00);

            -- Cálculo do novo custo médio ponderado (RN-06)
            if v_saldo_anterior <= 0 then
                v_novo_custo_medio := v_item.custo_unitario;
            else
                v_qtd_total_nova := v_saldo_anterior + v_item.quantidade;
                v_novo_custo_medio := round(
                    ((v_saldo_anterior * v_custo_anterior) + (v_item.quantidade * v_item.custo_unitario)) / v_qtd_total_nova,
                    2
                );
            end if;

            -- Atualiza o custo médio no produto (nunca digitado)
            update public.produtos
            set custo_medio = v_novo_custo_medio
            where id = v_item.produto_id;

            -- Lança a movimentação de entrada no estoque
            insert into public.estoque_movimentos (
                empresa_id, produto_id, tipo, quantidade, custo_unitario,
                origem, origem_id, motivo, criado_por
            ) values (
                v_compra.empresa_id, v_item.produto_id, 'entrada', v_item.quantidade, v_item.custo_unitario,
                'compra', v_compra.id, 'Recebimento de Compra #' || v_compra.numero, auth.uid()
            );
        end if;
    end loop;

    -- 4. Geração dos títulos a pagar conforme array de vencimentos
    v_num_parcelas := coalesce(array_length(p_vencimentos, 1), 1);
    v_valor_parcela := trunc(v_compra.total / v_num_parcelas, 2);
    v_sobra_centavos := v_compra.total - (v_valor_parcela * v_num_parcelas);

    for v_i in 1..v_num_parcelas loop
        insert into public.titulos (
            empresa_id, tipo, origem, origem_id, fornecedor_id,
            descricao, parcela, valor, vencimento, status
        ) values (
            v_compra.empresa_id, 'pagar', 'compra', v_compra.id, v_compra.fornecedor_id,
            'Compra #' || v_compra.numero || ' - Parcela ' || v_i || '/' || v_num_parcelas,
            v_i,
            case when v_i = 1 then v_valor_parcela + v_sobra_centavos else v_valor_parcela end,
            coalesce(p_vencimentos[v_i], current_date + (v_i * interval '30 days')),
            'aberto'
        );
    end loop;

    -- 5. Atualização de status da compra
    update public.compras
    set status = 'recebida',
        recebida_em = now()
    where id = p_compra_id;

    return json_build_object('sucesso', true, 'compra_id', p_compra_id, 'status', 'recebida');
end;
$$ language plpgsql security definer;

-- 7. TRANSAÇÃO ATÔMICA: cancelar_compra
create or replace function public.cancelar_compra(p_compra_id uuid, p_motivo text)
returns json as $$
declare
    v_compra record;
begin
    select * into v_compra from public.compras where id = p_compra_id for update;
    if not found then raise exception 'Compra não encontrada.'; end if;

    if v_compra.status not in ('rascunho', 'pedida') then
        raise exception 'Apenas compras em "rascunho" ou "pedida" podem ser canceladas. Status: %', v_compra.status;
    end if;

    update public.compras
    set status = 'cancelada',
        observacao = coalesce(observacao || ' | ', '') || 'Cancelada: ' || coalesce(p_motivo, '')
    where id = p_compra_id;

    return json_build_object('sucesso', true, 'compra_id', p_compra_id, 'status', 'cancelada');
end;
$$ language plpgsql security definer;

