-- ==============================================================================
-- MIGRAÇÃO F7: HARDENING DE SEGURANÇA (F3/F4) — ADITIVA E IDEMPOTENTE
-- Corrige os achados confirmados pela auditoria /security-audit:
--   1) Checagem de empresa_id + tem_papel + search_path nas RPCs SECURITY DEFINER
--   2) Recálculo obrigatório do total a partir dos itens (impede total adulterado)
--   3) Proteção de preco_unitario em UPDATE e correção do return OLD em DELETE
--   4) Bloqueio de DELETE em vendas faturadas e compras recebidas
-- ==============================================================================

-- 1. Corrigir trigger de itens de venda (protege preco_unitario em INSERT/UPDATE e corrige DELETE)
CREATE OR REPLACE FUNCTION public.fn_bloquear_itens_venda_fechada()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_status status_venda;
    v_empresa uuid;
BEGIN
    v_empresa := coalesce(new.empresa_id, old.empresa_id);
    SELECT status INTO v_status FROM public.vendas WHERE id = coalesce(new.venda_id, old.venda_id);

    IF v_status IN ('faturada', 'cancelada') THEN
        RAISE EXCEPTION 'Itens não podem ser alterados em venda %.', v_status;
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN old;
    END IF;

    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        SELECT preco_venda INTO new.preco_unitario
        FROM public.produtos
        WHERE id = new.produto_id AND empresa_id = v_empresa;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Produto não pertence à empresa da venda.';
        END IF;
    END IF;

    RETURN new;
END;
$$;

-- 2. Endurecer fn_obter_proximo_numero (restringe acesso direto via API)
REVOKE ALL ON FUNCTION public.fn_obter_proximo_numero(uuid, text) FROM PUBLIC, anon, authenticated;

-- 3. Endurecer faturar_venda (RBAC multi-tenant + recálculo do total + fuso America/Sao_Paulo)
CREATE OR REPLACE FUNCTION public.faturar_venda(p_venda_id uuid)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_venda record;
    v_item record;
    v_subtotal_itens numeric(12,2);
    v_total_calculado numeric(12,2);
    v_valor_parcela numeric(12,2);
    v_centavos_sobra numeric(12,2);
    v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
    v_i integer;
BEGIN
    SELECT * INTO v_venda FROM public.vendas WHERE id = p_venda_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Venda não encontrada.';
    END IF;

    IF NOT public.tem_papel(v_venda.empresa_id, ARRAY['dono', 'gerente', 'vendedor']) THEN
        RAISE EXCEPTION 'Acesso negado: sem permissão para faturar vendas desta empresa.';
    END IF;

    IF v_venda.status <> 'pedido' THEN
        RAISE EXCEPTION 'Apenas vendas em estado "pedido" podem ser faturadas. Status: %', v_venda.status;
    END IF;

    SELECT coalesce(sum(subtotal), 0.00) INTO v_subtotal_itens
    FROM public.venda_itens
    WHERE venda_id = p_venda_id AND empresa_id = v_venda.empresa_id;

    v_total_calculado := v_subtotal_itens - coalesce(v_venda.desconto, 0.00);
    IF v_total_calculado <= 0 THEN
        RAISE EXCEPTION 'Total calculado da venda inválido (%).', v_total_calculado;
    END IF;

    FOR v_item IN (
        SELECT vi.*, p.tipo
        FROM public.venda_itens vi
        JOIN public.produtos p ON p.id = vi.produto_id AND p.empresa_id = v_venda.empresa_id
        WHERE vi.venda_id = p_venda_id AND vi.empresa_id = v_venda.empresa_id
    ) LOOP
        IF v_item.tipo = 'produto' THEN
            INSERT INTO public.estoque_movimentos (
                empresa_id, produto_id, tipo, quantidade, custo_unitario,
                origem, origem_id, motivo, criado_por
            ) VALUES (
                v_venda.empresa_id, v_item.produto_id, 'saida', -v_item.quantidade, 0.00,
                'venda', v_venda.id, 'Faturamento da Venda #' || v_venda.numero, auth.uid()
            );
        END IF;
    END LOOP;

    v_valor_parcela := trunc(v_total_calculado / v_venda.parcelas, 2);
    v_centavos_sobra := v_total_calculado - (v_valor_parcela * v_venda.parcelas);

    FOR v_i IN 1..v_venda.parcelas LOOP
        INSERT INTO public.titulos (
            empresa_id, tipo, origem, origem_id, cliente_id,
            descricao, parcela, valor, vencimento, status, forma
        ) VALUES (
            v_venda.empresa_id, 'receber', 'venda', v_venda.id, v_venda.cliente_id,
            'Venda #' || v_venda.numero || ' - Parcela ' || v_i || '/' || v_venda.parcelas,
            v_i,
            CASE WHEN v_i = 1 THEN v_valor_parcela + v_centavos_sobra ELSE v_valor_parcela END,
            v_hoje + (v_i * 30),
            'aberto',
            v_venda.forma_pagamento
        );
    END LOOP;

    UPDATE public.vendas
    SET total = v_total_calculado,
        status = 'faturada',
        faturada_em = now()
    WHERE id = p_venda_id;

    RETURN json_build_object('sucesso', true, 'venda_id', p_venda_id, 'status', 'faturada', 'total', v_total_calculado);
END;
$$;

REVOKE ALL ON FUNCTION public.faturar_venda(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.faturar_venda(uuid) TO authenticated;

-- 4. Endurecer cancelar_venda (RBAC multi-tenant)
CREATE OR REPLACE FUNCTION public.cancelar_venda(p_venda_id uuid, p_motivo text)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_venda record;
    v_item record;
BEGIN
    SELECT * INTO v_venda FROM public.vendas WHERE id = p_venda_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Venda não encontrada.';
    END IF;

    IF NOT public.tem_papel(v_venda.empresa_id, ARRAY['dono', 'gerente']) THEN
        RAISE EXCEPTION 'Acesso negado: apenas Dono ou Gerente podem cancelar vendas desta empresa.';
    END IF;

    IF v_venda.status = 'cancelada' THEN
        RAISE EXCEPTION 'Venda já está cancelada.';
    END IF;

    IF v_venda.status = 'faturada' THEN
        FOR v_item IN (
            SELECT vi.*, p.tipo
            FROM public.venda_itens vi
            JOIN public.produtos p ON p.id = vi.produto_id AND p.empresa_id = v_venda.empresa_id
            WHERE vi.venda_id = p_venda_id AND vi.empresa_id = v_venda.empresa_id
        ) LOOP
            IF v_item.tipo = 'produto' THEN
                INSERT INTO public.estoque_movimentos (
                    empresa_id, produto_id, tipo, quantidade, origem, origem_id, motivo, criado_por
                ) VALUES (
                    v_venda.empresa_id, v_item.produto_id, 'entrada', v_item.quantidade,
                    'cancelamento', v_venda.id, 'Cancelamento da Venda #' || v_venda.numero || ': ' || coalesce(p_motivo, ''), auth.uid()
                );
            END IF;
        END LOOP;

        UPDATE public.titulos
        SET status = 'cancelado'
        WHERE empresa_id = v_venda.empresa_id AND origem = 'venda' AND origem_id = v_venda.id AND status = 'aberto';
    END IF;

    UPDATE public.vendas
    SET status = 'cancelada',
        observacao = coalesce(observacao || ' | ', '') || 'Cancelada: ' || coalesce(p_motivo, '')
    WHERE id = p_venda_id;

    RETURN json_build_object('sucesso', true, 'venda_id', p_venda_id, 'status', 'cancelada');
END;
$$;

REVOKE ALL ON FUNCTION public.cancelar_venda(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancelar_venda(uuid, text) TO authenticated;

-- 5. Endurecer receber_compra (RBAC usando v_compra.empresa_id + recálculo de total)
CREATE OR REPLACE FUNCTION public.receber_compra(p_compra_id uuid, p_vencimentos date[])
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_compra record;
    v_item record;
    v_produto record;
    v_total_calculado numeric(12,2);
    v_saldo_anterior numeric(12,4);
    v_custo_anterior numeric(12,2);
    v_novo_custo_medio numeric(12,2);
    v_qtd_total_nova numeric(12,4);
    v_num_parcelas integer;
    v_valor_parcela numeric(12,2);
    v_sobra_centavos numeric(12,2);
    v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
    v_i integer;
BEGIN
    SELECT * INTO v_compra FROM public.compras WHERE id = p_compra_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Compra não encontrada.';
    END IF;

    IF NOT public.tem_papel(v_compra.empresa_id, ARRAY['dono', 'gerente', 'estoque']) THEN
        RAISE EXCEPTION 'Acesso negado: apenas Dono, Gerente e Estoque podem receber compras desta empresa.';
    END IF;

    IF v_compra.status <> 'pedida' THEN
        RAISE EXCEPTION 'Apenas compras com status "pedida" podem ser recebidas. Status atual: %', v_compra.status;
    END IF;

    SELECT coalesce(sum(subtotal), 0.00) INTO v_total_calculado
    FROM public.compra_itens
    WHERE compra_id = p_compra_id AND empresa_id = v_compra.empresa_id;

    IF v_total_calculado <= 0 THEN
        RAISE EXCEPTION 'Total calculado da compra inválido (%).', v_total_calculado;
    END IF;

    FOR v_item IN (
        SELECT ci.*, p.tipo, p.nome
        FROM public.compra_itens ci
        JOIN public.produtos p ON p.id = ci.produto_id AND p.empresa_id = v_compra.empresa_id
        WHERE ci.compra_id = p_compra_id AND ci.empresa_id = v_compra.empresa_id
    ) LOOP
        IF v_item.tipo = 'produto' THEN
            SELECT * INTO v_produto FROM public.produtos WHERE id = v_item.produto_id AND empresa_id = v_compra.empresa_id FOR UPDATE;

            SELECT coalesce(sum(quantidade), 0) INTO v_saldo_anterior
            FROM public.estoque_movimentos
            WHERE produto_id = v_item.produto_id AND empresa_id = v_compra.empresa_id;

            v_custo_anterior := coalesce(v_produto.custo_medio, 0.00);

            IF v_saldo_anterior <= 0 THEN
                v_novo_custo_medio := v_item.custo_unitario;
            ELSE
                v_qtd_total_nova := v_saldo_anterior + v_item.quantidade;
                v_novo_custo_medio := round(
                    ((v_saldo_anterior * v_custo_anterior) + (v_item.quantidade * v_item.custo_unitario)) / v_qtd_total_nova,
                    2
                );
            END IF;

            UPDATE public.produtos SET custo_medio = v_novo_custo_medio WHERE id = v_item.produto_id;

            INSERT INTO public.estoque_movimentos (
                empresa_id, produto_id, tipo, quantidade, custo_unitario,
                origem, origem_id, motivo, criado_por
            ) VALUES (
                v_compra.empresa_id, v_item.produto_id, 'entrada', v_item.quantidade, v_item.custo_unitario,
                'compra', v_compra.id, 'Recebimento de Compra #' || v_compra.numero, auth.uid()
            );
        END IF;
    END LOOP;

    v_num_parcelas := coalesce(array_length(p_vencimentos, 1), 1);
    v_valor_parcela := trunc(v_total_calculado / v_num_parcelas, 2);
    v_sobra_centavos := v_total_calculado - (v_valor_parcela * v_num_parcelas);

    FOR v_i IN 1..v_num_parcelas LOOP
        INSERT INTO public.titulos (
            empresa_id, tipo, origem, origem_id, fornecedor_id,
            descricao, parcela, valor, vencimento, status
        ) VALUES (
            v_compra.empresa_id, 'pagar', 'compra', v_compra.id, v_compra.fornecedor_id,
            'Compra #' || v_compra.numero || ' - Parcela ' || v_i || '/' || v_num_parcelas,
            v_i,
            CASE WHEN v_i = 1 THEN v_valor_parcela + v_sobra_centavos ELSE v_valor_parcela END,
            coalesce(p_vencimentos[v_i], v_hoje + (v_i * 30)),
            'aberto'
        );
    END LOOP;

    UPDATE public.compras
    SET total = v_total_calculado,
        status = 'recebida',
        recebida_em = now()
    WHERE id = p_compra_id;

    RETURN json_build_object('sucesso', true, 'compra_id', p_compra_id, 'status', 'recebida', 'total', v_total_calculado);
END;
$$;

REVOKE ALL ON FUNCTION public.receber_compra(uuid, date[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.receber_compra(uuid, date[]) TO authenticated;

-- 6. Endurecer cancelar_compra (RBAC multi-tenant)
CREATE OR REPLACE FUNCTION public.cancelar_compra(p_compra_id uuid, p_motivo text)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_compra record;
BEGIN
    SELECT * INTO v_compra FROM public.compras WHERE id = p_compra_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Compra não encontrada.';
    END IF;

    IF NOT public.tem_papel(v_compra.empresa_id, ARRAY['dono', 'gerente', 'estoque']) THEN
        RAISE EXCEPTION 'Acesso negado: sem permissão para cancelar compras desta empresa.';
    END IF;

    IF v_compra.status NOT IN ('rascunho', 'pedida') THEN
        RAISE EXCEPTION 'Apenas compras em "rascunho" ou "pedida" podem ser canceladas. Status: %', v_compra.status;
    END IF;

    UPDATE public.compras
    SET status = 'cancelada',
        observacao = coalesce(observacao || ' | ', '') || 'Cancelada: ' || coalesce(p_motivo, '')
    WHERE id = p_compra_id;

    RETURN json_build_object('sucesso', true, 'compra_id', p_compra_id, 'status', 'cancelada');
END;
$$;

REVOKE ALL ON FUNCTION public.cancelar_compra(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancelar_compra(uuid, text) TO authenticated;

-- 7. Bloquear DELETE em vendas faturadas e compras recebidas
DROP POLICY IF EXISTS "Dono, Gerente e Vendedor inserem e editam vendas" ON public.vendas;
DROP POLICY IF EXISTS "Dono, Gerente e Vendedor inserem vendas" ON public.vendas;
DROP POLICY IF EXISTS "Dono, Gerente e Vendedor editam vendas abertas" ON public.vendas;
DROP POLICY IF EXISTS "Dono e Gerente excluem apenas orcamentos" ON public.vendas;
CREATE POLICY "Dono, Gerente e Vendedor inserem vendas" ON public.vendas
    FOR INSERT WITH CHECK (public.tem_papel(empresa_id, ARRAY['dono', 'gerente', 'vendedor']) AND status IN ('orcamento', 'pedido'));
CREATE POLICY "Dono, Gerente e Vendedor editam vendas abertas" ON public.vendas
    FOR UPDATE USING (public.tem_papel(empresa_id, ARRAY['dono', 'gerente', 'vendedor']) AND status IN ('orcamento', 'pedido'))
    WITH CHECK (status IN ('orcamento', 'pedido'));
CREATE POLICY "Dono e Gerente excluem apenas orcamentos" ON public.vendas
    FOR DELETE USING (public.tem_papel(empresa_id, ARRAY['dono', 'gerente']) AND status = 'orcamento');

DROP POLICY IF EXISTS "Dono, Gerente e Estoque gerenciam compras" ON public.compras;
DROP POLICY IF EXISTS "Dono, Gerente e Estoque inserem compras" ON public.compras;
DROP POLICY IF EXISTS "Dono, Gerente e Estoque editam compras abertas" ON public.compras;
DROP POLICY IF EXISTS "Dono e Gerente excluem apenas rascunhos de compra" ON public.compras;
CREATE POLICY "Dono, Gerente e Estoque inserem compras" ON public.compras
    FOR INSERT WITH CHECK (public.tem_papel(empresa_id, ARRAY['dono', 'gerente', 'estoque']) AND status IN ('rascunho', 'pedida'));
CREATE POLICY "Dono, Gerente e Estoque editam compras abertas" ON public.compras
    FOR UPDATE USING (public.tem_papel(empresa_id, ARRAY['dono', 'gerente', 'estoque']) AND status IN ('rascunho', 'pedida'))
    WITH CHECK (status IN ('rascunho', 'pedida'));
CREATE POLICY "Dono e Gerente excluem apenas rascunhos de compra" ON public.compras
    FOR DELETE USING (public.tem_papel(empresa_id, ARRAY['dono', 'gerente']) AND status = 'rascunho');

-- 8. Hardening de search_path e permissões em todas as funções SECURITY DEFINER legadas (F1–F4)
ALTER FUNCTION public.fn_obter_proximo_numero(uuid, text)  SET search_path = public, pg_temp;
ALTER FUNCTION public.fn_proteger_preco_venda_vendedor()   SET search_path = public, pg_temp;
ALTER FUNCTION public.fn_validar_movimento_estoque()       SET search_path = public, pg_temp;
ALTER FUNCTION public.fn_venda_atribuir_numero()           SET search_path = public, pg_temp;
ALTER FUNCTION public.fn_proteger_status_vendas()          SET search_path = public, pg_temp;
ALTER FUNCTION public.fn_compra_atribuir_numero()          SET search_path = public, pg_temp;
ALTER FUNCTION public.fn_proteger_status_compras()         SET search_path = public, pg_temp;

REVOKE ALL ON FUNCTION public.fn_proteger_preco_venda_vendedor() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_validar_movimento_estoque()     FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_venda_atribuir_numero()         FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_proteger_status_vendas()        FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_compra_atribuir_numero()        FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_proteger_status_compras()       FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_bloquear_itens_venda_fechada()  FROM PUBLIC, anon, authenticated;

-- 9. View estoque_saldo: somente SELECT para authenticated, zero para anon
REVOKE ALL ON public.estoque_saldo FROM anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.estoque_saldo FROM PUBLIC, authenticated;
GRANT SELECT ON public.estoque_saldo TO authenticated;
