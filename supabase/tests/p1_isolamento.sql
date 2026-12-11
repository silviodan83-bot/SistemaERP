-- Testes P1 (erp-testes): isolamento cross-empresa, matriz por papel
-- (admin, financeiro, vendedor, estoquista, comprador, sem-empresa, anon),
-- auditoria, planos/assinaturas, onboarding atômico e equivalência com F1–F7.
-- Cada assert faz RAISE EXCEPTION em falha; ao final imprime 'P1 OK' e faz ROLLBACK.
\set ON_ERROR_STOP on
begin;

-- Contas por papel (Empresa A: 5 papéis do contrato; Empresa B: dono legado; sem empresa)
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000000a1', 'adminA@simples.test',      '{"nome":"Admin A"}'),
 ('00000000-0000-0000-0000-0000000000a2', 'finA@simples.test',        '{"nome":"Financeiro A"}'),
 ('00000000-0000-0000-0000-0000000000a3', 'vendA@simples.test',       '{"nome":"Vendedor A"}'),
 ('00000000-0000-0000-0000-0000000000a4', 'estoqA@simples.test',      '{"nome":"Estoquista A"}'),
 ('00000000-0000-0000-0000-0000000000a5', 'compA@simples.test',       '{"nome":"Comprador A"}'),
 ('00000000-0000-0000-0000-0000000000b1', 'donoB@simples.test',       '{"nome":"Dono B"}'),
 ('00000000-0000-0000-0000-0000000000d0', 'semEmpresa@simples.test',  '{"nome":"Avulso"}');

insert into public.empresas(id, nome, cnpj) values
 ('aaaaaaaa-0000-0000-0000-000000000000', 'Empresa A', '11111111000111'),
 ('bbbbbbbb-0000-0000-0000-000000000000', 'Empresa B', '22222222000122');

insert into public.membros(empresa_id, user_id, papel) values
 ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a1', 'admin'),
 ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a2', 'financeiro'),
 ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a3', 'vendedor'),
 ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a4', 'estoquista'),
 ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a5', 'comprador'),
 ('bbbbbbbb-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000b1', 'dono');

-- Dados multi-tenant em F1–F4
insert into public.clientes(id, empresa_id, nome, documento, email) values
 ('ca000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000000', 'Cliente A', '123', 'cliA@x.com'),
 ('cb000000-0000-0000-0000-000000000001', 'bbbbbbbb-0000-0000-0000-000000000000', 'Cliente B', '456', 'cliB@x.com');

insert into public.fornecedores(id, empresa_id, nome, documento) values
 ('fa000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000000', 'Forn A', '789'),
 ('fb000000-0000-0000-0000-000000000001', 'bbbbbbbb-0000-0000-0000-000000000000', 'Forn B', '987');

insert into public.produtos(id, empresa_id, sku, nome, tipo, preco_venda) values
 ('ea000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000000', 'SKU-A1', 'Prod A', 'produto', 100.00),
 ('eb000000-0000-0000-0000-000000000001', 'bbbbbbbb-0000-0000-0000-000000000000', 'SKU-B1', 'Prod B', 'produto', 200.00);

insert into public.titulos(empresa_id, tipo, origem, descricao, valor, vencimento) values
 ('aaaaaaaa-0000-0000-0000-000000000000', 'receber', 'avulso', 'Rec A', 50, current_date),
 ('aaaaaaaa-0000-0000-0000-000000000000', 'pagar',   'avulso', 'Pag A', 30, current_date),
 ('bbbbbbbb-0000-0000-0000-000000000000', 'receber', 'avulso', 'Rec B', 90, current_date);

insert into public.assinaturas(empresa_id, plano_id) values
 ('aaaaaaaa-0000-0000-0000-000000000000', 'essencial'),
 ('bbbbbbbb-0000-0000-0000-000000000000', 'pro');

do $$ begin
  if (select count(*) from public.perfis) <> 7 then raise exception 'trg_criar_perfil falhou'; end if;
  if (select count(*) from public.auditoria where tabela = 'membros') <> 6 then raise exception 'auditoria membros falhou'; end if;
  if (select count(*) from public.planos) <> 3 then raise exception 'seed planos falhou'; end if;
end $$;

-- =====================================================================
-- 1. ADMIN DA EMPRESA A (isolamento cross-empresa + equivalência dono/gerente)
-- =====================================================================
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);

do $$ begin
  if (select count(*) from public.empresas) <> 1 then raise exception 'adminA vê outra empresa'; end if;
  if (select count(*) from public.clientes) <> 1 then raise exception 'adminA vê clientes de B'; end if;
  if (select count(*) from public.produtos) <> 1 then raise exception 'adminA vê produtos de B'; end if;
  if (select count(*) from public.titulos)  <> 2 then raise exception 'adminA títulos errado'; end if;
  if (select count(*) from public.membros)  <> 5 then raise exception 'adminA membros errado'; end if;
  if (select count(*) from public.assinaturas) <> 1 then raise exception 'adminA vê assinatura de B'; end if;
  if (select count(*) from public.perfis)   <> 5 then raise exception 'adminA vê perfis de B'; end if;
  if (select count(*) from public.auditoria where empresa_id = 'bbbbbbbb-0000-0000-0000-000000000000') <> 0 then
    raise exception 'adminA vê auditoria de B';
  end if;
  if (select count(*) from public.auditoria) < 1 then raise exception 'adminA não lê própria auditoria'; end if;
  if public.empresa_atual() <> 'aaaaaaaa-0000-0000-0000-000000000000' then raise exception 'empresa_atual adminA'; end if;
  if not public.tem_papel('aaaaaaaa-0000-0000-0000-000000000000', 'admin') then raise exception 'tem_papel(uuid, text) falhou'; end if;
  if not public.tem_papel('aaaaaaaa-0000-0000-0000-000000000000', array['dono','gerente']) then raise exception 'equivalência admin->dono/gerente falhou'; end if;
  if public.tem_papel('bbbbbbbb-0000-0000-0000-000000000000', null) then raise exception 'adminA tem_papel em B!'; end if;
  if public.tem_papel(null, 'admin') then raise exception 'tem_papel(null, admin) deve ser fail-closed (false)!'; end if;
  if public.tem_papel(null, null::text[]) then raise exception 'tem_papel(null, null) deve ser fail-closed (false)!'; end if;
end $$;

-- Consulta exata usada por public/app.js: select empresa_id, papel, empresas(nome) where user_id = uid
do $$ declare v_nome text; begin
  select e.nome into v_nome
    from public.membros m join public.empresas e on e.id = m.empresa_id
   where m.user_id = auth.uid();
  if v_nome <> 'Empresa A' then raise exception 'query app.js falhou: %', v_nome; end if;
end $$;

-- Tentativas cross-empresa devem falhar (42501 insufficient_privilege = RLS violation)
do $$ begin
  begin
    insert into public.clientes(empresa_id, nome, documento)
    values ('bbbbbbbb-0000-0000-0000-000000000000', 'Invasor', '999');
    raise exception 'FALHA: adminA inseriu cliente em B';
  exception when insufficient_privilege then null; end;

  begin
    insert into public.membros(empresa_id, user_id, papel)
    values ('bbbbbbbb-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a1', 'admin');
    raise exception 'FALHA: adminA se adicionou em B';
  exception when insufficient_privilege then null; end;
end $$;
update public.empresas set nome = 'HACK B' where id = 'bbbbbbbb-0000-0000-0000-000000000000';
delete from public.clientes where id = 'cb000000-0000-0000-0000-000000000001';

-- =====================================================================
-- 2. FINANCEIRO A: lê pagar e receber; não gerencia membros/produtos/auditoria
-- =====================================================================
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a2', true);
do $$ begin
  if (select count(*) from public.titulos) <> 2 then raise exception 'financeiroA deveria ver pagar e receber'; end if;
  if (select count(*) from public.auditoria) <> 0 then raise exception 'financeiroA não deve ler auditoria'; end if;
  begin
    insert into public.produtos(empresa_id, sku, nome, tipo, preco_venda)
    values ('aaaaaaaa-0000-0000-0000-000000000000', 'X', 'X', 'produto', 1);
    raise exception 'FALHA: financeiro inseriu produto';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.membros(empresa_id, user_id, papel)
    values ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a2', 'admin');
    raise exception 'FALHA: financeiro se promoveu a admin';
  exception when insufficient_privilege then null; end;
end $$;

-- =====================================================================
-- 3. VENDEDOR A: insere cliente/venda; vê só títulos a receber; não vê pagar/auditoria
-- =====================================================================
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a3', true);
insert into public.clientes(empresa_id, nome, documento)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'Novo Cli', '321');
do $$ begin
  if (select count(*) from public.titulos) <> 1 then raise exception 'vendedorA deveria ver só receber'; end if;
  if (select count(*) from public.auditoria) <> 0 then raise exception 'vendedorA leu auditoria'; end if;
  begin
    insert into public.fornecedores(empresa_id, nome, documento)
    values ('aaaaaaaa-0000-0000-0000-000000000000', 'F', '1');
    raise exception 'FALHA: vendedor inseriu fornecedor';
  exception when insufficient_privilege then null; end;
end $$;
update public.empresas set nome = 'HACK A' where id = 'aaaaaaaa-0000-0000-0000-000000000000';

-- =====================================================================
-- 4. ESTOQUISTA A (papel novo -> equivale a 'estoque' em F1/F2)
-- =====================================================================
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a4', true);
insert into public.produtos(empresa_id, sku, nome, tipo, preco_venda)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'SKU-A2', 'Prod A2', 'produto', 50.00);
insert into public.estoque_movimentos(empresa_id, produto_id, tipo, quantidade, custo_unitario, origem, motivo)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'ea000000-0000-0000-0000-000000000001', 'entrada', 10, 40, 'inventario', 'Contagem inicial');
do $$ begin
  if (select saldo_atual from public.estoque_saldo where produto_id = 'ea000000-0000-0000-0000-000000000001') <> 10 then
    raise exception 'estoque_saldo estoquista falhou';
  end if;
  if (select count(*) from public.estoque_saldo where empresa_id = 'bbbbbbbb-0000-0000-0000-000000000000') <> 0 then
    raise exception 'estoque_saldo vazou empresa B';
  end if;
  if (select count(*) from public.titulos) <> 0 then raise exception 'estoquista não deve ler títulos'; end if;
end $$;

-- =====================================================================
-- 5. COMPRADOR A (papel novo -> opera compras F4, não vende)
-- =====================================================================
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a5', true);
insert into public.compras(empresa_id, numero, fornecedor_id)
values ('aaaaaaaa-0000-0000-0000-000000000000', 0, 'fa000000-0000-0000-0000-000000000001');
do $$ begin
  if (select count(*) from public.compras where numero = 1) <> 1 then raise exception 'numeração compra comprador falhou'; end if;
  begin
    insert into public.vendas(empresa_id, numero, cliente_id, vendedor_id, forma_pagamento)
    values ('aaaaaaaa-0000-0000-0000-000000000000', 0, 'ca000000-0000-0000-0000-000000000001', auth.uid(), 'pix');
    raise exception 'FALHA: comprador criou venda';
  exception when insufficient_privilege then null; end;
end $$;

-- =====================================================================
-- 6. DONO B (papel legado -> equivale a 'admin' em F0: lê auditoria e edita empresa B)
-- =====================================================================
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b1', true);
update public.empresas set telefone = '11999990000' where id = 'bbbbbbbb-0000-0000-0000-000000000000';
do $$ begin
  if (select count(*) from public.clientes) <> 1 then raise exception 'donoB perdeu cliente B ou viu A'; end if;
  if (select count(*) from public.auditoria) < 1 then raise exception 'donoB deveria equivaler a admin na auditoria'; end if;
end $$;

-- =====================================================================
-- 7. USUÁRIO SEM EMPRESA + ONBOARDING ATÔMICO criar_empresa()
-- =====================================================================
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000d0', true);
do $$ declare v_nova uuid; begin
  if (select count(*) from public.empresas) + (select count(*) from public.clientes) <> 0 then
    raise exception 'usuário sem empresa vê dados';
  end if;
  if public.empresa_atual() is not null then raise exception 'empresa_atual deveria ser null'; end if;
  -- Não consegue criar empresa por INSERT direto (grant revogado)
  begin
    insert into public.empresas(nome) values ('Direta');
    raise exception 'FALHA: insert direto em empresas permitido';
  exception when insufficient_privilege then null; end;
  -- Cria via RPC atômica criar_empresa
  v_nova := public.criar_empresa('Empresa C', '33333333000133');
  if public.empresa_atual() <> v_nova then raise exception 'criar_empresa não definiu empresa_atual'; end if;
  if not public.tem_papel(v_nova, 'admin') then raise exception 'criar_empresa não criou membro admin'; end if;
  -- Planos e assinaturas são somente leitura para authenticated
  begin
    insert into public.assinaturas(empresa_id, plano_id) values (v_nova, 'pro');
    raise exception 'FALHA: authenticated inseriu assinatura sem Stripe/service_role';
  exception when insufficient_privilege then null; end;
end $$;

-- =====================================================================
-- 8. ANON: bloqueado em tudo
-- =====================================================================
reset role;
set local role anon;
do $$ begin
  begin perform 1 from public.empresas;   raise exception 'FALHA: anon leu empresas';   exception when insufficient_privilege then null; end;
  begin perform 1 from public.clientes;   raise exception 'FALHA: anon leu clientes';   exception when insufficient_privilege then null; end;
  begin perform 1 from public.planos;     raise exception 'FALHA: anon leu planos';     exception when insufficient_privilege then null; end;
  begin perform public.tem_papel(null, null); raise exception 'FALHA: anon executou tem_papel'; exception when insufficient_privilege then null; end;
end $$;

-- Integridade final
reset role;
do $$ begin
  if exists (select 1 from public.empresas where nome like '%HACK%') then raise exception 'empresa adulterada'; end if;
  if not exists (select 1 from public.clientes where id = 'cb000000-0000-0000-0000-000000000001') then
    raise exception 'cliente de B apagado por A';
  end if;
  -- Auditoria de catálogo (erp-revisao): zero SECURITY DEFINER sem search_path, zero escrita em estoque_saldo
  if exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.prosecdef and p.proconfig is null
  ) then
    raise exception 'função SECURITY DEFINER sem search_path em public';
  end if;
  if exists (
    select 1 from information_schema.role_table_grants
     where table_schema = 'public' and table_name = 'estoque_saldo'
       and grantee = 'authenticated' and privilege_type <> 'SELECT'
  ) then
    raise exception 'estoque_saldo com privilégio além de SELECT';
  end if;
end $$;

select 'P1 OK' as resultado;
rollback;
