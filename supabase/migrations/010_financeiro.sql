-- ==============================================================================
-- MIGRAÇÃO 010: MÓDULO FINANCEIRO COMPLETO + GOVERNANÇA DE CUSTOS IA (OPENROUTER)
-- Idempotente. Segue erp-banco, erp-transacoes, erp-testes e AGENTS.md.
-- Escopo P3:
--   1. categorias_financeiras (DRE), centros_custo, contas_bancarias (saldo real)
--   2. titulos (evolução aditiva sobre F3) + parcelas (pagar/receber, máquina de estados)
--      + sincronização automática com faturar_venda / receber_compra / cancelamentos
--   3. baixas_parcelas + extratos_bancarios (conciliação) + RPCs tudo-ou-nada:
--      criar_titulo_parcelado, baixar_parcela, estornar_baixa, conciliar_extrato,
--      baixar_titulo, estornar_titulo
--   4. Views security_invoker=true: vw_fluxo_caixa (hoje + 30/60/90 dias reais),
--      vw_dre_mensal
--   5. Governança OpenRouter (AGENTS.md): custos_ia + verificar_orcamento_ia +
--      registrar_consumo_ia (nunca bloqueia fluxo financeiro principal; falha amigável)
-- ==============================================================================

-- 0. EXTENSÃO DO ENUM origem_titulo PARA SUPORTAR 'ia' ----------------
do $$
begin
    if exists (select 1 from pg_type where typname = 'origem_titulo')
       and not exists (
           select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid
            where t.typname = 'origem_titulo' and e.enumlabel = 'ia'
       ) then
        alter type public.origem_titulo add value 'ia';
    end if;
end $$;

-- 1. CATEGORIAS FINANCEIRAS, CENTROS DE CUSTO E CONTAS BANCÁRIAS ------

create table if not exists public.categorias_financeiras (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    codigo text,
    nome text not null,
    tipo text not null check (tipo in ('receita', 'despesa')),
    grupo_dre text not null check (grupo_dre in (
        'receita_bruta',
        'deducoes_impostos_das',
        'custos_operacionais',
        'despesas_operacionais',
        'despesas_ia',
        'despesas_financeiras',
        'receitas_financeiras',
        'outras'
    )),
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_cat_fin_empresa_nome unique (empresa_id, nome)
);
create index if not exists idx_cat_fin_empresa on public.categorias_financeiras(empresa_id);

create table if not exists public.centros_custo (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    codigo text,
    nome text not null,
    departamento text,
    orcamento_ia_centavos integer check (orcamento_ia_centavos is null or orcamento_ia_centavos >= 0),
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_centros_custo_empresa_nome unique (empresa_id, nome)
);
create index if not exists idx_centros_custo_empresa on public.centros_custo(empresa_id);

create table if not exists public.contas_bancarias (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    nome text not null,
    banco text,
    agencia text,
    conta text,
    tipo text not null default 'corrente' check (tipo in ('corrente', 'poupanca', 'caixa', 'pagamento')),
    saldo_inicial numeric(12,2) not null default 0.00,
    data_saldo_inicial date not null default current_date,
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_contas_bancarias_empresa_nome unique (empresa_id, nome)
);
create index if not exists idx_contas_bancarias_empresa on public.contas_bancarias(empresa_id);

-- 2. EVOLUÇÃO ADITIVA DE TITULOS + TABELA PARCELAS --------------------
-- Mantém 100% das colunas originais de F3/F9 e adiciona vínculos financeiros completos.
alter table public.titulos
    add column if not exists numero integer,
    add column if not exists venda_id uuid references public.vendas(id) on delete restrict,
    add column if not exists compra_id uuid references public.compras(id) on delete restrict,
    add column if not exists categoria_id uuid references public.categorias_financeiras(id) on delete restrict,
    add column if not exists centro_custo_id uuid references public.centros_custo(id) on delete restrict,
    add column if not exists conta_bancaria_id uuid references public.contas_bancarias(id) on delete restrict,
    add column if not exists total_parcelas integer not null default 1 check (total_parcelas >= 1),
    add column if not exists competencia date,
    add column if not exists observacao text;

create index if not exists idx_titulos_empresa_venc on public.titulos(empresa_id, tipo, status, vencimento);

-- Numeração sequencial automática + preenchimento de venda_id/compra_id a partir de origem/origem_id
create or replace function public.fn_titulo_preparar()
returns trigger
language plpgsql security definer set search_path = public, pg_temp
as $$
begin
    if new.numero is null or new.numero <= 0 then
        new.numero := public.fn_obter_proximo_numero(new.empresa_id, 'titulo');
    end if;
    if new.competencia is null then
        new.competencia := date_trunc('month', coalesce(new.vencimento, current_date))::date;
    end if;
    if new.venda_id is null and new.origem = 'venda' and new.origem_id is not null then
        if exists (select 1 from public.vendas v where v.id = new.origem_id and v.empresa_id = new.empresa_id) then
            new.venda_id := new.origem_id;
        end if;
    end if;
    if new.compra_id is null and new.origem = 'compra' and new.origem_id is not null then
        if exists (select 1 from public.compras c where c.id = new.origem_id and c.empresa_id = new.empresa_id) then
            new.compra_id := new.origem_id;
        end if;
    end if;
    return new;
end;
$$;
revoke all on function public.fn_titulo_preparar() from public, anon, authenticated;

drop trigger if exists trg_titulo_preparar on public.titulos;
create trigger trg_titulo_preparar
    before insert on public.titulos
    for each row execute function public.fn_titulo_preparar();

-- Proteção de máquina de estados em titulos
create or replace function public.fn_proteger_status_titulos()
returns trigger
language plpgsql security definer set search_path = public, pg_temp
as $$
begin
    if old.status = 'cancelado' and new.status <> 'cancelado' then
        raise exception 'Título cancelado não pode voltar a ficar ativo.';
    end if;
    if old.status = 'pago' and new.status = 'cancelado' then
        raise exception 'Título já pago não pode ser cancelado sem estorno prévio da baixa.';
    end if;
    if new.status = 'cancelado' and exists (
        select 1 from public.parcelas where titulo_id = old.id and valor_pago > 0
    ) then
        raise exception 'Estorne as baixas do título antes de cancelá-lo.';
    end if;
    return new;
end;
$$;
revoke all on function public.fn_proteger_status_titulos() from public, anon, authenticated;

drop trigger if exists trg_proteger_status_titulos on public.titulos;
create trigger trg_proteger_status_titulos
    before update of status on public.titulos
    for each row execute function public.fn_proteger_status_titulos();

-- TABELA PARCELAS (cronograma financeiro real de pagar/receber)
create table if not exists public.parcelas (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    titulo_id uuid not null references public.titulos(id) on delete cascade,
    tipo tipo_titulo not null,
    numero integer not null default 1 check (numero >= 1),
    total_parcelas integer not null default 1 check (total_parcelas >= 1),
    descricao text not null,
    cliente_id uuid references public.clientes(id) on delete restrict,
    fornecedor_id uuid references public.fornecedores(id) on delete restrict,
    venda_id uuid references public.vendas(id) on delete restrict,
    compra_id uuid references public.compras(id) on delete restrict,
    categoria_id uuid references public.categorias_financeiras(id) on delete restrict,
    centro_custo_id uuid references public.centros_custo(id) on delete restrict,
    conta_bancaria_id uuid references public.contas_bancarias(id) on delete restrict,
    competencia date not null default (date_trunc('month', current_date)::date),
    vencimento date not null,
    valor numeric(12,2) not null check (valor > 0),
    valor_pago numeric(12,2) not null default 0.00 check (valor_pago >= 0),
    saldo_aberto numeric(12,2) generated always as (greatest(valor - valor_pago, 0.00)) stored,
    status text not null default 'aberta' check (status in ('aberta', 'parcial', 'paga', 'cancelada')),
    pago_em timestamptz,
    forma_pagamento text,
    created_at timestamptz not null default now(),
    constraint uk_parcelas_titulo_numero unique (titulo_id, numero)
);
create index if not exists idx_parcelas_empresa_venc on public.parcelas(empresa_id, tipo, status, vencimento);
create index if not exists idx_parcelas_titulo on public.parcelas(titulo_id);

-- Proteção de status em parcelas
create or replace function public.fn_proteger_status_parcelas()
returns trigger
language plpgsql security definer set search_path = public, pg_temp
as $$
begin
    if old.status = 'cancelada' and new.status <> 'cancelada' then
        raise exception 'Parcela cancelada é imutável.';
    end if;
    if new.status = 'cancelada' and old.valor_pago > 0 then
        raise exception 'Estorne as baixas da parcela antes de cancelá-la.';
    end if;
    return new;
end;
$$;
revoke all on function public.fn_proteger_status_parcelas() from public, anon, authenticated;

drop trigger if exists trg_proteger_status_parcelas on public.parcelas;
create trigger trg_proteger_status_parcelas
    before update of status on public.parcelas
    for each row execute function public.fn_proteger_status_parcelas();

-- Integração automática com F3/F4 (faturar_venda / receber_compra / cancelar_venda):
-- quando um título é inserido diretamente em `titulos` sem passar por `criar_titulo_parcelado`,
-- gera a parcela correspondente 1:1; quando `titulos.status` vira `cancelado`, cancela parcelas em aberto.
create or replace function public.fn_sincronizar_parcela_legado()
returns trigger
language plpgsql security definer set search_path = public, pg_temp
as $$
begin
    if tg_op = 'INSERT' then
        if coalesce(current_setting('erp.pular_auto_parcela', true), '') <> '1' then
            insert into public.parcelas (
                empresa_id, titulo_id, tipo, numero, total_parcelas, descricao,
                cliente_id, fornecedor_id, venda_id, compra_id,
                categoria_id, centro_custo_id, conta_bancaria_id,
                competencia, vencimento, valor, valor_pago, status, pago_em, forma_pagamento
            ) values (
                new.empresa_id, new.id, new.tipo, coalesce(new.parcela, 1), coalesce(new.total_parcelas, 1),
                new.descricao, new.cliente_id, new.fornecedor_id, new.venda_id, new.compra_id,
                new.categoria_id, new.centro_custo_id, new.conta_bancaria_id,
                coalesce(new.competencia, date_trunc('month', new.vencimento)::date),
                new.vencimento, new.valor,
                case when new.status = 'pago' then coalesce(new.valor_pago, new.valor) else 0.00 end,
                case new.status when 'pago' then 'paga' when 'cancelado' then 'cancelada' else 'aberta' end,
                new.pago_em, new.forma
            )
            on conflict (titulo_id, numero) do nothing;
        end if;
    elsif tg_op = 'UPDATE' then
        if new.status = 'cancelado' and old.status <> 'cancelado' then
            update public.parcelas
               set status = 'cancelada'
             where titulo_id = new.id
               and empresa_id = new.empresa_id
               and status = 'aberta'
               and valor_pago = 0;
        end if;
    end if;
    return new;
end;
$$;
revoke all on function public.fn_sincronizar_parcela_legado() from public, anon, authenticated;

drop trigger if exists trg_sincronizar_parcela_legado on public.titulos;
create trigger trg_sincronizar_parcela_legado
    after insert or update of status on public.titulos
    for each row execute function public.fn_sincronizar_parcela_legado();

-- Backfill idempotente para qualquer título já existente antes da 010
insert into public.parcelas (
    empresa_id, titulo_id, tipo, numero, total_parcelas, descricao,
    cliente_id, fornecedor_id, venda_id, compra_id,
    categoria_id, centro_custo_id, conta_bancaria_id,
    competencia, vencimento, valor, valor_pago, status, pago_em, forma_pagamento
)
select
    t.empresa_id, t.id, t.tipo, coalesce(t.parcela, 1), coalesce(t.total_parcelas, 1), t.descricao,
    t.cliente_id, t.fornecedor_id, t.venda_id, t.compra_id,
    t.categoria_id, t.centro_custo_id, t.conta_bancaria_id,
    coalesce(t.competencia, date_trunc('month', t.vencimento)::date),
    t.vencimento, t.valor,
    case when t.status = 'pago' then coalesce(t.valor_pago, t.valor) else 0.00 end,
    case t.status when 'pago' then 'paga' when 'cancelado' then 'cancelada' else 'aberta' end,
    t.pago_em, t.forma
from public.titulos t
on conflict (titulo_id, numero) do nothing;

-- 3. BAIXAS DE PARCELAS E EXTRATOS BANCÁRIOS (CONCILIAÇÃO) ------------

create table if not exists public.baixas_parcelas (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    parcela_id uuid not null references public.parcelas(id) on delete restrict,
    conta_bancaria_id uuid not null references public.contas_bancarias(id) on delete restrict,
    data_pagamento date not null default current_date,
    valor_principal numeric(12,2) not null check (valor_principal > 0),
    juros numeric(12,2) not null default 0.00 check (juros >= 0),
    multa numeric(12,2) not null default 0.00 check (multa >= 0),
    desconto numeric(12,2) not null default 0.00 check (desconto >= 0),
    valor_liquido numeric(12,2) generated always as (valor_principal + juros + multa - desconto) stored,
    forma_pagamento text not null default 'pix',
    observacao text,
    estornada boolean not null default false,
    estornada_em timestamptz,
    motivo_estorno text,
    estornada_por uuid references auth.users(id) on delete restrict,
    criado_por uuid default auth.uid() references auth.users(id) on delete restrict,
    created_at timestamptz not null default now(),
    constraint ck_baixa_liquido_positivo check (valor_principal + juros + multa - desconto > 0)
);
create index if not exists idx_baixas_empresa_conta on public.baixas_parcelas(empresa_id, conta_bancaria_id, data_pagamento);
create index if not exists idx_baixas_parcela on public.baixas_parcelas(parcela_id);

create table if not exists public.extratos_bancarios (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    conta_bancaria_id uuid not null references public.contas_bancarias(id) on delete restrict,
    data_movimento date not null,
    descricao text not null,
    tipo text not null check (tipo in ('credito', 'debito')),
    valor numeric(12,2) not null check (valor > 0),
    codigo_externo text,
    status_conciliacao text not null default 'pendente' check (status_conciliacao in ('pendente', 'conciliado', 'ignorado')),
    baixa_id uuid references public.baixas_parcelas(id) on delete set null,
    conciliado_em timestamptz,
    conciliado_por uuid references auth.users(id) on delete restrict,
    created_at timestamptz not null default now(),
    constraint uk_extrato_codigo_externo unique (empresa_id, conta_bancaria_id, codigo_externo)
);
create index if not exists idx_extratos_empresa_status on public.extratos_bancarios(empresa_id, conta_bancaria_id, status_conciliacao, data_movimento);

-- 4. RPCs TRANSACIONAIS TUDO-OU-NADA (erp-transacoes) -----------------

-- 4.1. criar_titulo_parcelado: rateio exato de centavos (soma das parcelas == valor_total)
create or replace function public.criar_titulo_parcelado(
    p_empresa_id uuid,
    p_tipo tipo_titulo,
    p_descricao text,
    p_valor_total numeric(12,2),
    p_num_parcelas integer default 1,
    p_primeiro_vencimento date default null,
    p_intervalo_dias integer default 30,
    p_categoria_id uuid default null,
    p_centro_custo_id uuid default null,
    p_conta_bancaria_id uuid default null,
    p_cliente_id uuid default null,
    p_fornecedor_id uuid default null,
    p_venda_id uuid default null,
    p_compra_id uuid default null,
    p_competencia date default null,
    p_forma_pagamento text default null,
    p_observacao text default null
)
returns json
language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_titulo_id uuid;
    v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
    v_venc1 date := coalesce(p_primeiro_vencimento, v_hoje + 30);
    v_comp date := coalesce(p_competencia, date_trunc('month', v_hoje)::date);
    v_origem origem_titulo;
    v_origem_id uuid;
    v_valor_base numeric(12,2);
    v_sobra numeric(12,2);
    v_i integer;
begin
    if not public.tem_papel(p_empresa_id, array['admin', 'financeiro']) then
        raise exception 'Acesso negado: apenas Administrador ou Financeiro podem lançar títulos.';
    end if;
    if p_descricao is null or btrim(p_descricao) = '' then
        raise exception 'Informe a descrição do título.';
    end if;
    if p_valor_total is null or p_valor_total <= 0 then
        raise exception 'O valor total do título deve ser maior que zero.';
    end if;
    if p_num_parcelas is null or p_num_parcelas < 1 or p_num_parcelas > 120 then
        raise exception 'Quantidade de parcelas inválida (use entre 1 e 120).';
    end if;
    if coalesce(p_intervalo_dias, 0) < 0 then
        raise exception 'O intervalo entre parcelas não pode ser negativo.';
    end if;

    -- Valida isolamento cross-empresa de todas as FKs opcionais
    if p_categoria_id is not null and not exists (
        select 1 from public.categorias_financeiras where id = p_categoria_id and empresa_id = p_empresa_id
    ) then
        raise exception 'Categoria financeira não pertence à empresa.';
    end if;
    if p_centro_custo_id is not null and not exists (
        select 1 from public.centros_custo where id = p_centro_custo_id and empresa_id = p_empresa_id
    ) then
        raise exception 'Centro de custo não pertence à empresa.';
    end if;
    if p_conta_bancaria_id is not null and not exists (
        select 1 from public.contas_bancarias where id = p_conta_bancaria_id and empresa_id = p_empresa_id
    ) then
        raise exception 'Conta bancária não pertence à empresa.';
    end if;
    if p_cliente_id is not null and not exists (
        select 1 from public.clientes where id = p_cliente_id and empresa_id = p_empresa_id
    ) then
        raise exception 'Cliente não pertence à empresa.';
    end if;
    if p_fornecedor_id is not null and not exists (
        select 1 from public.fornecedores where id = p_fornecedor_id and empresa_id = p_empresa_id
    ) then
        raise exception 'Fornecedor não pertence à empresa.';
    end if;
    if p_venda_id is not null and not exists (
        select 1 from public.vendas where id = p_venda_id and empresa_id = p_empresa_id
    ) then
        raise exception 'Venda não pertence à empresa.';
    end if;
    if p_compra_id is not null and not exists (
        select 1 from public.compras where id = p_compra_id and empresa_id = p_empresa_id
    ) then
        raise exception 'Compra não pertence à empresa.';
    end if;

    v_origem := case
        when p_venda_id is not null then 'venda'::origem_titulo
        when p_compra_id is not null then 'compra'::origem_titulo
        else 'avulso'::origem_titulo
    end;
    v_origem_id := coalesce(p_venda_id, p_compra_id);

    -- Pula trigger 1:1 porque vamos gerar todas as N parcelas com rateio exato de centavos
    perform set_config('erp.pular_auto_parcela', '1', true);

    insert into public.titulos (
        empresa_id, tipo, origem, origem_id, venda_id, compra_id,
        cliente_id, fornecedor_id, categoria_id, centro_custo_id, conta_bancaria_id,
        descricao, parcela, total_parcelas, valor, vencimento, competencia,
        status, forma, observacao
    ) values (
        p_empresa_id, p_tipo, v_origem, v_origem_id, p_venda_id, p_compra_id,
        p_cliente_id, p_fornecedor_id, p_categoria_id, p_centro_custo_id, p_conta_bancaria_id,
        btrim(p_descricao), 1, p_num_parcelas, p_valor_total, v_venc1, v_comp,
        'aberto', p_forma_pagamento, p_observacao
    )
    returning id into v_titulo_id;

    perform set_config('erp.pular_auto_parcela', '0', true);

    v_valor_base := trunc(p_valor_total / p_num_parcelas, 2);
    v_sobra := p_valor_total - (v_valor_base * p_num_parcelas);

    for v_i in 1..p_num_parcelas loop
        insert into public.parcelas (
            empresa_id, titulo_id, tipo, numero, total_parcelas, descricao,
            cliente_id, fornecedor_id, venda_id, compra_id,
            categoria_id, centro_custo_id, conta_bancaria_id,
            competencia, vencimento, valor, status, forma_pagamento
        ) values (
            p_empresa_id, v_titulo_id, p_tipo, v_i, p_num_parcelas,
            case when p_num_parcelas > 1
                 then btrim(p_descricao) || ' (' || v_i || '/' || p_num_parcelas || ')'
                 else btrim(p_descricao) end,
            p_cliente_id, p_fornecedor_id, p_venda_id, p_compra_id,
            p_categoria_id, p_centro_custo_id, p_conta_bancaria_id,
            v_comp,
            v_venc1 + ((v_i - 1) * coalesce(p_intervalo_dias, 30)),
            case when v_i = 1 then v_valor_base + v_sobra else v_valor_base end,
            'aberta',
            p_forma_pagamento
        );
    end loop;

    return json_build_object(
        'sucesso', true,
        'titulo_id', v_titulo_id,
        'parcelas', p_num_parcelas,
        'valor_total', p_valor_total
    );
end;
$$;

-- Helper interno para recalcular status agregado do título pai a partir de suas parcelas
create or replace function public.fn_recalcular_titulo_por_parcelas(p_titulo_id uuid)
returns void
language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_abertas integer;
    v_pagas integer;
    v_soma_pago numeric(12,2);
    v_ultimo_pgto timestamptz;
begin
    select
        count(*) filter (where status in ('aberta', 'parcial')),
        count(*) filter (where status = 'paga'),
        coalesce(sum(valor_pago), 0.00),
        max(pago_em)
      into v_abertas, v_pagas, v_soma_pago, v_ultimo_pgto
      from public.parcelas
     where titulo_id = p_titulo_id
       and status <> 'cancelada';

    if v_abertas = 0 and v_pagas > 0 then
        update public.titulos
           set status = 'pago',
               valor_pago = v_soma_pago,
               pago_em = coalesce(v_ultimo_pgto, now())
         where id = p_titulo_id;
    else
        update public.titulos
           set status = 'aberto',
               valor_pago = case when v_soma_pago > 0 then v_soma_pago else null end,
               pago_em = case when v_soma_pago > 0 then v_ultimo_pgto else null end
         where id = p_titulo_id and status <> 'cancelado';
    end if;
end;
$$;
revoke all on function public.fn_recalcular_titulo_por_parcelas(uuid) from public, anon, authenticated;

-- 4.2. baixar_parcela: baixa parcial ou total atômica + atualização do título
create or replace function public.baixar_parcela(
    p_parcela_id uuid,
    p_conta_bancaria_id uuid,
    p_valor_principal numeric(12,2) default null,
    p_data_pagamento date default null,
    p_forma_pagamento text default 'pix',
    p_juros numeric(12,2) default 0.00,
    p_multa numeric(12,2) default 0.00,
    p_desconto numeric(12,2) default 0.00,
    p_observacao text default null
)
returns json
language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_parcela record;
    v_valor numeric(12,2);
    v_novo_pago numeric(12,2);
    v_novo_status text;
    v_baixa_id uuid;
    v_data date := coalesce(p_data_pagamento, (now() at time zone 'America/Sao_Paulo')::date);
begin
    select * into v_parcela from public.parcelas where id = p_parcela_id for update;
    if not found then
        raise exception 'Parcela não encontrada.';
    end if;

    if not public.tem_papel(v_parcela.empresa_id, array['admin', 'financeiro']) then
        raise exception 'Acesso negado: sem permissão para baixar parcelas desta empresa.';
    end if;

    if v_parcela.status in ('paga', 'cancelada') then
        raise exception 'Parcela já está % e não aceita nova baixa.', v_parcela.status;
    end if;

    if not exists (
        select 1 from public.contas_bancarias
         where id = p_conta_bancaria_id and empresa_id = v_parcela.empresa_id and ativo
    ) then
        raise exception 'Conta bancária inválida ou inativa para esta empresa.';
    end if;

    v_valor := coalesce(p_valor_principal, v_parcela.valor - v_parcela.valor_pago);
    if v_valor <= 0 then
        raise exception 'O valor da baixa deve ser maior que zero.';
    end if;
    if v_parcela.valor_pago + v_valor > v_parcela.valor then
        raise exception 'Valor da baixa (%) excede o saldo em aberto da parcela (%).',
            v_valor, (v_parcela.valor - v_parcela.valor_pago);
    end if;

    insert into public.baixas_parcelas (
        empresa_id, parcela_id, conta_bancaria_id, data_pagamento,
        valor_principal, juros, multa, desconto, forma_pagamento, observacao, criado_por
    ) values (
        v_parcela.empresa_id, v_parcela.id, p_conta_bancaria_id, v_data,
        v_valor, coalesce(p_juros, 0.00), coalesce(p_multa, 0.00), coalesce(p_desconto, 0.00),
        coalesce(nullif(btrim(p_forma_pagamento), ''), 'pix'), p_observacao, auth.uid()
    )
    returning id into v_baixa_id;

    v_novo_pago := v_parcela.valor_pago + v_valor;
    v_novo_status := case when v_novo_pago >= v_parcela.valor then 'paga' else 'parcial' end;

    update public.parcelas
       set valor_pago = v_novo_pago,
           status = v_novo_status,
           conta_bancaria_id = coalesce(conta_bancaria_id, p_conta_bancaria_id),
           forma_pagamento = coalesce(nullif(btrim(p_forma_pagamento), ''), forma_pagamento),
           pago_em = case when v_novo_status = 'paga' then now() else pago_em end
     where id = v_parcela.id;

    perform public.fn_recalcular_titulo_por_parcelas(v_parcela.titulo_id);

    return json_build_object(
        'sucesso', true,
        'baixa_id', v_baixa_id,
        'parcela_id', v_parcela.id,
        'status_parcela', v_novo_status,
        'valor_pago', v_novo_pago
    );
end;
$$;

-- 4.3. estornar_baixa: estorno atômico com desconciliação de extrato e recálculo de saldo
create or replace function public.estornar_baixa(
    p_baixa_id uuid,
    p_motivo text
)
returns json
language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_baixa record;
    v_parcela record;
    v_novo_pago numeric(12,2);
    v_novo_status text;
begin
    select * into v_baixa from public.baixas_parcelas where id = p_baixa_id for update;
    if not found then
        raise exception 'Baixa não encontrada.';
    end if;

    if not public.tem_papel(v_baixa.empresa_id, array['admin', 'financeiro']) then
        raise exception 'Acesso negado: sem permissão para estornar baixas desta empresa.';
    end if;

    if v_baixa.estornada then
        raise exception 'Esta baixa já foi estornada.';
    end if;
    if p_motivo is null or btrim(p_motivo) = '' then
        raise exception 'Informe o motivo do estorno.';
    end if;

    select * into v_parcela from public.parcelas where id = v_baixa.parcela_id for update;

    update public.baixas_parcelas
       set estornada = true,
           estornada_em = now(),
           motivo_estorno = btrim(p_motivo),
           estornada_por = auth.uid()
     where id = p_baixa_id;

    -- Reabre eventual linha de extrato conciliada com esta baixa
    update public.extratos_bancarios
       set status_conciliacao = 'pendente',
           baixa_id = null,
           conciliado_em = null,
           conciliado_por = null
     where baixa_id = p_baixa_id and empresa_id = v_baixa.empresa_id;

    v_novo_pago := greatest(v_parcela.valor_pago - v_baixa.valor_principal, 0.00);
    v_novo_status := case when v_novo_pago = 0 then 'aberta'
                          when v_novo_pago < v_parcela.valor then 'parcial'
                          else 'paga' end;

    update public.parcelas
       set valor_pago = v_novo_pago,
           status = v_novo_status,
           pago_em = case when v_novo_status = 'paga' then pago_em else null end
     where id = v_parcela.id;

    perform public.fn_recalcular_titulo_por_parcelas(v_parcela.titulo_id);

    return json_build_object(
        'sucesso', true,
        'baixa_id', p_baixa_id,
        'parcela_id', v_parcela.id,
        'status_parcela', v_novo_status,
        'valor_pago', v_novo_pago
    );
end;
$$;

-- 4.4. Atalhos por título (contrato PLANO.md: baixar/estornar título tudo-ou-nada)
create or replace function public.baixar_titulo(
    p_titulo_id uuid,
    p_conta_bancaria_id uuid,
    p_data_pagamento date default null,
    p_forma_pagamento text default 'pix'
)
returns json
language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_titulo record;
    v_p record;
    v_qtd integer := 0;
begin
    select * into v_titulo from public.titulos where id = p_titulo_id for update;
    if not found then raise exception 'Título não encontrado.'; end if;
    if not public.tem_papel(v_titulo.empresa_id, array['admin', 'financeiro']) then
        raise exception 'Acesso negado: sem permissão para baixar títulos desta empresa.';
    end if;

    for v_p in
        select id from public.parcelas
         where titulo_id = p_titulo_id and empresa_id = v_titulo.empresa_id
           and status in ('aberta', 'parcial')
         order by numero
    loop
        perform public.baixar_parcela(v_p.id, p_conta_bancaria_id, null, p_data_pagamento, p_forma_pagamento);
        v_qtd := v_qtd + 1;
    end loop;

    if v_qtd = 0 then
        raise exception 'Nenhuma parcela em aberto para baixar neste título.';
    end if;

    return json_build_object('sucesso', true, 'titulo_id', p_titulo_id, 'parcelas_baixadas', v_qtd);
end;
$$;

create or replace function public.estornar_titulo(
    p_titulo_id uuid,
    p_motivo text
)
returns json
language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_titulo record;
    v_b record;
    v_qtd integer := 0;
begin
    select * into v_titulo from public.titulos where id = p_titulo_id for update;
    if not found then raise exception 'Título não encontrado.'; end if;
    if not public.tem_papel(v_titulo.empresa_id, array['admin', 'financeiro']) then
        raise exception 'Acesso negado: sem permissão para estornar títulos desta empresa.';
    end if;

    for v_b in
        select b.id
          from public.baixas_parcelas b
          join public.parcelas p on p.id = b.parcela_id
         where p.titulo_id = p_titulo_id
           and b.empresa_id = v_titulo.empresa_id
           and not b.estornada
         order by b.created_at desc
    loop
        perform public.estornar_baixa(v_b.id, p_motivo);
        v_qtd := v_qtd + 1;
    end loop;

    if v_qtd = 0 then
        raise exception 'Nenhuma baixa ativa encontrada para estornar neste título.';
    end if;

    return json_build_object('sucesso', true, 'titulo_id', p_titulo_id, 'baixas_estornadas', v_qtd);
end;
$$;

-- 4.5. conciliar_extrato: vincula lançamento bancário a uma baixa real (mesma conta, valor e natureza)
create or replace function public.conciliar_extrato(
    p_extrato_id uuid,
    p_baixa_id uuid
)
returns json
language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_ext record;
    v_baixa record;
    v_parcela record;
    v_tipo_esperado text;
begin
    select * into v_ext from public.extratos_bancarios where id = p_extrato_id for update;
    if not found then raise exception 'Lançamento de extrato não encontrado.'; end if;

    if not public.tem_papel(v_ext.empresa_id, array['admin', 'financeiro']) then
        raise exception 'Acesso negado: sem permissão para conciliar extratos desta empresa.';
    end if;
    if v_ext.status_conciliacao = 'conciliado' then
        raise exception 'Este lançamento de extrato já está conciliado.';
    end if;

    select * into v_baixa from public.baixas_parcelas where id = p_baixa_id for update;
    if not found or v_baixa.empresa_id <> v_ext.empresa_id then
        raise exception 'Baixa não encontrada nesta empresa.';
    end if;
    if v_baixa.estornada then
        raise exception 'Não é possível conciliar com uma baixa estornada.';
    end if;
    if v_baixa.conta_bancaria_id <> v_ext.conta_bancaria_id then
        raise exception 'A baixa pertence a outra conta bancária.';
    end if;
    if exists (
        select 1 from public.extratos_bancarios
         where baixa_id = p_baixa_id and status_conciliacao = 'conciliado' and id <> p_extrato_id
    ) then
        raise exception 'Esta baixa já foi conciliada com outro lançamento de extrato.';
    end if;

    select * into v_parcela from public.parcelas where id = v_baixa.parcela_id;
    v_tipo_esperado := case when v_parcela.tipo = 'receber' then 'credito' else 'debito' end;
    if v_ext.tipo <> v_tipo_esperado then
        raise exception 'Natureza incompatível: extrato é % mas a baixa é de conta a %.', v_ext.tipo, v_parcela.tipo;
    end if;
    if v_ext.valor <> v_baixa.valor_liquido then
        raise exception 'Valor do extrato (%) difere do valor líquido da baixa (%).', v_ext.valor, v_baixa.valor_liquido;
    end if;

    update public.extratos_bancarios
       set status_conciliacao = 'conciliado',
           baixa_id = p_baixa_id,
           conciliado_em = now(),
           conciliado_por = auth.uid()
     where id = p_extrato_id;

    return json_build_object('sucesso', true, 'extrato_id', p_extrato_id, 'baixa_id', p_baixa_id);
end;
$$;

-- 5. GOVERNANÇA DE CUSTOS E CRÉDITOS DE IA — OPENROUTER (AGENTS.md) ---

create table if not exists public.custos_ia (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    centro_custo_id uuid references public.centros_custo(id) on delete restrict,
    usuario_id uuid default auth.uid() references auth.users(id) on delete set null,
    operacao text not null,
    modelo text not null,
    prompt_tokens integer not null default 0 check (prompt_tokens >= 0),
    completion_tokens integer not null default 0 check (completion_tokens >= 0),
    total_tokens integer generated always as (prompt_tokens + completion_tokens) stored,
    custo_usd numeric(12,6) not null default 0 check (custo_usd >= 0),
    custo_centavos integer not null default 0 check (custo_centavos >= 0),
    openrouter_usage numeric(14,6) check (openrouter_usage is null or openrouter_usage >= 0),
    openrouter_limit numeric(14,6) check (openrouter_limit is null or openrouter_limit >= 0),
    is_free_tier boolean,
    titulo_id uuid references public.titulos(id) on delete set null,
    status text not null default 'sucesso' check (status in ('sucesso', 'bloqueado_orcamento', 'erro_provedor')),
    erro_amigavel text,
    created_at timestamptz not null default now()
);
create index if not exists idx_custos_ia_empresa_mes on public.custos_ia(empresa_id, created_at desc);
create index if not exists idx_custos_ia_centro on public.custos_ia(empresa_id, centro_custo_id);

-- 5.1. verificar_orcamento_ia: consulta teto mensal da empresa (planos.limite_ia_centavos)
-- e teto opcional do centro de custo. NUNCA levanta erro fatal de negócio por falta de cota:
-- devolve JSON claro com `permitido: false` e `mensagem_amigavel`.
create or replace function public.verificar_orcamento_ia(
    p_empresa_id uuid,
    p_centro_custo_id uuid default null,
    p_custo_estimado_centavos integer default 1
)
returns json
language plpgsql stable security definer set search_path = public, pg_temp
as $$
declare
    v_inicio_mes timestamptz := date_trunc('month', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo';
    v_limite_plano integer;
    v_plano_id text;
    v_status_ass text;
    v_usado_empresa integer;
    v_limite_cc integer;
    v_usado_cc integer;
    v_est integer := greatest(coalesce(p_custo_estimado_centavos, 0), 0);
begin
    if not public.tem_papel(p_empresa_id, null::text[]) then
        raise exception 'Acesso negado à empresa informada.';
    end if;

    select a.plano_id, a.status, p.limite_ia_centavos
      into v_plano_id, v_status_ass, v_limite_plano
      from public.assinaturas a
      join public.planos p on p.id = a.plano_id
     where a.empresa_id = p_empresa_id;

    if not found then
        select id, 'sem_assinatura', limite_ia_centavos
          into v_plano_id, v_status_ass, v_limite_plano
          from public.planos where id = 'gratis';
        v_limite_plano := coalesce(v_limite_plano, 0);
    end if;

    select coalesce(sum(custo_centavos), 0)::integer
      into v_usado_empresa
      from public.custos_ia
     where empresa_id = p_empresa_id
       and status = 'sucesso'
       and created_at >= v_inicio_mes;

    if v_status_ass in ('inadimplente', 'cancelada') then
        return json_build_object(
            'permitido', false,
            'motivo', 'assinatura_inativa',
            'plano_id', v_plano_id,
            'limite_centavos', v_limite_plano,
            'usado_centavos', v_usado_empresa,
            'saldo_centavos', 0,
            'mensagem_amigavel', 'A previsão por IA está pausada porque a assinatura está pendente. O financeiro segue funcionando normalmente.'
        );
    end if;

    if v_usado_empresa + v_est > v_limite_plano then
        return json_build_object(
            'permitido', false,
            'motivo', 'limite_plano_atingido',
            'plano_id', v_plano_id,
            'limite_centavos', v_limite_plano,
            'usado_centavos', v_usado_empresa,
            'saldo_centavos', greatest(v_limite_plano - v_usado_empresa, 0),
            'mensagem_amigavel', 'O limite mensal de IA do seu plano foi atingido. Atualize o plano para continuar gerando previsões; seus lançamentos financeiros continuam disponíveis.'
        );
    end if;

    if p_centro_custo_id is not null then
        select orcamento_ia_centavos into v_limite_cc
          from public.centros_custo
         where id = p_centro_custo_id and empresa_id = p_empresa_id;

        if v_limite_cc is not null then
            select coalesce(sum(custo_centavos), 0)::integer
              into v_usado_cc
              from public.custos_ia
             where empresa_id = p_empresa_id
               and centro_custo_id = p_centro_custo_id
               and status = 'sucesso'
               and created_at >= v_inicio_mes;

            if v_usado_cc + v_est > v_limite_cc then
                return json_build_object(
                    'permitido', false,
                    'motivo', 'limite_centro_custo_atingido',
                    'plano_id', v_plano_id,
                    'limite_centavos', v_limite_cc,
                    'usado_centavos', v_usado_cc,
                    'saldo_centavos', greatest(v_limite_cc - v_usado_cc, 0),
                    'mensagem_amigavel', 'O orçamento mensal de IA deste departamento foi atingido. Ajuste o teto do centro de custo com o administrador.'
                );
            end if;
        end if;
    end if;

    return json_build_object(
        'permitido', true,
        'plano_id', v_plano_id,
        'limite_centavos', v_limite_plano,
        'usado_centavos', v_usado_empresa,
        'saldo_centavos', greatest(v_limite_plano - v_usado_empresa, 0),
        'mensagem_amigavel', null
    );
end;
$$;

-- 5.2. registrar_consumo_ia: registra tokens + custo + telemetria /api/v1/auth/key,
-- audita automaticamente (trigger fn_auditar) e, quando p_gerar_despesa_financeira = true
-- e custo_centavos > 0, acumula/cria título operacional mensal na categoria DRE `despesas_ia`
-- correlacionado ao `empresa_id` e `centro_custo_id` (AGENTS.md regra 2 e 3).
-- Se o saldo OpenRouter for insuficiente ou o orçamento estourar, registra falha amigável
-- sem dar rollback no ERP.
create or replace function public.registrar_consumo_ia(
    p_empresa_id uuid,
    p_operacao text,
    p_modelo text,
    p_prompt_tokens integer default 0,
    p_completion_tokens integer default 0,
    p_custo_usd numeric(12,6) default 0,
    p_custo_centavos integer default 0,
    p_centro_custo_id uuid default null,
    p_openrouter_usage numeric(14,6) default null,
    p_openrouter_limit numeric(14,6) default null,
    p_is_free_tier boolean default null,
    p_status text default 'sucesso',
    p_erro_amigavel text default null,
    p_gerar_despesa_financeira boolean default true
)
returns json
language plpgsql security definer set search_path = public, pg_temp
as $$
declare
    v_orc json;
    v_permitido boolean;
    v_status_final text := coalesce(p_status, 'sucesso');
    v_erro_final text := p_erro_amigavel;
    v_centavos_final integer := greatest(coalesce(p_custo_centavos, 0), 0);
    v_cat_ia_id uuid;
    v_titulo_id uuid;
    v_custo_id uuid;
    v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
    v_comp date := date_trunc('month', v_hoje)::date;
    v_venc date := (date_trunc('month', v_hoje) + interval '1 month - 1 day')::date;
    v_valor_brl numeric(12,2);
begin
    if not public.tem_papel(p_empresa_id, null::text[]) then
        raise exception 'Acesso negado à empresa informada.';
    end if;
    if p_centro_custo_id is not null and not exists (
        select 1 from public.centros_custo where id = p_centro_custo_id and empresa_id = p_empresa_id
    ) then
        raise exception 'Centro de custo não pertence à empresa.';
    end if;

    -- Proteção de saldo do provedor OpenRouter (GET /api/v1/auth/key: usage >= limit)
    if v_status_final = 'sucesso'
       and p_openrouter_limit is not null
       and p_openrouter_usage is not null
       and p_openrouter_usage >= p_openrouter_limit then
        v_status_final := 'bloqueado_orcamento';
        v_centavos_final := 0;
        v_erro_final := coalesce(
            v_erro_final,
            'Créditos de IA esgotados no provedor OpenRouter. Recarregue a conta para retomar as previsões; o financeiro segue operando normalmente.'
        );
    end if;

    -- Proteção de teto por empresa / centro de custo
    if v_status_final = 'sucesso' then
        v_orc := public.verificar_orcamento_ia(p_empresa_id, p_centro_custo_id, v_centavos_final);
        v_permitido := (v_orc->>'permitido')::boolean;
        if not v_permitido then
            v_status_final := 'bloqueado_orcamento';
            v_centavos_final := 0;
            v_erro_final := coalesce(v_erro_final, v_orc->>'mensagem_amigavel');
        end if;
    end if;

    -- Correlaciona com módulo financeiro (categoria DRE `despesas_ia`) quando houver custo real > 0
    if v_status_final = 'sucesso' and p_gerar_despesa_financeira and v_centavos_final > 0 then
        insert into public.categorias_financeiras (empresa_id, codigo, nome, tipo, grupo_dre)
        values (p_empresa_id, 'DRE-IA', 'Consumo de IA (OpenRouter)', 'despesa', 'despesas_ia')
        on conflict (empresa_id, nome) do update set grupo_dre = 'despesas_ia'
        returning id into v_cat_ia_id;

        v_valor_brl := round(v_centavos_final::numeric / 100.0, 2);

        -- Acumula em título mensal em aberto por empresa + centro de custo (evita poluir com centavos soltos)
        select t.id into v_titulo_id
          from public.titulos t
         where t.empresa_id = p_empresa_id
           and t.origem = 'ia'
           and t.status = 'aberto'
           and t.competencia = v_comp
           and t.centro_custo_id is not distinct from p_centro_custo_id
         order by t.created_at desc
         limit 1
           for update;

        if v_titulo_id is null then
            insert into public.titulos (
                empresa_id, tipo, origem, categoria_id, centro_custo_id,
                descricao, parcela, total_parcelas, valor, vencimento, competencia, status
            ) values (
                p_empresa_id, 'pagar', 'ia', v_cat_ia_id, p_centro_custo_id,
                'Consumo IA OpenRouter ' || to_char(v_comp, 'MM/YYYY'),
                1, 1, v_valor_brl, v_venc, v_comp, 'aberto'
            )
            returning id into v_titulo_id;
        else
            update public.titulos
               set valor = valor + v_valor_brl
             where id = v_titulo_id;

            update public.parcelas
               set valor = valor + v_valor_brl
             where titulo_id = v_titulo_id and numero = 1 and status = 'aberta';
        end if;
    end if;

    insert into public.custos_ia (
        empresa_id, centro_custo_id, usuario_id, operacao, modelo,
        prompt_tokens, completion_tokens, custo_usd, custo_centavos,
        openrouter_usage, openrouter_limit, is_free_tier,
        titulo_id, status, erro_amigavel
    ) values (
        p_empresa_id, p_centro_custo_id, auth.uid(), btrim(p_operacao), btrim(p_modelo),
        case when v_status_final = 'sucesso' then greatest(coalesce(p_prompt_tokens, 0), 0) else 0 end,
        case when v_status_final = 'sucesso' then greatest(coalesce(p_completion_tokens, 0), 0) else 0 end,
        case when v_status_final = 'sucesso' then greatest(coalesce(p_custo_usd, 0), 0) else 0 end,
        v_centavos_final,
        p_openrouter_usage, p_openrouter_limit, p_is_free_tier,
        v_titulo_id, v_status_final, v_erro_final
    )
    returning id into v_custo_id;

    return json_build_object(
        'sucesso', (v_status_final = 'sucesso'),
        'custo_ia_id', v_custo_id,
        'status', v_status_final,
        'custo_centavos', v_centavos_final,
        'titulo_id', v_titulo_id,
        'erro_amigavel', v_erro_final
    );
end;
$$;

-- 6. VIEWS CONSOLIDADAS (security_invoker = true, dados 100% reais) ---

-- 6.1. vw_fluxo_caixa: caixa realizado de hoje + projeção real para 30, 60 e 90 dias
create or replace view public.vw_fluxo_caixa
with (security_invoker = true)
as
with ref as (
    select (now() at time zone 'America/Sao_Paulo')::date as hoje
),
saldos_contas as (
    select
        cb.empresa_id,
        sum(
            cb.saldo_inicial
            + coalesce((
                select sum(case when p.tipo = 'receber' then b.valor_liquido else -b.valor_liquido end)
                  from public.baixas_parcelas b
                  join public.parcelas p on p.id = b.parcela_id
                 where b.conta_bancaria_id = cb.id
                   and b.empresa_id = cb.empresa_id
                   and not b.estornada
                   and b.data_pagamento >= cb.data_saldo_inicial
                   and b.data_pagamento <= (select hoje from ref)
            ), 0.00)
        )::numeric(12,2) as caixa_hoje
      from public.contas_bancarias cb
     where cb.ativo
     group by cb.empresa_id
),
abertos as (
    select
        p.empresa_id,
        coalesce(sum(p.saldo_aberto) filter (where p.tipo = 'receber' and p.vencimento <  r.hoje), 0.00)::numeric(12,2) as receber_atrasado,
        coalesce(sum(p.saldo_aberto) filter (where p.tipo = 'pagar'   and p.vencimento <  r.hoje), 0.00)::numeric(12,2) as pagar_atrasado,
        coalesce(sum(p.saldo_aberto) filter (where p.tipo = 'receber' and p.vencimento between r.hoje and r.hoje + 30), 0.00)::numeric(12,2) as entradas_30d,
        coalesce(sum(p.saldo_aberto) filter (where p.tipo = 'pagar'   and p.vencimento between r.hoje and r.hoje + 30), 0.00)::numeric(12,2) as saidas_30d,
        coalesce(sum(p.saldo_aberto) filter (where p.tipo = 'receber' and p.vencimento between r.hoje and r.hoje + 60), 0.00)::numeric(12,2) as entradas_60d,
        coalesce(sum(p.saldo_aberto) filter (where p.tipo = 'pagar'   and p.vencimento between r.hoje and r.hoje + 60), 0.00)::numeric(12,2) as saidas_60d,
        coalesce(sum(p.saldo_aberto) filter (where p.tipo = 'receber' and p.vencimento between r.hoje and r.hoje + 90), 0.00)::numeric(12,2) as entradas_90d,
        coalesce(sum(p.saldo_aberto) filter (where p.tipo = 'pagar'   and p.vencimento between r.hoje and r.hoje + 90), 0.00)::numeric(12,2) as saidas_90d
      from public.parcelas p
      cross join ref r
     where p.status in ('aberta', 'parcial')
     group by p.empresa_id
)
select
    e.id as empresa_id,
    r.hoje as data_referencia,
    coalesce(sc.caixa_hoje, 0.00)::numeric(12,2) as caixa_hoje,
    coalesce(ab.receber_atrasado, 0.00)::numeric(12,2) as receber_atrasado,
    coalesce(ab.pagar_atrasado, 0.00)::numeric(12,2) as pagar_atrasado,
    coalesce(ab.entradas_30d, 0.00)::numeric(12,2) as entradas_30d,
    coalesce(ab.saidas_30d, 0.00)::numeric(12,2) as saidas_30d,
    (coalesce(sc.caixa_hoje, 0.00) + coalesce(ab.entradas_30d, 0.00) - coalesce(ab.saidas_30d, 0.00))::numeric(12,2) as saldo_projetado_30d,
    coalesce(ab.entradas_60d, 0.00)::numeric(12,2) as entradas_60d,
    coalesce(ab.saidas_60d, 0.00)::numeric(12,2) as saidas_60d,
    (coalesce(sc.caixa_hoje, 0.00) + coalesce(ab.entradas_60d, 0.00) - coalesce(ab.saidas_60d, 0.00))::numeric(12,2) as saldo_projetado_60d,
    coalesce(ab.entradas_90d, 0.00)::numeric(12,2) as entradas_90d,
    coalesce(ab.saidas_90d, 0.00)::numeric(12,2) as saidas_90d,
    (coalesce(sc.caixa_hoje, 0.00) + coalesce(ab.entradas_90d, 0.00) - coalesce(ab.saidas_90d, 0.00))::numeric(12,2) as saldo_projetado_90d
  from public.empresas e
  cross join ref r
  left join saldos_contas sc on sc.empresa_id = e.id
  left join abertos ab on ab.empresa_id = e.id
 where public.tem_papel(e.id, array['admin', 'financeiro']);

-- 6.2. vw_dre_mensal: DRE por competência mensal (regime de competência + realizado)
create or replace view public.vw_dre_mensal
with (security_invoker = true)
as
with base as (
    select
        p.empresa_id,
        date_trunc('month', coalesce(p.competencia, p.vencimento))::date as competencia_mes,
        coalesce(
            cf.grupo_dre,
            case when p.tipo = 'receber' then 'receita_bruta' else 'despesas_operacionais' end
        ) as grupo_dre,
        p.tipo,
        p.valor,
        p.valor_pago
      from public.parcelas p
      left join public.categorias_financeiras cf
             on cf.id = p.categoria_id and cf.empresa_id = p.empresa_id
     where p.status <> 'cancelada'
       and public.tem_papel(p.empresa_id, array['admin', 'financeiro'])
)
select
    empresa_id,
    competencia_mes,
    coalesce(sum(valor) filter (where grupo_dre = 'receita_bruta'), 0.00)::numeric(12,2) as receita_bruta,
    coalesce(sum(valor) filter (where grupo_dre = 'deducoes_impostos_das'), 0.00)::numeric(12,2) as deducoes_impostos_das,
    (coalesce(sum(valor) filter (where grupo_dre = 'receita_bruta'), 0.00)
     - coalesce(sum(valor) filter (where grupo_dre = 'deducoes_impostos_das'), 0.00))::numeric(12,2) as receita_liquida,
    coalesce(sum(valor) filter (where grupo_dre = 'custos_operacionais'), 0.00)::numeric(12,2) as custos_operacionais,
    (coalesce(sum(valor) filter (where grupo_dre = 'receita_bruta'), 0.00)
     - coalesce(sum(valor) filter (where grupo_dre = 'deducoes_impostos_das'), 0.00)
     - coalesce(sum(valor) filter (where grupo_dre = 'custos_operacionais'), 0.00))::numeric(12,2) as lucro_bruto,
    coalesce(sum(valor) filter (where grupo_dre = 'despesas_operacionais'), 0.00)::numeric(12,2) as despesas_operacionais,
    coalesce(sum(valor) filter (where grupo_dre = 'despesas_ia'), 0.00)::numeric(12,2) as despesas_ia,
    coalesce(sum(valor) filter (where grupo_dre = 'receitas_financeiras'), 0.00)::numeric(12,2) as receitas_financeiras,
    coalesce(sum(valor) filter (where grupo_dre = 'despesas_financeiras'), 0.00)::numeric(12,2) as despesas_financeiras,
    (
        coalesce(sum(valor) filter (where tipo = 'receber' or grupo_dre in ('receita_bruta', 'receitas_financeiras')), 0.00)
      - coalesce(sum(valor) filter (where tipo = 'pagar' and grupo_dre not in ('receita_bruta', 'receitas_financeiras')), 0.00)
    )::numeric(12,2) as resultado_liquido,
    (
        coalesce(sum(valor_pago) filter (where tipo = 'receber'), 0.00)
      - coalesce(sum(valor_pago) filter (where tipo = 'pagar'), 0.00)
    )::numeric(12,2) as resultado_realizado_caixa
  from base
 group by empresa_id, competencia_mes;

-- 7. AUDITORIA AUTOMÁTICA (fn_auditar) --------------------------------
drop trigger if exists trg_auditar_categorias_fin on public.categorias_financeiras;
create trigger trg_auditar_categorias_fin after insert or update or delete on public.categorias_financeiras
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_centros_custo on public.centros_custo;
create trigger trg_auditar_centros_custo after insert or update or delete on public.centros_custo
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_contas_bancarias on public.contas_bancarias;
create trigger trg_auditar_contas_bancarias after insert or update or delete on public.contas_bancarias
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_titulos on public.titulos;
create trigger trg_auditar_titulos after insert or update or delete on public.titulos
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_parcelas on public.parcelas;
create trigger trg_auditar_parcelas after insert or update or delete on public.parcelas
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_baixas on public.baixas_parcelas;
create trigger trg_auditar_baixas after insert or update or delete on public.baixas_parcelas
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_extratos on public.extratos_bancarios;
create trigger trg_auditar_extratos after insert or update or delete on public.extratos_bancarios
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_custos_ia on public.custos_ia;
create trigger trg_auditar_custos_ia after insert or update or delete on public.custos_ia
    for each row execute function public.fn_auditar();

-- 8. ROW LEVEL SECURITY (erp-banco com tem_papel) ---------------------
alter table public.categorias_financeiras enable row level security;
alter table public.centros_custo          enable row level security;
alter table public.contas_bancarias       enable row level security;
alter table public.parcelas               enable row level security;
alter table public.baixas_parcelas        enable row level security;
alter table public.extratos_bancarios     enable row level security;
alter table public.custos_ia              enable row level security;

-- Categorias financeiras e centros de custo: membros da empresa leem; admin/financeiro gerenciam
drop policy if exists "Membros leem categorias financeiras" on public.categorias_financeiras;
create policy "Membros leem categorias financeiras" on public.categorias_financeiras
    for select using (public.tem_papel(empresa_id, null::text[]));
drop policy if exists "Admin e Financeiro gerenciam categorias financeiras" on public.categorias_financeiras;
create policy "Admin e Financeiro gerenciam categorias financeiras" on public.categorias_financeiras
    for all using (public.tem_papel(empresa_id, array['admin', 'financeiro']))
    with check (public.tem_papel(empresa_id, array['admin', 'financeiro']));

drop policy if exists "Membros leem centros de custo" on public.centros_custo;
create policy "Membros leem centros de custo" on public.centros_custo
    for select using (public.tem_papel(empresa_id, null::text[]));
drop policy if exists "Admin e Financeiro gerenciam centros de custo" on public.centros_custo;
create policy "Admin e Financeiro gerenciam centros de custo" on public.centros_custo
    for all using (public.tem_papel(empresa_id, array['admin', 'financeiro']))
    with check (public.tem_papel(empresa_id, array['admin', 'financeiro']));

-- Contas bancárias: restritas a admin e financeiro
drop policy if exists "Admin e Financeiro leem contas bancarias" on public.contas_bancarias;
create policy "Admin e Financeiro leem contas bancarias" on public.contas_bancarias
    for select using (public.tem_papel(empresa_id, array['admin', 'financeiro']));
drop policy if exists "Admin e Financeiro gerenciam contas bancarias" on public.contas_bancarias;
create policy "Admin e Financeiro gerenciam contas bancarias" on public.contas_bancarias
    for all using (public.tem_papel(empresa_id, array['admin', 'financeiro']))
    with check (public.tem_papel(empresa_id, array['admin', 'financeiro']));

-- Títulos (complementa políticas de leitura de F3 com escrita controlada para admin/financeiro)
drop policy if exists "Admin e Financeiro inserem titulos" on public.titulos;
create policy "Admin e Financeiro inserem titulos" on public.titulos
    for insert with check (public.tem_papel(empresa_id, array['admin', 'financeiro']) and status = 'aberto');
drop policy if exists "Admin e Financeiro editam titulos abertos" on public.titulos;
create policy "Admin e Financeiro editam titulos abertos" on public.titulos
    for update using (public.tem_papel(empresa_id, array['admin', 'financeiro']) and status = 'aberto')
    with check (public.tem_papel(empresa_id, array['admin', 'financeiro']));

-- Parcelas: admin e financeiro leem todas; vendedor lê apenas receber; comprador lê apenas pagar
drop policy if exists "Admin e Financeiro leem parcelas" on public.parcelas;
create policy "Admin e Financeiro leem parcelas" on public.parcelas
    for select using (public.tem_papel(empresa_id, array['admin', 'financeiro']));
drop policy if exists "Vendedor le parcelas a receber" on public.parcelas;
create policy "Vendedor le parcelas a receber" on public.parcelas
    for select using (public.tem_papel(empresa_id, array['vendedor']) and tipo = 'receber');
drop policy if exists "Comprador le parcelas a pagar" on public.parcelas;
create policy "Comprador le parcelas a pagar" on public.parcelas
    for select using (public.tem_papel(empresa_id, array['comprador']) and tipo = 'pagar');
drop policy if exists "Admin e Financeiro editam parcelas abertas" on public.parcelas;
create policy "Admin e Financeiro editam parcelas abertas" on public.parcelas
    for update using (public.tem_papel(empresa_id, array['admin', 'financeiro']) and status in ('aberta', 'parcial'))
    with check (public.tem_papel(empresa_id, array['admin', 'financeiro']));

-- Baixas: somente leitura pela API (escrita/estorno exclusivamente pelas RPCs atômicas)
drop policy if exists "Admin e Financeiro leem baixas" on public.baixas_parcelas;
create policy "Admin e Financeiro leem baixas" on public.baixas_parcelas
    for select using (public.tem_papel(empresa_id, array['admin', 'financeiro']));

-- Extratos bancários: admin e financeiro leem e importam lançamentos pendentes
drop policy if exists "Admin e Financeiro leem extratos" on public.extratos_bancarios;
create policy "Admin e Financeiro leem extratos" on public.extratos_bancarios
    for select using (public.tem_papel(empresa_id, array['admin', 'financeiro']));
drop policy if exists "Admin e Financeiro importam extratos" on public.extratos_bancarios;
create policy "Admin e Financeiro importam extratos" on public.extratos_bancarios
    for insert with check (
        public.tem_papel(empresa_id, array['admin', 'financeiro'])
        and status_conciliacao = 'pendente'
        and baixa_id is null
    );
drop policy if exists "Admin e Financeiro ignoram extratos pendentes" on public.extratos_bancarios;
create policy "Admin e Financeiro ignoram extratos pendentes" on public.extratos_bancarios
    for update using (
        public.tem_papel(empresa_id, array['admin', 'financeiro'])
        and status_conciliacao = 'pendente'
    )
    with check (
        public.tem_papel(empresa_id, array['admin', 'financeiro'])
        and status_conciliacao in ('pendente', 'ignorado')
    );

-- Custos de IA: admin e financeiro leem; inserção exclusivamente via RPC registrar_consumo_ia / Edge Function
drop policy if exists "Admin e Financeiro leem custos_ia" on public.custos_ia;
create policy "Admin e Financeiro leem custos_ia" on public.custos_ia
    for select using (public.tem_papel(empresa_id, array['admin', 'financeiro']));

-- 9. GRANTS ESTRITOS --------------------------------------------------
revoke all on
    public.categorias_financeiras,
    public.centros_custo,
    public.contas_bancarias,
    public.parcelas,
    public.baixas_parcelas,
    public.extratos_bancarios,
    public.custos_ia,
    public.vw_fluxo_caixa,
    public.vw_dre_mensal
from anon;

-- Tabelas protegidas contra escrita direta (mutação somente via RPC tudo-ou-nada)
revoke insert, update, delete, truncate on public.baixas_parcelas from public, authenticated;
revoke insert, update, delete, truncate on public.custos_ia from public, authenticated;
revoke insert, delete, truncate on public.parcelas from public, authenticated;
revoke delete, truncate on public.titulos, public.extratos_bancarios from public, authenticated;
revoke insert, update, delete, truncate on public.vw_fluxo_caixa, public.vw_dre_mensal from public, authenticated;

grant select, insert, update, delete on public.categorias_financeiras, public.centros_custo, public.contas_bancarias to authenticated;
grant select, insert, update on public.titulos, public.extratos_bancarios to authenticated;
grant select, update on public.parcelas to authenticated;
grant select on public.baixas_parcelas, public.custos_ia, public.vw_fluxo_caixa, public.vw_dre_mensal to authenticated;

revoke all on function public.criar_titulo_parcelado(uuid, tipo_titulo, text, numeric, integer, date, integer, uuid, uuid, uuid, uuid, uuid, uuid, uuid, date, text, text) from public, anon;
revoke all on function public.baixar_parcela(uuid, uuid, numeric, date, text, numeric, numeric, numeric, text) from public, anon;
revoke all on function public.estornar_baixa(uuid, text) from public, anon;
revoke all on function public.baixar_titulo(uuid, uuid, date, text) from public, anon;
revoke all on function public.estornar_titulo(uuid, text) from public, anon;
revoke all on function public.conciliar_extrato(uuid, uuid) from public, anon;
revoke all on function public.verificar_orcamento_ia(uuid, uuid, integer) from public, anon;
revoke all on function public.registrar_consumo_ia(uuid, text, text, integer, integer, numeric, integer, uuid, numeric, numeric, boolean, text, text, boolean) from public, anon;

grant execute on function public.criar_titulo_parcelado(uuid, tipo_titulo, text, numeric, integer, date, integer, uuid, uuid, uuid, uuid, uuid, uuid, uuid, date, text, text) to authenticated;
grant execute on function public.baixar_parcela(uuid, uuid, numeric, date, text, numeric, numeric, numeric, text) to authenticated;
grant execute on function public.estornar_baixa(uuid, text) to authenticated;
grant execute on function public.baixar_titulo(uuid, uuid, date, text) to authenticated;
grant execute on function public.estornar_titulo(uuid, text) to authenticated;
grant execute on function public.conciliar_extrato(uuid, uuid) to authenticated;
grant execute on function public.verificar_orcamento_ia(uuid, uuid, integer) to authenticated;
grant execute on function public.registrar_consumo_ia(uuid, text, text, integer, integer, numeric, integer, uuid, numeric, numeric, boolean, text, text, boolean) to authenticated;
