-- ====================================================================
-- MIGRAÇÃO P6 (020_fiscal): FISCAL BIPMS (NF-e Produto + NFS-e Serviço
-- + Simples Nacional + Baixa Automática de Estoque e Serviço)
-- Idempotente, multi-tenant (empresa_id + tem_papel), independente de 010.
-- ====================================================================

-- 1. CAMPOS FISCAIS EMPRESAS (Simples Nacional + Emitente BIPMS) --------
ALTER TABLE public.empresas
    ADD COLUMN IF NOT EXISTS razao_social text,
    ADD COLUMN IF NOT EXISTS inscricao_estadual text,
    ADD COLUMN IF NOT EXISTS inscricao_municipal text,
    ADD COLUMN IF NOT EXISTS regime_tributario text NOT NULL DEFAULT 'simples_nacional',
    ADD COLUMN IF NOT EXISTS cnae text,
    ADD COLUMN IF NOT EXISTS codigo_municipio_ibge text,
    ADD COLUMN IF NOT EXISTS municipio text,
    ADD COLUMN IF NOT EXISTS uf text,
    ADD COLUMN IF NOT EXISTS cep text,
    ADD COLUMN IF NOT EXISTS ambiente_fiscal text NOT NULL DEFAULT 'homologacao',
    ADD COLUMN IF NOT EXISTS serie_nfe integer NOT NULL DEFAULT 1,
    ADD COLUMN IF NOT EXISTS serie_nfse integer NOT NULL DEFAULT 1;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_empresas_regime_tributario') THEN
        ALTER TABLE public.empresas
            ADD CONSTRAINT chk_empresas_regime_tributario
            CHECK (regime_tributario IN ('simples_nacional', 'simples_nacional_excesso', 'lucro_presumido', 'lucro_real', 'mei'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_empresas_ambiente_fiscal') THEN
        ALTER TABLE public.empresas
            ADD CONSTRAINT chk_empresas_ambiente_fiscal
            CHECK (ambiente_fiscal IN ('homologacao', 'producao'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_empresas_series_fiscais') THEN
        ALTER TABLE public.empresas
            ADD CONSTRAINT chk_empresas_series_fiscais
            CHECK (serie_nfe > 0 AND serie_nfse > 0);
    END IF;
END $$;

-- 2. CAMPOS FISCAIS PRODUTOS / SERVIÇOS -------------------------------
ALTER TABLE public.produtos
    ADD COLUMN IF NOT EXISTS tipo_item text,
    ADD COLUMN IF NOT EXISTS ncm text,
    ADD COLUMN IF NOT EXISTS cest text,
    ADD COLUMN IF NOT EXISTS codigo_servico_lc116 text,
    ADD COLUMN IF NOT EXISTS cfop_padrao text,
    ADD COLUMN IF NOT EXISTS csosn_padrao text,
    ADD COLUMN IF NOT EXISTS aliquota_iss numeric(5,2) NOT NULL DEFAULT 0.00;

UPDATE public.produtos
   SET tipo_item = tipo
 WHERE tipo_item IS NULL;

ALTER TABLE public.produtos
    ALTER COLUMN tipo_item SET NOT NULL;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_produtos_tipo_item') THEN
        ALTER TABLE public.produtos
            ADD CONSTRAINT chk_produtos_tipo_item
            CHECK (tipo_item IN ('produto', 'servico'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_produtos_aliquota_iss') THEN
        ALTER TABLE public.produtos
            ADD CONSTRAINT chk_produtos_aliquota_iss
            CHECK (aliquota_iss >= 0 AND aliquota_iss <= 100);
    END IF;
END $$;

CREATE OR REPLACE FUNCTION public.fn_produtos_sync_tipo_item()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF new.tipo_item IS NULL THEN
            new.tipo_item := coalesce(new.tipo, 'produto');
        END IF;
        IF new.tipo IS NULL THEN
            new.tipo := new.tipo_item;
        END IF;
        IF new.tipo_item <> new.tipo THEN
            new.tipo := new.tipo_item;
        END IF;
    ELSE
        IF new.tipo_item IS DISTINCT FROM old.tipo_item THEN
            new.tipo := new.tipo_item;
        ELSIF new.tipo IS DISTINCT FROM old.tipo THEN
            new.tipo_item := new.tipo;
        END IF;
    END IF;
    RETURN new;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_produtos_sync_tipo_item() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_produtos_sync_tipo_item ON public.produtos;
CREATE TRIGGER trg_produtos_sync_tipo_item
    BEFORE INSERT OR UPDATE ON public.produtos
    FOR EACH ROW EXECUTE FUNCTION public.fn_produtos_sync_tipo_item();

-- 3. ENDEREÇO / IE COMPLEMENTAR EM CLIENTES ---------------------------
ALTER TABLE public.clientes
    ADD COLUMN IF NOT EXISTS inscricao_estadual text,
    ADD COLUMN IF NOT EXISTS cep text,
    ADD COLUMN IF NOT EXISTS logradouro text,
    ADD COLUMN IF NOT EXISTS numero_endereco text,
    ADD COLUMN IF NOT EXISTS bairro text,
    ADD COLUMN IF NOT EXISTS uf text,
    ADD COLUMN IF NOT EXISTS codigo_municipio_ibge text;

-- 4. TABELA NOTAS_FISCAIS ---------------------------------------------
CREATE TABLE IF NOT EXISTS public.notas_fiscais (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    empresa_id uuid NOT NULL REFERENCES public.empresas(id) ON DELETE RESTRICT,
    tipo text NOT NULL CHECK (tipo IN ('nfe', 'nfse')),
    status text NOT NULL DEFAULT 'rascunho'
        CHECK (status IN ('rascunho', 'processando', 'autorizada', 'rejeitada', 'cancelada')),
    ambiente text NOT NULL DEFAULT 'homologacao'
        CHECK (ambiente IN ('homologacao', 'producao')),
    venda_id uuid REFERENCES public.vendas(id) ON DELETE RESTRICT,
    titulo_id uuid, -- vínculo solto opcional com 010_financeiro (sem FK rígida)
    cliente_id uuid NOT NULL REFERENCES public.clientes(id) ON DELETE RESTRICT,
    numero integer,
    serie integer NOT NULL DEFAULT 1 CHECK (serie > 0),
    chave_acesso text,
    protocolo text,
    bipms_id text,
    xml_url text,
    pdf_url text,
    motivo_rejeicao text,
    motivo_cancelamento text,
    natureza_operacao text NOT NULL DEFAULT 'Venda de mercadoria',
    valor_produtos numeric(12,2) NOT NULL DEFAULT 0.00 CHECK (valor_produtos >= 0),
    valor_servicos numeric(12,2) NOT NULL DEFAULT 0.00 CHECK (valor_servicos >= 0),
    valor_desconto numeric(12,2) NOT NULL DEFAULT 0.00 CHECK (valor_desconto >= 0),
    valor_iss numeric(12,2) NOT NULL DEFAULT 0.00 CHECK (valor_iss >= 0),
    valor_total numeric(12,2) NOT NULL DEFAULT 0.00 CHECK (valor_total >= 0),
    payload_envio jsonb,
    resposta_bipms jsonb,
    emitida_em timestamptz,
    cancelada_em timestamptz,
    criado_por uuid NOT NULL DEFAULT auth.uid(),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uk_notas_fiscais_empresa_numero UNIQUE (empresa_id, tipo, serie, numero),
    CONSTRAINT uk_notas_fiscais_empresa_chave UNIQUE (empresa_id, chave_acesso)
);

CREATE INDEX IF NOT EXISTS idx_notas_fiscais_empresa_status
    ON public.notas_fiscais(empresa_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_notas_fiscais_venda
    ON public.notas_fiscais(empresa_id, venda_id) WHERE venda_id IS NOT NULL;

-- 5. TABELA NOTA_FISCAL_ITENS -----------------------------------------
CREATE TABLE IF NOT EXISTS public.nota_fiscal_itens (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    empresa_id uuid NOT NULL REFERENCES public.empresas(id) ON DELETE RESTRICT,
    nota_fiscal_id uuid NOT NULL REFERENCES public.notas_fiscais(id) ON DELETE CASCADE,
    produto_id uuid NOT NULL REFERENCES public.produtos(id) ON DELETE RESTRICT,
    tipo_item text NOT NULL CHECK (tipo_item IN ('produto', 'servico')),
    descricao text NOT NULL,
    unidade text NOT NULL DEFAULT 'UN',
    quantidade numeric(12,4) NOT NULL CHECK (quantidade > 0),
    valor_unitario numeric(12,2) NOT NULL CHECK (valor_unitario >= 0),
    valor_desconto numeric(12,2) NOT NULL DEFAULT 0.00 CHECK (valor_desconto >= 0),
    valor_total numeric(12,2) NOT NULL
        GENERATED ALWAYS AS (round(quantidade * valor_unitario, 2) - valor_desconto) STORED,
    ncm text,
    cfop text,
    csosn text,
    codigo_servico_lc116 text,
    aliquota_iss numeric(5,2) NOT NULL DEFAULT 0.00 CHECK (aliquota_iss >= 0 AND aliquota_iss <= 100),
    valor_iss numeric(12,2) NOT NULL DEFAULT 0.00 CHECK (valor_iss >= 0),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_nota_fiscal_itens_nota
    ON public.nota_fiscal_itens(nota_fiscal_id);

-- 6. TABELA NOTA_FISCAL_EVENTOS ---------------------------------------
CREATE TABLE IF NOT EXISTS public.nota_fiscal_eventos (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    empresa_id uuid NOT NULL REFERENCES public.empresas(id) ON DELETE RESTRICT,
    nota_fiscal_id uuid NOT NULL REFERENCES public.notas_fiscais(id) ON DELETE CASCADE,
    tipo_evento text NOT NULL CHECK (tipo_evento IN (
        'preparacao', 'envio_bipms', 'autorizacao', 'rejeicao',
        'baixa_estoque', 'baixa_servico', 'cancelamento', 'estorno_baixa', 'erro'
    )),
    status_anterior text,
    status_novo text,
    mensagem text NOT NULL,
    detalhes jsonb,
    criado_por uuid DEFAULT auth.uid(),
    criado_em timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_nota_fiscal_eventos_nota
    ON public.nota_fiscal_eventos(nota_fiscal_id, criado_em DESC);

-- 7. TABELA NOTA_FISCAL_BAIXAS (estoque + serviço, idempotente) -------
CREATE TABLE IF NOT EXISTS public.nota_fiscal_baixas (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    empresa_id uuid NOT NULL REFERENCES public.empresas(id) ON DELETE RESTRICT,
    nota_fiscal_id uuid NOT NULL REFERENCES public.notas_fiscais(id) ON DELETE CASCADE,
    nota_fiscal_item_id uuid NOT NULL REFERENCES public.nota_fiscal_itens(id) ON DELETE CASCADE,
    produto_id uuid NOT NULL REFERENCES public.produtos(id) ON DELETE RESTRICT,
    tipo_baixa text NOT NULL CHECK (tipo_baixa IN ('estoque', 'servico')),
    quantidade numeric(12,4) NOT NULL CHECK (quantidade > 0),
    origem_baixa text NOT NULL CHECK (origem_baixa IN ('nota_fiscal', 'venda_ja_baixada')),
    estoque_movimento_id uuid REFERENCES public.estoque_movimentos(id) ON DELETE RESTRICT,
    status text NOT NULL DEFAULT 'baixado' CHECK (status IN ('baixado', 'estornado')),
    estornado_em timestamptz,
    criado_por uuid DEFAULT auth.uid(),
    criado_em timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uk_nota_fiscal_baixas_item UNIQUE (nota_fiscal_item_id)
);

CREATE INDEX IF NOT EXISTS idx_nota_fiscal_baixas_nota
    ON public.nota_fiscal_baixas(nota_fiscal_id);

-- 8. PROTEÇÃO DA MÁQUINA DE ESTADOS -----------------------------------
CREATE OR REPLACE FUNCTION public.fn_proteger_status_notas_fiscais()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF old.status = 'cancelada' AND new.status IS DISTINCT FROM 'cancelada' THEN
        RAISE EXCEPTION 'Nota fiscal já está cancelada e não pode mudar de status.';
    END IF;
    IF old.status = 'autorizada' AND new.status NOT IN ('autorizada', 'cancelada') THEN
        RAISE EXCEPTION 'Nota fiscal autorizada só pode transitar para cancelada.';
    END IF;
    IF old.status = 'rascunho' AND new.status NOT IN ('rascunho', 'processando', 'autorizada', 'rejeitada', 'cancelada') THEN
        RAISE EXCEPTION 'Transição de status inválida para nota em rascunho: %', new.status;
    END IF;
    IF old.status = 'rejeitada' AND new.status NOT IN ('rascunho', 'processando', 'autorizada', 'rejeitada', 'cancelada') THEN
        RAISE EXCEPTION 'Transição de status inválida para nota rejeitada: %', new.status;
    END IF;
    IF old.status = 'processando' AND new.status NOT IN ('processando', 'autorizada', 'rejeitada', 'cancelada') THEN
        RAISE EXCEPTION 'Transição de status inválida para nota em processamento: %', new.status;
    END IF;
    new.updated_at := now();
    RETURN new;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_proteger_status_notas_fiscais() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_proteger_status_notas_fiscais ON public.notas_fiscais;
CREATE TRIGGER trg_proteger_status_notas_fiscais
    BEFORE UPDATE OF status ON public.notas_fiscais
    FOR EACH ROW EXECUTE FUNCTION public.fn_proteger_status_notas_fiscais();

-- 9. AUDITORIA AUTOMÁTICA ---------------------------------------------
DROP TRIGGER IF EXISTS trg_auditar_notas_fiscais ON public.notas_fiscais;
CREATE TRIGGER trg_auditar_notas_fiscais
    AFTER INSERT OR UPDATE OR DELETE ON public.notas_fiscais
    FOR EACH ROW EXECUTE FUNCTION public.fn_auditar();

DROP TRIGGER IF EXISTS trg_auditar_nota_fiscal_baixas ON public.nota_fiscal_baixas;
CREATE TRIGGER trg_auditar_nota_fiscal_baixas
    AFTER INSERT OR UPDATE OR DELETE ON public.nota_fiscal_baixas
    FOR EACH ROW EXECUTE FUNCTION public.fn_auditar();

-- 10. ROW LEVEL SECURITY & GRANTS -------------------------------------
ALTER TABLE public.notas_fiscais       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nota_fiscal_itens   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nota_fiscal_eventos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.nota_fiscal_baixas  ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Membros leem notas fiscais da empresa" ON public.notas_fiscais;
CREATE POLICY "Membros leem notas fiscais da empresa" ON public.notas_fiscais
    FOR SELECT USING (public.tem_papel(empresa_id, null::text[]));

DROP POLICY IF EXISTS "Membros leem itens de nota fiscal da empresa" ON public.nota_fiscal_itens;
CREATE POLICY "Membros leem itens de nota fiscal da empresa" ON public.nota_fiscal_itens
    FOR SELECT USING (public.tem_papel(empresa_id, null::text[]));

DROP POLICY IF EXISTS "Membros leem eventos de nota fiscal da empresa" ON public.nota_fiscal_eventos;
CREATE POLICY "Membros leem eventos de nota fiscal da empresa" ON public.nota_fiscal_eventos
    FOR SELECT USING (public.tem_papel(empresa_id, null::text[]));

DROP POLICY IF EXISTS "Membros leem baixas fiscais da empresa" ON public.nota_fiscal_baixas;
CREATE POLICY "Membros leem baixas fiscais da empresa" ON public.nota_fiscal_baixas
    FOR SELECT USING (public.tem_papel(empresa_id, null::text[]));

-- Escrita estritamente via RPCs atômicas (impede adulteração de status/chave/totais via API direta)
REVOKE ALL ON TABLE
    public.notas_fiscais,
    public.nota_fiscal_itens,
    public.nota_fiscal_eventos,
    public.nota_fiscal_baixas
FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE
    public.notas_fiscais,
    public.nota_fiscal_itens,
    public.nota_fiscal_eventos,
    public.nota_fiscal_baixas
TO authenticated;

-- 11. RPC ATÔMICA: preparar_nota_fiscal -------------------------------
CREATE OR REPLACE FUNCTION public.preparar_nota_fiscal(
    p_empresa_id uuid,
    p_tipo text,
    p_cliente_id uuid DEFAULT NULL,
    p_venda_id uuid DEFAULT NULL,
    p_itens jsonb DEFAULT NULL,
    p_natureza_operacao text DEFAULT NULL,
    p_titulo_id uuid DEFAULT NULL,
    p_nota_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_emp record;
    v_cli record;
    v_venda record;
    v_nota record;
    v_cliente_id uuid := p_cliente_id;
    v_cnpj_emp text;
    v_doc_cli text;
    v_ibge_emp text;
    v_serie integer;
    v_numero integer;
    v_nota_id uuid;
    v_pode_editar_preco boolean;
    v_itens_count integer := 0;
    v_valor_produtos numeric(12,2) := 0.00;
    v_valor_servicos numeric(12,2) := 0.00;
    v_valor_desconto numeric(12,2) := 0.00;
    v_valor_iss numeric(12,2) := 0.00;
    v_valor_total numeric(12,2) := 0.00;
    v_item_elem jsonb;
    v_prod record;
    v_qtd numeric(12,4);
    v_unit numeric(12,2);
    v_desc numeric(12,2);
    v_total_item numeric(12,2);
    v_aliq_iss numeric(5,2);
    v_item_iss numeric(12,2);
    v_ncm text;
    v_cfop text;
    v_csosn text;
    v_lc116 text;
    v_saldo numeric(12,4);
    v_ja_baixado_venda boolean;
    v_rec record;
    v_natureza text;
BEGIN
    IF p_empresa_id IS NULL OR NOT public.tem_papel(p_empresa_id, ARRAY['admin', 'financeiro', 'vendedor']) THEN
        RAISE EXCEPTION 'Você não tem permissão para preparar notas fiscais nesta empresa.'
            USING ERRCODE = '42501';
    END IF;

    IF p_tipo NOT IN ('nfe', 'nfse') THEN
        RAISE EXCEPTION 'Tipo de nota inválido. Escolha NF-e (produto) ou NFS-e (serviço).';
    END IF;

    -- 1. Valida emitente (empresa + Simples Nacional)
    SELECT * INTO v_emp FROM public.empresas WHERE id = p_empresa_id AND ativo;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Empresa não encontrada ou inativa.';
    END IF;

    v_cnpj_emp := regexp_replace(coalesce(v_emp.cnpj, ''), '\D', '', 'g');
    IF length(v_cnpj_emp) <> 14 OR v_cnpj_emp ~ '^0+$' THEN
        RAISE EXCEPTION 'Não foi possível preparar a nota. O CNPJ da empresa está incompleto. Corrija em Configuração Fiscal e tente de novo.';
    END IF;

    IF nullif(btrim(coalesce(v_emp.regime_tributario, '')), '') IS NULL THEN
        RAISE EXCEPTION 'Não foi possível preparar a nota. O regime tributário da empresa não foi configurado. Ajuste em Configuração Fiscal.';
    END IF;

    v_ibge_emp := regexp_replace(coalesce(v_emp.codigo_municipio_ibge, ''), '\D', '', 'g');
    IF length(v_ibge_emp) <> 7 THEN
        RAISE EXCEPTION 'Não foi possível preparar a nota. O código do município (IBGE) da empresa está incompleto. Preencha os 7 dígitos em Configuração Fiscal.';
    END IF;

    IF p_tipo = 'nfe' THEN
        IF nullif(btrim(coalesce(v_emp.uf, '')), '') IS NULL OR length(btrim(v_emp.uf)) <> 2 THEN
            RAISE EXCEPTION 'Não foi possível preparar a nota. A UF da empresa não está configurada. Ajuste em Configuração Fiscal e tente de novo.';
        END IF;
        IF v_emp.regime_tributario IN ('simples_nacional', 'simples_nacional_excesso', 'mei')
           AND nullif(btrim(coalesce(v_emp.inscricao_estadual, '')), '') IS NULL THEN
            RAISE EXCEPTION 'Não foi possível preparar a nota. A Inscrição Estadual da empresa não está preenchida. Informe em Configuração Fiscal e tente de novo.';
        END IF;
        v_serie := coalesce(v_emp.serie_nfe, 1);
    ELSE
        IF nullif(btrim(coalesce(v_emp.inscricao_municipal, '')), '') IS NULL THEN
            RAISE EXCEPTION 'Não foi possível preparar a nota. A Inscrição Municipal da empresa não está preenchida. Informe em Configuração Fiscal e tente de novo.';
        END IF;
        IF nullif(btrim(coalesce(v_emp.cnae, '')), '') IS NULL THEN
            RAISE EXCEPTION 'Não foi possível preparar a nota. O CNAE da empresa não foi informado. Corrija em Configuração Fiscal e tente de novo.';
        END IF;
        v_serie := coalesce(v_emp.serie_nfse, 1);
    END IF;

    -- 2. Valida venda vinculada (se houver)
    IF p_venda_id IS NOT NULL THEN
        SELECT * INTO v_venda FROM public.vendas WHERE id = p_venda_id AND empresa_id = p_empresa_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Venda não encontrada para esta empresa. Selecione uma venda válida e tente de novo.';
        END IF;
        IF v_venda.status = 'cancelada' THEN
            RAISE EXCEPTION 'Não foi possível preparar a nota. A venda selecionada está cancelada.';
        END IF;
        IF EXISTS (
            SELECT 1 FROM public.notas_fiscais nf
            WHERE nf.empresa_id = p_empresa_id
              AND nf.venda_id = p_venda_id
              AND nf.tipo = p_tipo
              AND nf.status IN ('processando', 'autorizada')
              AND (p_nota_id IS NULL OR nf.id <> p_nota_id)
        ) THEN
            RAISE EXCEPTION 'Já existe uma nota fiscal % autorizada ou em processamento para esta venda.', upper(p_tipo);
        END IF;
        IF v_cliente_id IS NULL THEN
            v_cliente_id := v_venda.cliente_id;
        END IF;
    END IF;

    -- 3. Valida destinatário (cliente + CPF/CNPJ)
    IF v_cliente_id IS NULL THEN
        RAISE EXCEPTION 'Selecione um cliente antes de preparar a nota fiscal.';
    END IF;

    SELECT * INTO v_cli FROM public.clientes WHERE id = v_cliente_id AND empresa_id = p_empresa_id AND ativo;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Cliente não encontrado ou inativo. Selecione um cliente válido e tente de novo.';
    END IF;

    v_doc_cli := regexp_replace(coalesce(v_cli.documento, ''), '\D', '', 'g');
    IF length(v_doc_cli) = 0 THEN
        RAISE EXCEPTION 'Não foi possível emitir a nota. O CPF/CNPJ do cliente está em branco. Corrija o cadastro e tente de novo.';
    END IF;
    IF length(v_doc_cli) NOT IN (11, 14) OR v_doc_cli ~ '^0+$' THEN
        RAISE EXCEPTION 'Não foi possível emitir a nota. O CNPJ do cliente está incompleto. Corrija o cadastro e tente de novo.';
    END IF;

    -- 4. Se está atualizando nota existente, garante status editável
    IF p_nota_id IS NOT NULL THEN
        SELECT * INTO v_nota FROM public.notas_fiscais WHERE id = p_nota_id AND empresa_id = p_empresa_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Nota fiscal não encontrada nesta empresa.';
        END IF;
        IF v_nota.status NOT IN ('rascunho', 'rejeitada') THEN
            RAISE EXCEPTION 'Apenas notas em rascunho ou rejeitadas podem ser alteradas. Status atual: %', v_nota.status;
        END IF;
        IF v_nota.tipo <> p_tipo THEN
            RAISE EXCEPTION 'Não é possível mudar o tipo de uma nota já criada.';
        END IF;
        v_numero := coalesce(v_nota.numero, public.fn_obter_proximo_numero(p_empresa_id, 'fiscal_' || p_tipo || '_s' || v_serie));
        v_serie := v_nota.serie;
        v_nota_id := v_nota.id;
    ELSE
        v_numero := public.fn_obter_proximo_numero(p_empresa_id, 'fiscal_' || p_tipo || '_s' || v_serie);
        v_natureza := coalesce(
            nullif(btrim(p_natureza_operacao), ''),
            CASE WHEN p_tipo = 'nfe' THEN 'Venda de mercadoria' ELSE 'Prestação de serviços' END
        );
        INSERT INTO public.notas_fiscais (
            empresa_id, tipo, status, ambiente, venda_id, titulo_id, cliente_id,
            numero, serie, natureza_operacao, criado_por
        ) VALUES (
            p_empresa_id, p_tipo, 'rascunho', v_emp.ambiente_fiscal, p_venda_id, p_titulo_id, v_cliente_id,
            v_numero, v_serie, v_natureza, coalesce(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid)
        ) RETURNING id INTO v_nota_id;
    END IF;

    DELETE FROM public.nota_fiscal_itens WHERE nota_fiscal_id = v_nota_id;

    v_pode_editar_preco := public.tem_papel(p_empresa_id, ARRAY['admin', 'financeiro']);

    -- 5. Monta e valida itens (via p_itens JSONB ou via venda_itens)
    IF p_itens IS NOT NULL AND jsonb_typeof(p_itens) = 'array' AND jsonb_array_length(p_itens) > 0 THEN
        FOR v_item_elem IN SELECT value FROM jsonb_array_elements(p_itens) LOOP
            SELECT * INTO v_prod
            FROM public.produtos
            WHERE id = (v_item_elem->>'produto_id')::uuid
              AND empresa_id = p_empresa_id
              AND ativo;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'Produto ou serviço não encontrado ou inativo.';
            END IF;

            IF p_tipo = 'nfe' AND v_prod.tipo_item <> 'produto' THEN
                RAISE EXCEPTION 'O item "%" é um serviço e não pode entrar em NF-e de produto. Emita uma NFS-e.', v_prod.nome;
            END IF;
            IF p_tipo = 'nfse' AND v_prod.tipo_item <> 'servico' THEN
                RAISE EXCEPTION 'O item "%" é um produto físico e não pode entrar em NFS-e de serviço. Emita uma NF-e.', v_prod.nome;
            END IF;

            v_qtd := coalesce((v_item_elem->>'quantidade')::numeric(12,4), 0);
            IF v_qtd <= 0 THEN
                RAISE EXCEPTION 'Quantidade inválida para "%". Informe valor maior que zero.', v_prod.nome;
            END IF;

            IF v_pode_editar_preco AND (v_item_elem ? 'valor_unitario') AND (v_item_elem->>'valor_unitario') IS NOT NULL THEN
                v_unit := (v_item_elem->>'valor_unitario')::numeric(12,2);
            ELSE
                v_unit := v_prod.preco_venda;
            END IF;
            IF v_unit < 0 THEN
                RAISE EXCEPTION 'Valor unitário inválido para "%".', v_prod.nome;
            END IF;

            v_desc := coalesce((v_item_elem->>'valor_desconto')::numeric(12,2), 0.00);
            v_total_item := round(v_qtd * v_unit, 2) - v_desc;
            IF v_total_item < 0 THEN
                RAISE EXCEPTION 'Desconto maior que o valor total no item "%".', v_prod.nome;
            END IF;

            IF p_tipo = 'nfe' THEN
                v_ncm := regexp_replace(coalesce(nullif(v_item_elem->>'ncm', ''), v_prod.ncm, ''), '\D', '', 'g');
                IF length(v_ncm) <> 8 THEN
                    RAISE EXCEPTION 'O produto "%" está sem NCM válido (8 dígitos). Atualize o cadastro fiscal do produto e tente de novo.', v_prod.nome;
                END IF;
                v_cfop := regexp_replace(coalesce(nullif(v_item_elem->>'cfop', ''), v_prod.cfop_padrao, ''), '\D', '', 'g');
                IF length(v_cfop) <> 4 THEN
                    RAISE EXCEPTION 'O produto "%" está sem CFOP padrão (4 dígitos). Atualize o cadastro fiscal do produto e tente de novo.', v_prod.nome;
                END IF;
                v_csosn := regexp_replace(coalesce(nullif(v_item_elem->>'csosn', ''), v_prod.csosn_padrao, ''), '\D', '', 'g');
                IF v_emp.regime_tributario IN ('simples_nacional', 'simples_nacional_excesso', 'mei') AND length(v_csosn) <> 3 THEN
                    RAISE EXCEPTION 'O produto "%" está sem CSOSN (Simples Nacional). Informe o código de 3 dígitos no cadastro do produto e tente de novo.', v_prod.nome;
                END IF;

                v_ja_baixado_venda := p_venda_id IS NOT NULL AND EXISTS (
                    SELECT 1 FROM public.estoque_movimentos em
                    WHERE em.empresa_id = p_empresa_id
                      AND em.origem = 'venda'
                      AND em.origem_id = p_venda_id
                      AND em.produto_id = v_prod.id
                );
                IF NOT v_ja_baixado_venda THEN
                    SELECT coalesce(sum(quantidade), 0) INTO v_saldo
                    FROM public.estoque_movimentos
                    WHERE empresa_id = p_empresa_id AND produto_id = v_prod.id;
                    IF v_saldo < v_qtd THEN
                        RAISE EXCEPTION 'Estoque insuficiente para "%" (disponível: %, necessário: %). Regularize o estoque antes de emitir a NF-e.', v_prod.nome, v_saldo, v_qtd;
                    END IF;
                END IF;

                v_lc116 := null;
                v_aliq_iss := 0.00;
                v_item_iss := 0.00;
                v_valor_produtos := v_valor_produtos + round(v_qtd * v_unit, 2);
            ELSE
                v_lc116 := btrim(coalesce(nullif(v_item_elem->>'codigo_servico_lc116', ''), v_prod.codigo_servico_lc116, ''));
                IF v_lc116 = '' THEN
                    RAISE EXCEPTION 'O serviço "%" está sem código LC 116. Atualize o cadastro fiscal do serviço e tente de novo.', v_prod.nome;
                END IF;
                v_aliq_iss := coalesce((v_item_elem->>'aliquota_iss')::numeric(5,2), v_prod.aliquota_iss, 0.00);
                v_item_iss := round(v_total_item * (v_aliq_iss / 100.0), 2);
                v_ncm := null;
                v_cfop := null;
                v_csosn := null;
                v_valor_servicos := v_valor_servicos + round(v_qtd * v_unit, 2);
                v_valor_iss := v_valor_iss + v_item_iss;
            END IF;

            v_valor_desconto := v_valor_desconto + v_desc;
            v_itens_count := v_itens_count + 1;

            INSERT INTO public.nota_fiscal_itens (
                empresa_id, nota_fiscal_id, produto_id, tipo_item, descricao, unidade,
                quantidade, valor_unitario, valor_desconto, ncm, cfop, csosn,
                codigo_servico_lc116, aliquota_iss, valor_iss
            ) VALUES (
                p_empresa_id, v_nota_id, v_prod.id, v_prod.tipo_item, v_prod.nome, v_prod.unidade,
                v_qtd, v_unit, v_desc, v_ncm, v_cfop, v_csosn,
                v_lc116, v_aliq_iss, v_item_iss
            );
        END LOOP;
    ELSIF p_venda_id IS NOT NULL THEN
        FOR v_rec IN (
            SELECT vi.produto_id, vi.quantidade, vi.preco_unitario,
                   p.nome, p.unidade, p.tipo_item, p.ncm, p.cfop_padrao, p.csosn_padrao,
                   p.codigo_servico_lc116, p.aliquota_iss
            FROM public.venda_itens vi
            JOIN public.produtos p ON p.id = vi.produto_id AND p.empresa_id = p_empresa_id
            WHERE vi.venda_id = p_venda_id
              AND vi.empresa_id = p_empresa_id
              AND p.tipo_item = CASE WHEN p_tipo = 'nfe' THEN 'produto' ELSE 'servico' END
        ) LOOP
            v_qtd := v_rec.quantidade;
            v_unit := v_rec.preco_unitario;
            v_total_item := round(v_qtd * v_unit, 2);

            IF p_tipo = 'nfe' THEN
                v_ncm := regexp_replace(coalesce(v_rec.ncm, ''), '\D', '', 'g');
                IF length(v_ncm) <> 8 THEN
                    RAISE EXCEPTION 'O produto "%" está sem NCM válido (8 dígitos). Atualize o cadastro fiscal do produto e tente de novo.', v_rec.nome;
                END IF;
                v_cfop := regexp_replace(coalesce(v_rec.cfop_padrao, ''), '\D', '', 'g');
                IF length(v_cfop) <> 4 THEN
                    RAISE EXCEPTION 'O produto "%" está sem CFOP padrão (4 dígitos). Atualize o cadastro fiscal do produto e tente de novo.', v_rec.nome;
                END IF;
                v_csosn := regexp_replace(coalesce(v_rec.csosn_padrao, ''), '\D', '', 'g');
                IF v_emp.regime_tributario IN ('simples_nacional', 'simples_nacional_excesso', 'mei') AND length(v_csosn) <> 3 THEN
                    RAISE EXCEPTION 'O produto "%" está sem CSOSN (Simples Nacional). Informe o código de 3 dígitos no cadastro do produto e tente de novo.', v_rec.nome;
                END IF;

                v_ja_baixado_venda := EXISTS (
                    SELECT 1 FROM public.estoque_movimentos em
                    WHERE em.empresa_id = p_empresa_id
                      AND em.origem = 'venda'
                      AND em.origem_id = p_venda_id
                      AND em.produto_id = v_rec.produto_id
                );
                IF NOT v_ja_baixado_venda THEN
                    SELECT coalesce(sum(quantidade), 0) INTO v_saldo
                    FROM public.estoque_movimentos
                    WHERE empresa_id = p_empresa_id AND produto_id = v_rec.produto_id;
                    IF v_saldo < v_qtd THEN
                        RAISE EXCEPTION 'Estoque insuficiente para "%" (disponível: %, necessário: %). Regularize o estoque antes de emitir a NF-e.', v_rec.nome, v_saldo, v_qtd;
                    END IF;
                END IF;

                v_lc116 := null;
                v_aliq_iss := 0.00;
                v_item_iss := 0.00;
                v_valor_produtos := v_valor_produtos + v_total_item;
            ELSE
                v_lc116 := btrim(coalesce(v_rec.codigo_servico_lc116, ''));
                IF v_lc116 = '' THEN
                    RAISE EXCEPTION 'O serviço "%" está sem código LC 116. Atualize o cadastro fiscal do serviço e tente de novo.', v_rec.nome;
                END IF;
                v_aliq_iss := coalesce(v_rec.aliquota_iss, 0.00);
                v_item_iss := round(v_total_item * (v_aliq_iss / 100.0), 2);
                v_ncm := null;
                v_cfop := null;
                v_csosn := null;
                v_valor_servicos := v_valor_servicos + v_total_item;
                v_valor_iss := v_valor_iss + v_item_iss;
            END IF;

            v_itens_count := v_itens_count + 1;
            INSERT INTO public.nota_fiscal_itens (
                empresa_id, nota_fiscal_id, produto_id, tipo_item, descricao, unidade,
                quantidade, valor_unitario, valor_desconto, ncm, cfop, csosn,
                codigo_servico_lc116, aliquota_iss, valor_iss
            ) VALUES (
                p_empresa_id, v_nota_id, v_rec.produto_id, v_rec.tipo_item, v_rec.nome, v_rec.unidade,
                v_qtd, v_unit, 0.00, v_ncm, v_cfop, v_csosn,
                v_lc116, v_aliq_iss, v_item_iss
            );
        END LOOP;
    END IF;

    IF v_itens_count = 0 THEN
        IF p_tipo = 'nfe' THEN
            RAISE EXCEPTION 'Não há produtos para emitir NF-e. Adicione ao menos um produto e tente de novo.';
        ELSE
            RAISE EXCEPTION 'Não há serviços para emitir NFS-e. Adicione ao menos um serviço e tente de novo.';
        END IF;
    END IF;

    v_valor_total := (v_valor_produtos + v_valor_servicos) - v_valor_desconto;
    IF v_valor_total <= 0 THEN
        RAISE EXCEPTION 'O valor total da nota fiscal precisa ser maior que zero.';
    END IF;

    UPDATE public.notas_fiscais
       SET cliente_id = v_cliente_id,
           venda_id = p_venda_id,
           titulo_id = coalesce(p_titulo_id, titulo_id),
           status = 'rascunho',
           ambiente = v_emp.ambiente_fiscal,
           numero = v_numero,
           serie = v_serie,
           natureza_operacao = coalesce(nullif(btrim(p_natureza_operacao), ''), natureza_operacao),
           valor_produtos = v_valor_produtos,
           valor_servicos = v_valor_servicos,
           valor_desconto = v_valor_desconto,
           valor_iss = v_valor_iss,
           valor_total = v_valor_total,
           motivo_rejeicao = NULL,
           updated_at = now()
     WHERE id = v_nota_id;

    INSERT INTO public.nota_fiscal_eventos (
        empresa_id, nota_fiscal_id, tipo_evento, status_anterior, status_novo, mensagem, criado_por
    ) VALUES (
        p_empresa_id, v_nota_id, 'preparacao',
        CASE WHEN p_nota_id IS NOT NULL THEN v_nota.status ELSE NULL END,
        'rascunho',
        format('%s #%s (Série %s) preparada com %s item(ns).', upper(p_tipo), v_numero, v_serie, v_itens_count),
        auth.uid()
    );

    RETURN jsonb_build_object(
        'sucesso', true,
        'nota_fiscal_id', v_nota_id,
        'tipo', p_tipo,
        'numero', v_numero,
        'serie', v_serie,
        'status', 'rascunho',
        'valor_total', v_valor_total
    );
END;
$$;

REVOKE ALL ON FUNCTION public.preparar_nota_fiscal(uuid, text, uuid, uuid, jsonb, text, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.preparar_nota_fiscal(uuid, text, uuid, uuid, jsonb, text, uuid, uuid) TO authenticated;

-- 12. RPC ATÔMICA: iniciar_processamento_nota ------------------------
CREATE OR REPLACE FUNCTION public.iniciar_processamento_nota(
    p_nota_id uuid,
    p_payload_envio jsonb DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_nota record;
BEGIN
    SELECT * INTO v_nota FROM public.notas_fiscais WHERE id = p_nota_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Nota fiscal não encontrada.';
    END IF;

    IF NOT public.tem_papel(v_nota.empresa_id, ARRAY['admin', 'financeiro', 'vendedor']) THEN
        RAISE EXCEPTION 'Você não tem permissão para transmitir notas fiscais desta empresa.'
            USING ERRCODE = '42501';
    END IF;

    IF v_nota.status NOT IN ('rascunho', 'rejeitada') THEN
        RAISE EXCEPTION 'Apenas notas em rascunho ou rejeitadas podem ser enviadas. Status atual: %', v_nota.status;
    END IF;

    UPDATE public.notas_fiscais
       SET status = 'processando',
           motivo_rejeicao = NULL,
           payload_envio = coalesce(p_payload_envio, payload_envio),
           updated_at = now()
     WHERE id = p_nota_id;

    INSERT INTO public.nota_fiscal_eventos (
        empresa_id, nota_fiscal_id, tipo_evento, status_anterior, status_novo, mensagem, criado_por
    ) VALUES (
        v_nota.empresa_id, p_nota_id, 'envio_bipms', v_nota.status, 'processando',
        format('Enviando %s #%s para o emissor BIPMS (%s).', upper(v_nota.tipo), v_nota.numero, v_nota.ambiente),
        auth.uid()
    );

    RETURN jsonb_build_object(
        'sucesso', true,
        'nota_fiscal_id', p_nota_id,
        'status', 'processando'
    );
END;
$$;

REVOKE ALL ON FUNCTION public.iniciar_processamento_nota(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.iniciar_processamento_nota(uuid, jsonb) TO authenticated;

-- 13. RPC ATÔMICA: confirmar_autorizacao_nota (baixa estoque + serviço)
CREATE OR REPLACE FUNCTION public.confirmar_autorizacao_nota(
    p_nota_id uuid,
    p_bipms_id text DEFAULT NULL,
    p_chave_acesso text DEFAULT NULL,
    p_numero integer DEFAULT NULL,
    p_serie integer DEFAULT NULL,
    p_protocolo text DEFAULT NULL,
    p_xml_url text DEFAULT NULL,
    p_pdf_url text DEFAULT NULL,
    p_resposta_bipms jsonb DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_nota record;
    v_item record;
    v_custo numeric(12,2);
    v_mov_id uuid;
    v_ja_baixado_venda boolean;
    v_venda_faturada boolean := false;
    v_baixas_estoque integer := 0;
    v_baixas_servico integer := 0;
    v_status_ant text;
    v_num_final integer;
BEGIN
    SELECT * INTO v_nota FROM public.notas_fiscais WHERE id = p_nota_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Nota fiscal não encontrada.';
    END IF;

    IF auth.uid() IS NOT NULL THEN
        IF NOT public.tem_papel(v_nota.empresa_id, ARRAY['admin', 'financeiro', 'vendedor']) THEN
            RAISE EXCEPTION 'Você não tem permissão para autorizar notas fiscais desta empresa.'
                USING ERRCODE = '42501';
        END IF;
    ELSIF current_user NOT IN ('postgres', 'service_role', 'supabase_admin') THEN
        RAISE EXCEPTION 'Acesso negado para confirmação fiscal.' USING ERRCODE = '42501';
    END IF;

    IF v_nota.status = 'autorizada' THEN
        RETURN jsonb_build_object(
            'sucesso', true,
            'nota_fiscal_id', p_nota_id,
            'status', 'autorizada',
            'ja_autorizada', true
        );
    END IF;

    IF v_nota.status = 'cancelada' THEN
        RAISE EXCEPTION 'Nota fiscal cancelada não pode ser autorizada.';
    END IF;

    v_status_ant := v_nota.status;
    v_num_final := coalesce(p_numero, v_nota.numero);

    UPDATE public.notas_fiscais
       SET status = 'autorizada',
           bipms_id = coalesce(nullif(btrim(p_bipms_id), ''), bipms_id),
           chave_acesso = coalesce(nullif(btrim(p_chave_acesso), ''), chave_acesso),
           numero = v_num_final,
           serie = coalesce(p_serie, serie),
           protocolo = coalesce(nullif(btrim(p_protocolo), ''), protocolo),
           xml_url = coalesce(nullif(btrim(p_xml_url), ''), xml_url),
           pdf_url = coalesce(nullif(btrim(p_pdf_url), ''), pdf_url),
           resposta_bipms = coalesce(p_resposta_bipms, resposta_bipms),
           motivo_rejeicao = NULL,
           emitida_em = coalesce(emitida_em, now()),
           updated_at = now()
     WHERE id = p_nota_id;

    IF v_nota.venda_id IS NOT NULL THEN
        SELECT (status = 'faturada') INTO v_venda_faturada
        FROM public.vendas
        WHERE id = v_nota.venda_id AND empresa_id = v_nota.empresa_id;
        v_venda_faturada := coalesce(v_venda_faturada, false);
    END IF;

    -- Baixa automática de estoque (produtos) e de serviço
    FOR v_item IN (
        SELECT nfi.*
        FROM public.nota_fiscal_itens nfi
        WHERE nfi.nota_fiscal_id = p_nota_id
          AND nfi.empresa_id = v_nota.empresa_id
          AND NOT EXISTS (
              SELECT 1 FROM public.nota_fiscal_baixas b WHERE b.nota_fiscal_item_id = nfi.id
          )
    ) LOOP
        IF v_item.tipo_item = 'produto' THEN
            v_ja_baixado_venda := v_nota.venda_id IS NOT NULL AND EXISTS (
                SELECT 1 FROM public.estoque_movimentos em
                WHERE em.empresa_id = v_nota.empresa_id
                  AND em.origem = 'venda'
                  AND em.origem_id = v_nota.venda_id
                  AND em.produto_id = v_item.produto_id
            );

            IF v_ja_baixado_venda THEN
                INSERT INTO public.nota_fiscal_baixas (
                    empresa_id, nota_fiscal_id, nota_fiscal_item_id, produto_id,
                    tipo_baixa, quantidade, origem_baixa, estoque_movimento_id, status, criado_por
                ) VALUES (
                    v_nota.empresa_id, p_nota_id, v_item.id, v_item.produto_id,
                    'estoque', v_item.quantidade, 'venda_ja_baixada', NULL, 'baixado',
                    coalesce(auth.uid(), v_nota.criado_por)
                );
            ELSE
                SELECT coalesce(custo_medio, 0.00) INTO v_custo
                FROM public.produtos
                WHERE id = v_item.produto_id AND empresa_id = v_nota.empresa_id;

                INSERT INTO public.estoque_movimentos (
                    empresa_id, produto_id, tipo, quantidade, custo_unitario,
                    origem, origem_id, motivo, criado_por
                ) VALUES (
                    v_nota.empresa_id, v_item.produto_id, 'saida', -v_item.quantidade, coalesce(v_custo, 0.00),
                    'venda', p_nota_id,
                    'Baixa automática NF-e #' || coalesce(v_num_final::text, p_nota_id::text),
                    coalesce(auth.uid(), v_nota.criado_por)
                ) RETURNING id INTO v_mov_id;

                INSERT INTO public.nota_fiscal_baixas (
                    empresa_id, nota_fiscal_id, nota_fiscal_item_id, produto_id,
                    tipo_baixa, quantidade, origem_baixa, estoque_movimento_id, status, criado_por
                ) VALUES (
                    v_nota.empresa_id, p_nota_id, v_item.id, v_item.produto_id,
                    'estoque', v_item.quantidade, 'nota_fiscal', v_mov_id, 'baixado',
                    coalesce(auth.uid(), v_nota.criado_por)
                );
                v_baixas_estoque := v_baixas_estoque + 1;
            END IF;
        ELSE
            INSERT INTO public.nota_fiscal_baixas (
                empresa_id, nota_fiscal_id, nota_fiscal_item_id, produto_id,
                tipo_baixa, quantidade, origem_baixa, estoque_movimento_id, status, criado_por
            ) VALUES (
                v_nota.empresa_id, p_nota_id, v_item.id, v_item.produto_id,
                'servico', v_item.quantidade,
                CASE WHEN v_venda_faturada THEN 'venda_ja_baixada' ELSE 'nota_fiscal' END,
                NULL, 'baixado',
                coalesce(auth.uid(), v_nota.criado_por)
            );
            v_baixas_servico := v_baixas_servico + 1;
        END IF;
    END LOOP;

    INSERT INTO public.nota_fiscal_eventos (
        empresa_id, nota_fiscal_id, tipo_evento, status_anterior, status_novo, mensagem, detalhes, criado_por
    ) VALUES (
        v_nota.empresa_id, p_nota_id, 'autorizacao', v_status_ant, 'autorizada',
        format('Nota %s #%s autorizada.', upper(v_nota.tipo), coalesce(v_num_final::text, '')),
        jsonb_build_object(
            'bipms_id', p_bipms_id,
            'chave_acesso', p_chave_acesso,
            'baixas_estoque', v_baixas_estoque,
            'baixas_servico', v_baixas_servico
        ),
        auth.uid()
    );

    IF v_baixas_estoque > 0 THEN
        INSERT INTO public.nota_fiscal_eventos (
            empresa_id, nota_fiscal_id, tipo_evento, status_anterior, status_novo, mensagem, criado_por
        ) VALUES (
            v_nota.empresa_id, p_nota_id, 'baixa_estoque', 'autorizada', 'autorizada',
            format('Baixa automática de estoque executada para %s item(ns).', v_baixas_estoque),
            auth.uid()
        );
    END IF;

    IF v_baixas_servico > 0 THEN
        INSERT INTO public.nota_fiscal_eventos (
            empresa_id, nota_fiscal_id, tipo_evento, status_anterior, status_novo, mensagem, criado_por
        ) VALUES (
            v_nota.empresa_id, p_nota_id, 'baixa_servico', 'autorizada', 'autorizada',
            format('Baixa automática de serviço registrada para %s item(ns).', v_baixas_servico),
            auth.uid()
        );
    END IF;

    RETURN jsonb_build_object(
        'sucesso', true,
        'nota_fiscal_id', p_nota_id,
        'status', 'autorizada',
        'baixas_estoque', v_baixas_estoque,
        'baixas_servico', v_baixas_servico
    );
END;
$$;

REVOKE ALL ON FUNCTION public.confirmar_autorizacao_nota(uuid, text, text, integer, integer, text, text, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirmar_autorizacao_nota(uuid, text, text, integer, integer, text, text, text, jsonb) TO authenticated;

-- 14. RPC ATÔMICA: registrar_rejeicao_nota ----------------------------
CREATE OR REPLACE FUNCTION public.registrar_rejeicao_nota(
    p_nota_id uuid,
    p_motivo text,
    p_bipms_id text DEFAULT NULL,
    p_resposta_bipms jsonb DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_nota record;
    v_motivo text;
BEGIN
    SELECT * INTO v_nota FROM public.notas_fiscais WHERE id = p_nota_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Nota fiscal não encontrada.';
    END IF;

    IF auth.uid() IS NOT NULL THEN
        IF NOT public.tem_papel(v_nota.empresa_id, ARRAY['admin', 'financeiro', 'vendedor']) THEN
            RAISE EXCEPTION 'Você não tem permissão para atualizar notas fiscais desta empresa.'
                USING ERRCODE = '42501';
        END IF;
    ELSIF current_user NOT IN ('postgres', 'service_role', 'supabase_admin') THEN
        RAISE EXCEPTION 'Acesso negado.' USING ERRCODE = '42501';
    END IF;

    IF v_nota.status IN ('autorizada', 'cancelada') THEN
        RAISE EXCEPTION 'Nota em status "%" não pode ser marcada como rejeitada.', v_nota.status;
    END IF;

    v_motivo := coalesce(nullif(btrim(p_motivo), ''), 'Rejeição reportada pelo emissor fiscal. Confira os dados e tente de novo.');

    UPDATE public.notas_fiscais
       SET status = 'rejeitada',
           motivo_rejeicao = v_motivo,
           bipms_id = coalesce(nullif(btrim(p_bipms_id), ''), bipms_id),
           resposta_bipms = coalesce(p_resposta_bipms, resposta_bipms),
           updated_at = now()
     WHERE id = p_nota_id;

    INSERT INTO public.nota_fiscal_eventos (
        empresa_id, nota_fiscal_id, tipo_evento, status_anterior, status_novo, mensagem, detalhes, criado_por
    ) VALUES (
        v_nota.empresa_id, p_nota_id, 'rejeicao', v_nota.status, 'rejeitada',
        v_motivo, p_resposta_bipms, auth.uid()
    );

    RETURN jsonb_build_object(
        'sucesso', true,
        'nota_fiscal_id', p_nota_id,
        'status', 'rejeitada',
        'motivo_rejeicao', v_motivo
    );
END;
$$;

REVOKE ALL ON FUNCTION public.registrar_rejeicao_nota(uuid, text, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.registrar_rejeicao_nota(uuid, text, text, jsonb) TO authenticated;

-- 15. RPC ATÔMICA: cancelar_nota_fiscal (estorna baixa de estoque/serviço)
CREATE OR REPLACE FUNCTION public.cancelar_nota_fiscal(
    p_nota_id uuid,
    p_motivo text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_nota record;
    v_baixa record;
    v_motivo text := btrim(coalesce(p_motivo, ''));
    v_estornos_estoque integer := 0;
    v_estornos_servico integer := 0;
BEGIN
    SELECT * INTO v_nota FROM public.notas_fiscais WHERE id = p_nota_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Nota fiscal não encontrada.';
    END IF;

    IF v_nota.status = 'autorizada' THEN
        IF NOT public.tem_papel(v_nota.empresa_id, ARRAY['admin', 'financeiro']) THEN
            RAISE EXCEPTION 'Apenas Administração ou Financeiro podem cancelar uma nota fiscal já autorizada.'
                USING ERRCODE = '42501';
        END IF;
    ELSE
        IF NOT public.tem_papel(v_nota.empresa_id, ARRAY['admin', 'financeiro', 'vendedor']) THEN
            RAISE EXCEPTION 'Você não tem permissão para cancelar notas fiscais desta empresa.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    IF v_nota.status = 'cancelada' THEN
        RAISE EXCEPTION 'Esta nota fiscal já está cancelada.';
    END IF;

    IF v_motivo = '' THEN
        RAISE EXCEPTION 'Informe o motivo do cancelamento antes de continuar.';
    END IF;

    IF v_nota.status = 'autorizada' THEN
        FOR v_baixa IN (
            SELECT b.*
            FROM public.nota_fiscal_baixas b
            WHERE b.nota_fiscal_id = p_nota_id
              AND b.empresa_id = v_nota.empresa_id
              AND b.status = 'baixado'
            FOR UPDATE
        ) LOOP
            IF v_baixa.tipo_baixa = 'estoque' AND v_baixa.origem_baixa = 'nota_fiscal' THEN
                INSERT INTO public.estoque_movimentos (
                    empresa_id, produto_id, tipo, quantidade, custo_unitario,
                    origem, origem_id, motivo, criado_por
                ) VALUES (
                    v_nota.empresa_id, v_baixa.produto_id, 'entrada', v_baixa.quantidade, 0.00,
                    'cancelamento', p_nota_id,
                    'Estorno cancelamento NF #' || coalesce(v_nota.numero::text, p_nota_id::text) || ': ' || v_motivo,
                    coalesce(auth.uid(), v_nota.criado_por)
                );
                v_estornos_estoque := v_estornos_estoque + 1;
            ELSIF v_baixa.tipo_baixa = 'servico' THEN
                v_estornos_servico := v_estornos_servico + 1;
            END IF;

            UPDATE public.nota_fiscal_baixas
               SET status = 'estornado',
                   estornado_em = now()
             WHERE id = v_baixa.id;
        END LOOP;

        IF (v_estornos_estoque + v_estornos_servico) > 0 THEN
            INSERT INTO public.nota_fiscal_eventos (
                empresa_id, nota_fiscal_id, tipo_evento, status_anterior, status_novo, mensagem, criado_por
            ) VALUES (
                v_nota.empresa_id, p_nota_id, 'estorno_baixa', 'autorizada', 'cancelada',
                format('Estorno automático concluído (%s estoque, %s serviço).', v_estornos_estoque, v_estornos_servico),
                auth.uid()
            );
        END IF;
    END IF;

    UPDATE public.notas_fiscais
       SET status = 'cancelada',
           motivo_cancelamento = v_motivo,
           cancelada_em = now(),
           updated_at = now()
     WHERE id = p_nota_id;

    INSERT INTO public.nota_fiscal_eventos (
        empresa_id, nota_fiscal_id, tipo_evento, status_anterior, status_novo, mensagem, criado_por
    ) VALUES (
        v_nota.empresa_id, p_nota_id, 'cancelamento', v_nota.status, 'cancelada',
        'Nota cancelada: ' || v_motivo,
        auth.uid()
    );

    RETURN jsonb_build_object(
        'sucesso', true,
        'nota_fiscal_id', p_nota_id,
        'status', 'cancelada',
        'estornos_estoque', v_estornos_estoque,
        'estornos_servico', v_estornos_servico
    );
END;
$$;

REVOKE ALL ON FUNCTION public.cancelar_nota_fiscal(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancelar_nota_fiscal(uuid, text) TO authenticated;
