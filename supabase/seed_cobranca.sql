-- ==============================================================================
-- Seed de Teste: Cobrança Automática (F9) — Alinhado ao schema SistemaERP (F0-F4)
-- Arquivo: supabase/seed_cobranca.sql
-- Idempotente: limpa dados de teste anteriores e recria os 5 cenários
-- ==============================================================================

DO $$
DECLARE
    v_empresa_id uuid;
    v_cliente_valido_id uuid;
    v_cliente_sem_email_id uuid;
    v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
BEGIN
    -- 1. Obter a primeira empresa de teste ou criar se não existir
    SELECT id INTO v_empresa_id FROM public.empresas LIMIT 1;
    
    IF v_empresa_id IS NULL THEN
        INSERT INTO public.empresas (nome, cnpj, endereco)
        VALUES ('Loja Exemplo Teste', '12.345.678/0001-90', 'Rua das Flores, 123, Centro - São Paulo/SP')
        RETURNING id INTO v_empresa_id;
    ELSE
        UPDATE public.empresas
        SET endereco = COALESCE(NULLIF(endereco, ''), 'Rua das Flores, 123, Centro - São Paulo/SP')
        WHERE id = v_empresa_id;
    END IF;

    -- 2. Garantir cliente com e-mail válido (Ana Teste)
    SELECT id INTO v_cliente_valido_id 
    FROM public.clientes 
    WHERE empresa_id = v_empresa_id AND email = 'ana@loja.test' 
    LIMIT 1;

    IF v_cliente_valido_id IS NULL THEN
        INSERT INTO public.clientes (empresa_id, nome, documento, email)
        VALUES (v_empresa_id, 'Ana Teste', '11144477735', 'ana@loja.test')
        RETURNING id INTO v_cliente_valido_id;
    END IF;

    -- 3. Garantir cliente sem e-mail (Beto Sem Email)
    SELECT id INTO v_cliente_sem_email_id 
    FROM public.clientes 
    WHERE empresa_id = v_empresa_id AND nome = 'Beto Sem Email' 
    LIMIT 1;

    IF v_cliente_sem_email_id IS NULL THEN
        INSERT INTO public.clientes (empresa_id, nome, documento, email)
        VALUES (v_empresa_id, 'Beto Sem Email', '22255588846', NULL)
        RETURNING id INTO v_cliente_sem_email_id;
    END IF;

    -- 4. Limpar envios e títulos de teste prévios para garantir idempotência
    DELETE FROM public.cobranca_envios 
    WHERE titulo_id IN (
        SELECT id FROM public.titulos WHERE descricao LIKE 'Teste régua%'
    );

    DELETE FROM public.titulos 
    WHERE descricao LIKE 'Teste régua%';

    -- 5. Inserir os 5 títulos do teste (origem = 'avulso' conforme enum origem_titulo da F3):
    INSERT INTO public.titulos (empresa_id, cliente_id, origem, descricao, parcela, valor, vencimento, tipo, status)
    VALUES (v_empresa_id, v_cliente_valido_id, 'avulso', 'Teste régua · lembrete (+3d)', 1, 150.00, v_hoje + 3, 'receber', 'aberto');

    INSERT INTO public.titulos (empresa_id, cliente_id, origem, descricao, parcela, valor, vencimento, tipo, status)
    VALUES (v_empresa_id, v_cliente_valido_id, 'avulso', 'Teste régua · vence hoje (0d)', 1, 250.00, v_hoje, 'receber', 'aberto');

    INSERT INTO public.titulos (empresa_id, cliente_id, origem, descricao, parcela, valor, vencimento, tipo, status)
    VALUES (v_empresa_id, v_cliente_valido_id, 'avulso', 'Teste régua · atrasado (-3d)', 1, 350.00, v_hoje - 3, 'receber', 'aberto');

    INSERT INTO public.titulos (empresa_id, cliente_id, origem, descricao, parcela, valor, vencimento, tipo, status)
    VALUES (v_empresa_id, v_cliente_valido_id, 'avulso', 'Teste régua · vou pagar', 1, 450.00, v_hoje, 'receber', 'aberto');

    INSERT INTO public.titulos (empresa_id, cliente_id, origem, descricao, parcela, valor, vencimento, tipo, status)
    VALUES (v_empresa_id, v_cliente_sem_email_id, 'avulso', 'Teste régua · sem email (+3d)', 1, 550.00, v_hoje + 3, 'receber', 'aberto');
END $$;
