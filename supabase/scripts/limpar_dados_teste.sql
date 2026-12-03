-- ==============================================================================
-- Script: Limpar Dados Fictícios / de Teste no Supabase (Preserva a Estrutura)
-- Arquivo: supabase/scripts/limpar_dados_teste.sql
-- Execute no SQL Editor do Supabase para zerar os dados de teste antes de
-- cadastrar os dados reais da sua empresa.
-- ==============================================================================

BEGIN;

-- 1. Limpa envios da régua F9 vinculados a títulos de teste
DELETE FROM public.cobranca_envios
WHERE titulo_id IN (
    SELECT id FROM public.titulos WHERE descricao LIKE 'Teste régua%'
);

-- 2. Limpa títulos fictícios de teste
DELETE FROM public.titulos
WHERE descricao LIKE 'Teste régua%';

-- 3. Limpa clientes fictícios da aula (somente se não tiverem vendas vinculadas)
DELETE FROM public.clientes
WHERE nome IN ('Ana Teste', 'Beto Sem Email');

-- 4. Opcional: se quiser zerar TODAS as tabelas operacionais do zero,
--    descomente a linha abaixo (CUIDADO: apaga todos os registros!):
-- TRUNCATE TABLE public.cobranca_envios, public.titulos, public.venda_itens, public.vendas, public.compra_itens, public.compras, public.estoque_movimentos, public.produtos, public.categorias, public.clientes, public.fornecedores RESTART IDENTITY CASCADE;

COMMIT;
