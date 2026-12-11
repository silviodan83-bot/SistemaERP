-- ====================================================================
-- MIGRAÇÃO F2: ESTOQUE POR MOVIMENTAÇÕES (RN-02)
-- ====================================================================

-- 1. ENUMS DA FASE F2
do $$
begin
    if not exists (select 1 from pg_type where typname = 'tipo_movimento_estoque') then
        create type tipo_movimento_estoque as enum ('entrada', 'saida', 'ajuste');
    end if;
    if not exists (select 1 from pg_type where typname = 'origem_movimento_estoque') then
        create type origem_movimento_estoque as enum ('compra', 'venda', 'cancelamento', 'ajuste', 'inventario');
    end if;
end $$;

-- 2. TABELA ESTOQUE_MOVIMENTOS
create table if not exists public.estoque_movimentos (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    produto_id uuid not null references public.produtos(id) on delete restrict,
    tipo tipo_movimento_estoque not null,
    quantidade numeric(12,4) not null check (quantidade <> 0),
    custo_unitario numeric(12,2) not null default 0.00 check (custo_unitario >= 0),
    origem origem_movimento_estoque not null,
    origem_id uuid,
    motivo text,
    criado_por uuid not null default auth.uid(),
    criado_em timestamptz not null default now()
);

-- ÍNDICE OBRIGATÓRIO (empresa, produto, data)
create index if not exists idx_estoque_mov_empresa_prod_data 
    on public.estoque_movimentos(empresa_id, produto_id, criado_em);

-- 3. GRANTS ESTRITOS (Apenas SELECT e INSERT - Erro se corrige com outro movimento)
revoke update, delete, truncate on public.estoque_movimentos from public, authenticated;
grant select, insert on public.estoque_movimentos to authenticated;

-- 4. VIEW ESTOQUE_SALDO (security_invoker = true)
create or replace view public.estoque_saldo
with (security_invoker = true) as
select 
    p.empresa_id,
    p.id as produto_id,
    p.sku,
    p.nome,
    p.unidade,
    p.estoque_minimo,
    p.preco_venda,
    p.ativo,
    coalesce(sum(m.quantidade), 0.0000) as saldo_atual,
    case 
        when coalesce(sum(m.quantidade), 0.0000) < p.estoque_minimo then true 
        else false 
    end as abaixo_do_minimo
from public.produtos p
left join public.estoque_movimentos m 
    on m.produto_id = p.id and m.empresa_id = p.empresa_id
where p.tipo = 'produto'
group by p.empresa_id, p.id, p.sku, p.nome, p.unidade, p.estoque_minimo, p.preco_venda, p.ativo;

-- 5. ROW LEVEL SECURITY (RLS)
alter table public.estoque_movimentos enable row level security;

-- Todos os membros da empresa leem os movimentos
drop policy if exists "Todos leem movimentos da sua empresa" on public.estoque_movimentos;
create policy "Todos leem movimentos da sua empresa" on public.estoque_movimentos
    for select using (public.tem_papel(empresa_id, null));

-- Inserção direta restrita a Dono, Gerente e Estoque, apenas origem ajuste ou inventario e com motivo
drop policy if exists "Dono Gerente Estoque inserem ajustes e inventario com motivo" on public.estoque_movimentos;
create policy "Dono Gerente Estoque inserem ajustes e inventario com motivo" on public.estoque_movimentos
    for insert with check (
        public.tem_papel(empresa_id, array['dono', 'gerente', 'estoque'])
        and origem in ('ajuste', 'inventario')
        and motivo is not null
        and btrim(motivo) <> ''
    );

-- 6. GATILHO QUE RECUSA SERVIÇO E SALDO NEGATIVO (COM TRAVA FOR UPDATE)
create or replace function public.fn_validar_movimento_estoque()
returns trigger as $$
declare
    v_tipo_item text;
    v_saldo_atual numeric(12,4);
begin
    -- 1. Trava a linha do produto no banco para serializar operações e evitar concorrência
    select tipo into v_tipo_item 
    from public.produtos 
    where id = new.produto_id and empresa_id = new.empresa_id 
    for update;

    if not found then
        raise exception 'Produto não encontrado para a empresa informada.';
    end if;

    -- 2. Recusa movimento em itens do tipo serviço
    if v_tipo_item = 'servico' then
        raise exception 'Operação inválida: Serviços não controlam estoque físico.';
    end if;

    -- 3. Calcula saldo atual acumulado do produto
    select coalesce(sum(quantidade), 0) into v_saldo_atual
    from public.estoque_movimentos
    where produto_id = new.produto_id and empresa_id = new.empresa_id;

    -- 4. Recusa movimento se o saldo final resultante for negativo
    if (v_saldo_atual + new.quantidade) < 0 then
        raise exception 'Estoque insuficiente: saldo atual é %, movimentação de % deixaria saldo negativo.', 
            v_saldo_atual, new.quantidade;
    end if;

    return new;
end;
$$ language plpgsql security definer;

drop trigger if exists trg_validar_movimento_estoque on public.estoque_movimentos;
create trigger trg_validar_movimento_estoque
    before insert on public.estoque_movimentos
    for each row execute function public.fn_validar_movimento_estoque();

