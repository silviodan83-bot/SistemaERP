-- ==============================================================================
-- Migração F9: Cobrança Automática
-- Arquivo: supabase/migrations/20261127_f9_cobranca.sql
-- Aditiva e 100% idempotente (pode ser executada múltiplas vezes sem erro)
-- ==============================================================================

-- 1) Adiciona a coluna endereco na tabela empresas (se não existir) e preenche endereço fictício
ALTER TABLE public.empresas 
ADD COLUMN IF NOT EXISTS endereco text;

UPDATE public.empresas
SET endereco = 'Rua das Flores, 123, Centro - São Paulo/SP'
WHERE endereco IS NULL OR trim(endereco) = '';

-- 2) Cria a tabela cobranca_envios para controle e idempotência dos disparos
CREATE TABLE IF NOT EXISTS public.cobranca_envios (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    empresa_id uuid NOT NULL REFERENCES public.empresas(id) ON DELETE CASCADE,
    titulo_id uuid NOT NULL REFERENCES public.titulos(id) ON DELETE CASCADE,
    etapa text NOT NULL CHECK (etapa IN ('lembrete', 'vence_hoje', 'atrasado')),
    enviado_em timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT cobranca_envios_titulo_etapa_key UNIQUE (titulo_id, etapa)
);

-- Ativa Row Level Security (RLS) na tabela cobranca_envios
ALTER TABLE public.cobranca_envios ENABLE ROW LEVEL SECURITY;

-- Garante que ninguém grava pela API (apenas Service Role / Secret Key pode inserir envios)
REVOKE ALL ON TABLE public.cobranca_envios FROM anon, authenticated;
GRANT SELECT ON TABLE public.cobranca_envios TO authenticated;

-- Política de RLS: dono, gerente e financeiro podem ler os registros da própria empresa
DROP POLICY IF EXISTS cobranca_envios_select_policy ON public.cobranca_envios;

CREATE POLICY cobranca_envios_select_policy ON public.cobranca_envios
FOR SELECT TO authenticated
USING (public.tem_papel(empresa_id, ARRAY['dono', 'gerente', 'financeiro']));

-- 3) Cria ou substitui a view cobranca_do_dia com security_invoker = true no fuso America/Sao_Paulo
CREATE OR REPLACE VIEW public.cobranca_do_dia 
WITH (security_invoker = true) 
AS
SELECT 
    t.id AS titulo_id,
    t.empresa_id,
    c.nome AS cliente,
    c.email,
    t.descricao,
    t.parcela,
    t.valor,
    t.vencimento,
    (t.vencimento - (now() AT TIME ZONE 'America/Sao_Paulo')::date) AS dias,
    CASE (t.vencimento - (now() AT TIME ZONE 'America/Sao_Paulo')::date)
        WHEN 3 THEN 'lembrete'
        WHEN 0 THEN 'vence_hoje'
        WHEN -3 THEN 'atrasado'
    END AS etapa,
    CASE (t.vencimento - (now() AT TIME ZONE 'America/Sao_Paulo')::date)
        WHEN 3 THEN 'Sua parcela vence em 3 dias'
        WHEN 0 THEN 'Sua parcela vence hoje'
        WHEN -3 THEN 'Parcela em aberto'
    END AS assunto,
    e.nome AS loja,
    e.cnpj AS loja_cnpj,
    e.endereco AS loja_endereco
FROM public.titulos t
JOIN public.clientes c ON c.id = t.cliente_id
JOIN public.empresas e ON e.id = t.empresa_id
WHERE t.tipo = 'receber'
  AND t.status = 'aberto'
  AND c.email IS NOT NULL 
  AND trim(c.email) <> ''
  AND c.email ~* '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$'
  AND (t.vencimento - (now() AT TIME ZONE 'America/Sao_Paulo')::date) IN (3, 0, -3)
  AND NOT EXISTS (
      SELECT 1 
      FROM public.cobranca_envios ce 
      WHERE ce.titulo_id = t.id 
        AND ce.etapa = (
            CASE (t.vencimento - (now() AT TIME ZONE 'America/Sao_Paulo')::date)
                WHEN 3 THEN 'lembrete'
                WHEN 0 THEN 'vence_hoje'
                WHEN -3 THEN 'atrasado'
            END
        )
  );

-- Revoga acesso à view de anon e authenticated para leitura restrita à Secret Key do n8n
REVOKE ALL ON public.cobranca_do_dia FROM anon, authenticated;
