-- Testes P3 (erp-testes + erp-transacoes + AGENTS.md OpenRouter):
-- 1. Rateio exato de centavos em criar_titulo_parcelado (R$ 100,00 / 3 = 33,34 + 33,33 + 33,33)
-- 2. Baixa parcial + total + conciliação de extrato + estorno atômico (reabre parcela, título e extrato)
-- 3. Integração automática com faturar_venda / receber_compra / cancelar_venda -> parcelas sincronizadas
-- 4. Fluxo de caixa (vw_fluxo_caixa: hoje + 30/60/90 dias 100% reais) e DRE mensal (vw_dre_mensal)
-- 5. Governança OpenRouter (AGENTS.md): verificar_orcamento_ia, registrar_consumo_ia, correlação
--    financeira DRE `despesas_ia` por empresa_id + centro_custo_id, bloqueio amigável ao atingir
--    teto do plano / centro de custo / limite OpenRouter sem afetar o fluxo financeiro principal
-- 6. Isolamento cross-empresa e matriz de papéis (admin, financeiro, vendedor, comprador, estoquista, anon)
-- 7. Auditoria de catálogo (erp-revisao): RLS, security_invoker, search_path, grants read-only nas views
\set ON_ERROR_STOP on
begin;

insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000003a1', 'adminA@p3.test', '{"nome":"Admin A"}'),
 ('00000000-0000-0000-0000-0000000003a2', 'finA@p3.test',   '{"nome":"Fin A"}'),
 ('00000000-0000-0000-0000-0000000003a3', 'vendA@p3.test',  '{"nome":"Vend A"}'),
 ('00000000-0000-0000-0000-0000000003a4', 'estoqA@p3.test', '{"nome":"Estoq A"}'),
 ('00000000-0000-0000-0000-0000000003a5', 'compA@p3.test',  '{"nome":"Comp A"}'),
 ('00000000-0000-0000-0000-0000000003b1', 'finB@p3.test',   '{"nome":"Fin B"}');

insert into public.empresas(id, nome, cnpj) values
 ('33333333-aaaa-0000-0000-000000000000', 'Indústria A', '33111111000111'),
 ('33333333-bbbb-0000-0000-000000000000', 'Comércio B',  '33222222000122');

insert into public.membros(empresa_id, user_id, papel) values
 ('33333333-aaaa-0000-0000-000000000000', '00000000-0000-0000-0000-0000000003a1', 'admin'),
 ('33333333-aaaa-0000-0000-000000000000', '00000000-0000-0000-0000-0000000003a2', 'financeiro'),
 ('33333333-aaaa-0000-0000-000000000000', '00000000-0000-0000-0000-0000000003a3', 'vendedor'),
 ('33333333-aaaa-0000-0000-000000000000', '00000000-0000-0000-0000-0000000003a4', 'estoquista'),
 ('33333333-aaaa-0000-0000-000000000000', '00000000-0000-0000-0000-0000000003a5', 'comprador'),
 ('33333333-bbbb-0000-0000-000000000000', '00000000-0000-0000-0000-0000000003b1', 'financeiro');

-- Assinatura Empresa A: plano 'essencial' (limite_ia_centavos = 500 = R$ 5,00)
-- Assinatura Empresa B: plano 'gratis' (limite_ia_centavos = 0)
insert into public.assinaturas(empresa_id, plano_id, status) values
 ('33333333-aaaa-0000-0000-000000000000', 'essencial', 'ativa'),
 ('33333333-bbbb-0000-0000-000000000000', 'gratis',    'trial');

insert into public.clientes(id, empresa_id, nome, documento) values
 ('ca333333-0000-0000-0000-000000000001', '33333333-aaaa-0000-0000-000000000000', 'Cliente A', '12345678901'),
 ('cb333333-0000-0000-0000-000000000001', '33333333-bbbb-0000-0000-000000000000', 'Cliente B', '98765432100');

insert into public.fornecedores(id, empresa_id, nome, documento) values
 ('fa333333-0000-0000-0000-000000000001', '33333333-aaaa-0000-0000-000000000000', 'Fornecedor A', '11222333000144');

insert into public.produtos(id, empresa_id, sku, nome, tipo, preco_venda) values
 ('ea333333-0000-0000-0000-000000000001', '33333333-aaaa-0000-0000-000000000000', 'PROD-1', 'Peça Industrial', 'produto', 300.00);

-- =====================================================================
-- 1. FINANCEIRO EMPRESA A: estrutura contábil, parcelamento, baixa, conciliação e estorno
-- =====================================================================
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003a2', true);

insert into public.categorias_financeiras(id, empresa_id, codigo, nome, tipo, grupo_dre) values
 ('cf333333-0000-0000-0000-000000000001', '33333333-aaaa-0000-0000-000000000000', '1.01', 'Receita de Vendas', 'receita', 'receita_bruta'),
 ('cf333333-0000-0000-0000-000000000002', '33333333-aaaa-0000-0000-000000000000', '2.01', 'DAS Simples Nacional', 'despesa', 'deducoes_impostos_das'),
 ('cf333333-0000-0000-0000-000000000003', '33333333-aaaa-0000-0000-000000000000', '3.01', 'Aluguel Galpão', 'despesa', 'despesas_operacionais');

insert into public.centros_custo(id, empresa_id, codigo, nome, departamento, orcamento_ia_centavos) values
 ('cc333333-0000-0000-0000-000000000001', '33333333-aaaa-0000-0000-000000000000', 'CC-FIN', 'Financeiro', 'Financeiro', 350);

insert into public.contas_bancarias(id, empresa_id, nome, banco, tipo, saldo_inicial, data_saldo_inicial) values
 ('cb000000-aaaa-0000-0000-000000000001', '33333333-aaaa-0000-0000-000000000000', 'Conta Principal', 'Banco Inter', 'corrente', 1000.00, (now() at time zone 'America/Sao_Paulo')::date - 5);

-- 1.1 Rateio exato de centavos: R$ 100,00 em 3 parcelas (10, 40, 70 dias) => 33,34 + 33,33 + 33,33
do $$
declare
  v_res json;
  v_tid uuid;
  v_p1 uuid;
  v_b1 uuid;
  v_ext uuid;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  v_res := public.criar_titulo_parcelado(
    p_empresa_id          => '33333333-aaaa-0000-0000-000000000000',
    p_tipo                => 'receber',
    p_descricao           => 'Contrato Manutenção',
    p_valor_total         => 100.00,
    p_num_parcelas        => 3,
    p_primeiro_vencimento => v_hoje + 10,
    p_intervalo_dias      => 30,
    p_categoria_id        => 'cf333333-0000-0000-0000-000000000001',
    p_centro_custo_id     => 'cc333333-0000-0000-0000-000000000001',
    p_conta_bancaria_id   => 'cb000000-aaaa-0000-0000-000000000001',
    p_cliente_id          => 'ca333333-0000-0000-0000-000000000001',
    p_competencia         => date_trunc('month', v_hoje)::date,
    p_forma_pagamento     => 'pix'
  );
  v_tid := (v_res->>'titulo_id')::uuid;

  if (select count(*) from public.parcelas where titulo_id = v_tid) <> 3 then
    raise exception 'Esperava 3 parcelas';
  end if;
  if (select sum(valor) from public.parcelas where titulo_id = v_tid) <> 100.00 then
    raise exception 'Rateio de centavos incorreto';
  end if;
  if (select valor from public.parcelas where titulo_id = v_tid and numero = 1) <> 33.34 then
    raise exception 'Primeira parcela deveria absorver o centavo: 33.34';
  end if;

  -- 1.2 Baixa parcial (R$ 10,00) seguida de quitação do restante (R$ 23,34) na parcela 1
  select id into v_p1 from public.parcelas where titulo_id = v_tid and numero = 1;
  v_res := public.baixar_parcela(v_p1, 'cb000000-aaaa-0000-0000-000000000001', 10.00, v_hoje, 'pix');
  if (select status from public.parcelas where id = v_p1) <> 'parcial' then
    raise exception 'Parcela deveria estar parcial';
  end if;
  if (select saldo_aberto from public.parcelas where id = v_p1) <> 23.34 then
    raise exception 'Saldo aberto após baixa parcial incorreto';
  end if;

  -- Tentativa de baixar acima do saldo aberto deve falhar atomicamente
  begin
    perform public.baixar_parcela(v_p1, 'cb000000-aaaa-0000-0000-000000000001', 25.00, v_hoje, 'pix');
    raise exception 'FALHA: permitiu baixar acima do saldo';
  exception when others then
    if sqlerrm like 'FALHA:%' then raise; end if;
  end;

  v_res := public.baixar_parcela(v_p1, 'cb000000-aaaa-0000-0000-000000000001', null, v_hoje, 'pix');
  v_b1 := (v_res->>'baixa_id')::uuid;
  if (select status from public.parcelas where id = v_p1) <> 'paga' then
    raise exception 'Parcela 1 deveria estar paga';
  end if;

  -- 1.3 Conciliação bancária e estorno atômico
  insert into public.extratos_bancarios(empresa_id, conta_bancaria_id, data_movimento, descricao, tipo, valor, codigo_externo)
  values ('33333333-aaaa-0000-0000-000000000000', 'cb000000-aaaa-0000-0000-000000000001', v_hoje, 'PIX RECEBIDO', 'credito', 23.34, 'OFX-001')
  returning id into v_ext;

  perform public.conciliar_extrato(v_ext, v_b1);
  if (select status_conciliacao from public.extratos_bancarios where id = v_ext) <> 'conciliado' then
    raise exception 'Extrato deveria estar conciliado';
  end if;

  -- Estorna a baixa de 23.34 -> parcela volta a 'parcial' (10.00) e extrato volta a 'pendente'
  perform public.estornar_baixa(v_b1, 'Lançamento duplicado');
  if (select status from public.parcelas where id = v_p1) <> 'parcial' then
    raise exception 'Após estorno, parcela deveria voltar a parcial';
  end if;
  if (select status_conciliacao from public.extratos_bancarios where id = v_ext) <> 'pendente' then
    raise exception 'Após estorno, extrato deveria voltar a pendente';
  end if;

  -- Re-quita parcela 1 (23.34) para validar fluxo de caixa realizado hoje (+33.34)
  perform public.baixar_parcela(v_p1, 'cb000000-aaaa-0000-0000-000000000001', 23.34, v_hoje, 'pix');
end $$;

-- Lança despesa DAS (R$ 15,00 em +15d) e Aluguel (R$ 40,00 em +45d) e testa baixar_titulo + estornar_titulo
do $$
declare
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_das_id uuid;
begin
  v_das_id := (public.criar_titulo_parcelado(
    p_empresa_id          => '33333333-aaaa-0000-0000-000000000000',
    p_tipo                => 'pagar',
    p_descricao           => 'DAS Mensal',
    p_valor_total         => 15.00,
    p_num_parcelas        => 1,
    p_primeiro_vencimento => v_hoje + 15,
    p_categoria_id        => 'cf333333-0000-0000-0000-000000000002'
  )->>'titulo_id')::uuid;

  perform public.baixar_titulo(v_das_id, 'cb000000-aaaa-0000-0000-000000000001', v_hoje, 'boleto');
  if (select status from public.titulos where id = v_das_id) <> 'pago' then
    raise exception 'baixar_titulo não quitou título';
  end if;

  -- Título pago não pode ser cancelado direto (RLS USING status='aberto' ignora linha + trigger bloqueia)
  update public.titulos set status = 'cancelado' where id = v_das_id;
  if (select status from public.titulos where id = v_das_id) <> 'pago' then
    raise exception 'FALHA: cancelou título pago sem estorno';
  end if;

  perform public.estornar_titulo(v_das_id, 'Reagendamento');
  if (select status from public.titulos where id = v_das_id) <> 'aberto' then
    raise exception 'estornar_titulo não reabriu título';
  end if;

  perform public.criar_titulo_parcelado(
    p_empresa_id          => '33333333-aaaa-0000-0000-000000000000',
    p_tipo                => 'pagar',
    p_descricao           => 'Aluguel Galpão',
    p_valor_total         => 40.00,
    p_num_parcelas        => 1,
    p_primeiro_vencimento => v_hoje + 45,
    p_categoria_id        => 'cf333333-0000-0000-0000-000000000003'
  );
end $$;

-- =====================================================================
-- 2. INTEGRAÇÃO COM COMPRAS/VENDAS LEGADAS (F3/F4 -> parcelas sincronizadas)
-- =====================================================================
-- Comprador A recebe compra de 2 unidades a R$ 80,00 (total 160,00 em +20d)
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003a5', true);
do $$
declare
  v_cid uuid;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  insert into public.compras(empresa_id, numero, fornecedor_id, status)
  values ('33333333-aaaa-0000-0000-000000000000', 0, 'fa333333-0000-0000-0000-000000000001', 'pedida')
  returning id into v_cid;

  insert into public.compra_itens(empresa_id, compra_id, produto_id, quantidade, custo_unitario)
  values ('33333333-aaaa-0000-0000-000000000000', v_cid, 'ea333333-0000-0000-0000-000000000001', 2, 80.00);

  perform public.receber_compra(v_cid, array[v_hoje + 20]);

  -- Comprador vê parcelas a pagar, mas não vê parcelas a receber
  if (select count(*) from public.parcelas where compra_id = v_cid and valor = 160.00) <> 1 then
    raise exception 'receber_compra não gerou parcela vinculada via compra_id';
  end if;
  if (select count(*) from public.parcelas where tipo = 'receber') <> 0 then
    raise exception 'Comprador não deve ver parcelas a receber';
  end if;
end $$;

-- Vendedor A fatura venda de 1 unidade a R$ 300,00 em 2x (+30d, +60d)
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003a3', true);
do $$
declare
  v_vid uuid;
begin
  insert into public.vendas(empresa_id, numero, cliente_id, vendedor_id, status, parcelas, forma_pagamento)
  values ('33333333-aaaa-0000-0000-000000000000', 0, 'ca333333-0000-0000-0000-000000000001', auth.uid(), 'pedido', 2, 'boleto')
  returning id into v_vid;

  insert into public.venda_itens(empresa_id, venda_id, produto_id, quantidade, preco_unitario)
  values ('33333333-aaaa-0000-0000-000000000000', v_vid, 'ea333333-0000-0000-0000-000000000001', 1, 300.00);

  perform public.faturar_venda(v_vid);

  -- Vendedor vê apenas parcelas a receber
  if (select count(*) from public.parcelas where venda_id = v_vid and valor = 150.00) <> 2 then
    raise exception 'faturar_venda não sincronizou as 2 parcelas com venda_id';
  end if;
  if (select count(*) from public.parcelas where tipo = 'pagar') <> 0 then
    raise exception 'Vendedor não deve ver parcelas a pagar';
  end if;
  -- Vendedor não pode chamar baixar_parcela nem ler vw_fluxo_caixa
  if (select count(*) from public.vw_fluxo_caixa) <> 0 then
    raise exception 'Vendedor não deve ver vw_fluxo_caixa';
  end if;
end $$;

-- =====================================================================
-- 3. GOVERNANÇA OPENROUTER (AGENTS.md) + FLUXO DE CAIXA 30/60/90d + DRE
-- =====================================================================
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003a2', true);

do $$
declare
  v_orc json;
  v_r1 json;
  v_r2 json;
  v_r3 json;
  v_r4 json;
  v_fc record;
  v_dre record;
begin
  -- Plano Essencial = 500 centavos; Centro de Custo CC-FIN = 350 centavos
  v_orc := public.verificar_orcamento_ia('33333333-aaaa-0000-0000-000000000000', 'cc333333-0000-0000-0000-000000000001', 200);
  if not (v_orc->>'permitido')::boolean or (v_orc->>'limite_centavos')::int <> 500 then
    raise exception 'verificar_orcamento_ia inicial inesperado: %', v_orc;
  end if;

  -- Chamada 1: 200 centavos (R$ 2,00) no CC-FIN -> sucesso + gera título DRE `despesas_ia`
  v_r1 := public.registrar_consumo_ia(
    p_empresa_id       => '33333333-aaaa-0000-0000-000000000000',
    p_operacao         => 'projecao_caixa_90d',
    p_modelo           => 'anthropic/claude-3.5-haiku',
    p_prompt_tokens    => 1200,
    p_completion_tokens=> 450,
    p_custo_usd        => 0.350000,
    p_custo_centavos   => 200,
    p_centro_custo_id  => 'cc333333-0000-0000-0000-000000000001',
    p_openrouter_usage => 12.50,
    p_openrouter_limit => 50.00,
    p_is_free_tier     => false
  );
  if not (v_r1->>'sucesso')::boolean or (v_r1->>'titulo_id') is null then
    raise exception 'registrar_consumo_ia 1 falhou: %', v_r1;
  end if;

  -- Chamada 2: +100 centavos no mesmo CC-FIN -> acumula no mesmo título mensal (total R$ 3,00)
  v_r2 := public.registrar_consumo_ia(
    p_empresa_id       => '33333333-aaaa-0000-0000-000000000000',
    p_operacao         => 'risco_inadimplencia',
    p_modelo           => 'openai/gpt-4o-mini',
    p_prompt_tokens    => 800,
    p_completion_tokens=> 300,
    p_custo_usd        => 0.180000,
    p_custo_centavos   => 100,
    p_centro_custo_id  => 'cc333333-0000-0000-0000-000000000001',
    p_openrouter_usage => 12.68,
    p_openrouter_limit => 50.00,
    p_is_free_tier     => false
  );
  if (v_r2->>'titulo_id') <> (v_r1->>'titulo_id') then
    raise exception 'Consumo IA do mesmo mês/centro deveria acumular no mesmo título';
  end if;
  if (select valor from public.titulos where id = (v_r1->>'titulo_id')::uuid) <> 3.00 then
    raise exception 'Título acumulado de IA deveria valer R$ 3,00';
  end if;

  -- Chamada 3: tenta +100 centavos no CC-FIN (300 + 100 > teto de 350 do CC-FIN)
  -- Deve registrar falha amigável (`bloqueado_orcamento`) SEM dar rollback na transação financeira!
  v_r3 := public.registrar_consumo_ia(
    p_empresa_id       => '33333333-aaaa-0000-0000-000000000000',
    p_operacao         => 'alerta_vencimento',
    p_modelo           => 'openai/gpt-4o-mini',
    p_prompt_tokens    => 500,
    p_completion_tokens=> 200,
    p_custo_usd        => 0.18,
    p_custo_centavos   => 100,
    p_centro_custo_id  => 'cc333333-0000-0000-0000-000000000001'
  );
  if (v_r3->>'sucesso')::boolean or (v_r3->>'status') <> 'bloqueado_orcamento' or (v_r3->>'erro_amigavel') is null then
    raise exception 'Deveria bloquear amigavelmente pelo teto do centro de custo: %', v_r3;
  end if;

  -- Chamada 4: saldo OpenRouter esgotado (usage >= limit no endpoint /api/v1/auth/key)
  v_r4 := public.registrar_consumo_ia(
    p_empresa_id       => '33333333-aaaa-0000-0000-000000000000',
    p_operacao         => 'projecao_caixa_90d',
    p_modelo           => 'openai/gpt-4o-mini',
    p_custo_centavos   => 50,
    p_openrouter_usage => 50.00,
    p_openrouter_limit => 50.00
  );
  if (v_r4->>'sucesso')::boolean or (v_r4->>'status') <> 'bloqueado_orcamento' then
    raise exception 'Deveria bloquear amigavelmente quando OpenRouter usage >= limit: %', v_r4;
  end if;

  -- Verificação de vw_fluxo_caixa (100% dados reais):
  -- Caixa hoje = 1000.00 (saldo inicial) + 33.34 (parcela 1 recebida hoje) = 1033.34
  -- Entradas até +30d: venda parcela 1 (150.00 em +30d) = 150.00
  -- Entradas até +60d: 150.00 (+30d) + 33.33 (+40d) + 150.00 (+60d) = 333.33
  -- Entradas até +90d: 333.33 + 33.33 (+70d) = 366.66
  select * into v_fc from public.vw_fluxo_caixa;
  if v_fc.caixa_hoje <> 1033.34 then
    raise exception 'caixa_hoje incorreto: %', v_fc.caixa_hoje;
  end if;
  if v_fc.entradas_30d <> 150.00 or v_fc.entradas_60d <> 333.33 or v_fc.entradas_90d <> 366.66 then
    raise exception 'entradas 30/60/90 incorretas: 30=% 60=% 90=%', v_fc.entradas_30d, v_fc.entradas_60d, v_fc.entradas_90d;
  end if;

  -- Verificação de vw_dre_mensal no mês corrente: despesas_ia deve refletir R$ 3,00
  select * into v_dre
    from public.vw_dre_mensal
   where competencia_mes = date_trunc('month', (now() at time zone 'America/Sao_Paulo')::date)::date;
  if v_dre.despesas_ia <> 3.00 then
    raise exception 'DRE despesas_ia deveria ser 3.00, veio %', v_dre.despesas_ia;
  end if;
  if v_dre.deducoes_impostos_das <> 15.00 or v_dre.despesas_operacionais < 40.00 then
    raise exception 'DRE deduções/despesas incorretas: %', v_dre;
  end if;
end $$;

-- =====================================================================
-- 4. ISOLAMENTO CROSS-EMPRESA (Empresa B não vê nada de A; plano grátis bloqueia IA)
-- =====================================================================
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003b1', true);
do $$
declare
  v_orc_b json;
begin
  if (select count(*) from public.parcelas) <> 0
     or (select count(*) from public.baixas_parcelas) <> 0
     or (select count(*) from public.contas_bancarias) <> 0
     or (select count(*) from public.extratos_bancarios) <> 0
     or (select count(*) from public.custos_ia) <> 0
     or (select count(*) from public.vw_dre_mensal) <> 0 then
    raise exception 'Vazamento cross-empresa para Empresa B!';
  end if;

  -- Fluxo de caixa de B sem lançamentos retorna zeros reais (nunca dados de A)
  if (select caixa_hoje + entradas_90d + saidas_90d from public.vw_fluxo_caixa) <> 0.00 then
    raise exception 'vw_fluxo_caixa de B deveria estar zerado';
  end if;

  -- Não pode operar RPCs passando IDs da Empresa A
  begin
    perform public.criar_titulo_parcelado('33333333-aaaa-0000-0000-000000000000', 'pagar', 'Invasão', 10.00, 1);
    raise exception 'FALHA: finB criou título na Empresa A';
  exception when others then
    if sqlerrm like 'FALHA:%' then raise; end if;
  end;

  -- Plano grátis (limite_ia_centavos = 0) retorna permitido = false com mensagem amigável
  v_orc_b := public.verificar_orcamento_ia('33333333-bbbb-0000-0000-000000000000', null, 1);
  if (v_orc_b->>'permitido')::boolean then
    raise exception 'Plano grátis com limite 0 não deveria permitir consumo pago de IA';
  end if;
end $$;

-- Estoquista A não acessa contas bancárias, baixas, custos_ia, DRE nem fluxo de caixa
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000003a4', true);
do $$ begin
  if (select count(*) from public.contas_bancarias)
   + (select count(*) from public.parcelas)
   + (select count(*) from public.baixas_parcelas)
   + (select count(*) from public.custos_ia)
   + (select count(*) from public.vw_fluxo_caixa)
   + (select count(*) from public.vw_dre_mensal) <> 0 then
    raise exception 'Estoquista não deve ler dados financeiros sensíveis';
  end if;
end $$;

-- Anon bloqueado em todas as novas tabelas, views e RPCs
reset role;
set local role anon;
do $$ begin
  begin perform 1 from public.parcelas;          raise exception 'FALHA: anon parcelas';   exception when insufficient_privilege then null; end;
  begin perform 1 from public.custos_ia;         raise exception 'FALHA: anon custos_ia';  exception when insufficient_privilege then null; end;
  begin perform 1 from public.vw_fluxo_caixa;    raise exception 'FALHA: anon fluxo';      exception when insufficient_privilege then null; end;
  begin perform 1 from public.vw_dre_mensal;     raise exception 'FALHA: anon dre';        exception when insufficient_privilege then null; end;
  begin perform public.verificar_orcamento_ia(null, null, 1); raise exception 'FALHA: anon rpc ia'; exception when insufficient_privilege then null; end;
end $$;

-- Auditoria de catálogo (erp-revisao)
reset role;
do $$ begin
  -- 1. Zero tabelas em public sem RLS habilitado
  if exists (
    select 1 from pg_tables where schemaname = 'public' and not rowsecurity
  ) then
    raise exception 'Tabela em public sem RLS habilitado!';
  end if;

  -- 2. Zero funções SECURITY DEFINER sem search_path fixo
  if exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.prosecdef and p.proconfig is null
  ) then
    raise exception 'Função SECURITY DEFINER sem search_path!';
  end if;

  -- 3. Views financeiras com security_invoker=true e apenas SELECT para authenticated
  if exists (
    select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relname in ('vw_fluxo_caixa', 'vw_dre_mensal')
       and (c.reloptions is null or not ('security_invoker=true' = any(c.reloptions)))
  ) then
    raise exception 'View financeira sem security_invoker=true!';
  end if;

  if exists (
    select 1 from information_schema.role_table_grants
     where table_schema = 'public'
       and table_name in ('vw_fluxo_caixa', 'vw_dre_mensal')
       and (grantee = 'anon' or (grantee = 'authenticated' and privilege_type <> 'SELECT'))
  ) then
    raise exception 'Grants indevidos em vw_fluxo_caixa / vw_dre_mensal!';
  end if;

  -- 4. Auditoria populada para custos_ia, baixas_parcelas e parcelas
  if (select count(*) from public.auditoria where tabela = 'custos_ia') < 4 then
    raise exception 'Auditoria não registrou chamadas de custos_ia';
  end if;
  if (select count(*) from public.auditoria where tabela = 'baixas_parcelas') < 3 then
    raise exception 'Auditoria não registrou baixas_parcelas';
  end if;
end $$;

select 'P3 OK' as resultado;
rollback;
