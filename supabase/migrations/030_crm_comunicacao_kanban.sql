-- ====================================================================
-- MIGRAÇÃO 030 (P7): CRM, COMUNICAÇÃO (n8n / Evolution) & KANBAN/SCRUM
-- Idempotente, multi-tenant (empresa_id + tem_papel), search_path fixo
-- em todas as funções SECURITY DEFINER e trilha fn_auditar().
-- ====================================================================

-- --------------------------------------------------------------------
-- 1. CRM: ETAPAS, OPORTUNIDADES, INTERAÇÕES
-- --------------------------------------------------------------------
create table if not exists public.crm_etapas (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    nome text not null,
    ordem integer not null default 1 check (ordem > 0),
    probabilidade_padrao integer not null default 10 check (probabilidade_padrao between 0 and 100),
    tipo text not null default 'aberta' check (tipo in ('aberta', 'ganha', 'perdida')),
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_crm_etapas_empresa_nome unique (empresa_id, nome)
);
create index if not exists idx_crm_etapas_empresa_ordem
    on public.crm_etapas(empresa_id, ordem) where ativo;

create table if not exists public.crm_oportunidades (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    etapa_id uuid not null references public.crm_etapas(id) on delete restrict,
    cliente_id uuid references public.clientes(id) on delete set null,
    titulo text not null,
    lead_nome text,
    lead_documento text,
    lead_email text,
    lead_telefone text,
    lead_cidade text,
    valor_estimado numeric(12,2) not null default 0.00 check (valor_estimado >= 0),
    probabilidade integer not null default 10 check (probabilidade between 0 and 100),
    origem text not null default 'direto' check (origem in ('direto', 'indicacao', 'site', 'whatsapp', 'telefone', 'evento', 'outro')),
    responsavel_id uuid references auth.users(id) on delete set null,
    status text not null default 'aberta' check (status in ('aberta', 'ganha', 'perdida')),
    data_fechamento_prevista date,
    convertido_em timestamptz,
    motivo_perda text,
    observacoes text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);
create index if not exists idx_crm_oportunidades_empresa_etapa
    on public.crm_oportunidades(empresa_id, etapa_id, status);
create index if not exists idx_crm_oportunidades_cliente
    on public.crm_oportunidades(empresa_id, cliente_id) where cliente_id is not null;

create table if not exists public.crm_interacoes (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    oportunidade_id uuid references public.crm_oportunidades(id) on delete cascade,
    cliente_id uuid references public.clientes(id) on delete set null,
    canal text not null check (canal in ('telefone', 'whatsapp', 'email', 'reuniao', 'nota')),
    direcao text not null default 'saida' check (direcao in ('entrada', 'saida', 'interno')),
    resumo text not null check (btrim(resumo) <> ''),
    autor_id uuid not null default auth.uid() references auth.users(id) on delete restrict,
    registrado_em timestamptz not null default now()
);
create index if not exists idx_crm_interacoes_empresa_op
    on public.crm_interacoes(empresa_id, oportunidade_id, registrado_em desc);

-- Validação cross-tenant de FKs em crm_oportunidades e crm_interacoes
create or replace function public.fn_validar_crm_oportunidade()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_etapa_tipo text;
begin
    if new.titulo is null or btrim(new.titulo) = '' then
        raise exception 'Informe o título da oportunidade.';
    end if;

    select tipo into v_etapa_tipo
      from public.crm_etapas
     where id = new.etapa_id and empresa_id = new.empresa_id;
    if not found then
        raise exception 'Etapa do funil não pertence à empresa ativa.';
    end if;

    if new.cliente_id is not null then
        if not exists (
            select 1 from public.clientes
             where id = new.cliente_id and empresa_id = new.empresa_id
        ) then
            raise exception 'Cliente informado não pertence à empresa ativa.';
        end if;
    end if;

    if v_etapa_tipo in ('ganha', 'perdida') then
        new.status := v_etapa_tipo;
    elsif tg_op = 'UPDATE' and new.etapa_id is distinct from old.etapa_id and v_etapa_tipo = 'aberta' then
        new.status := 'aberta';
    end if;

    new.updated_at := now();
    return new;
end;
$$;
revoke all on function public.fn_validar_crm_oportunidade() from public, anon, authenticated;

drop trigger if exists trg_validar_crm_oportunidade on public.crm_oportunidades;
create trigger trg_validar_crm_oportunidade
    before insert or update on public.crm_oportunidades
    for each row execute function public.fn_validar_crm_oportunidade();

create or replace function public.fn_validar_crm_interacao()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if new.oportunidade_id is null and new.cliente_id is null then
        raise exception 'Vincule a interação a uma oportunidade ou a um cliente.';
    end if;

    if new.oportunidade_id is not null then
        if not exists (
            select 1 from public.crm_oportunidades
             where id = new.oportunidade_id and empresa_id = new.empresa_id
        ) then
            raise exception 'Oportunidade não pertence à empresa ativa.';
        end if;
    end if;

    if new.cliente_id is not null then
        if not exists (
            select 1 from public.clientes
             where id = new.cliente_id and empresa_id = new.empresa_id
        ) then
            raise exception 'Cliente não pertence à empresa ativa.';
        end if;
    end if;

    return new;
end;
$$;
revoke all on function public.fn_validar_crm_interacao() from public, anon, authenticated;

drop trigger if exists trg_validar_crm_interacao on public.crm_interacoes;
create trigger trg_validar_crm_interacao
    before insert or update on public.crm_interacoes
    for each row execute function public.fn_validar_crm_interacao();

-- RPC atômica: converter_lead_em_cliente (cria cliente + vincula oportunidade + registra interação e auditoria)
create or replace function public.converter_lead_em_cliente(
    p_oportunidade_id uuid,
    p_documento text default null,
    p_nome text default null,
    p_telefone text default null,
    p_email text default null,
    p_cidade text default null
)
returns json
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_op record;
    v_nome text;
    v_doc_raw text;
    v_doc_digits text;
    v_telefone text;
    v_email text;
    v_cidade text;
    v_cliente_id uuid;
begin
    select * into v_op from public.crm_oportunidades where id = p_oportunidade_id for update;
    if not found then
        raise exception 'Oportunidade não encontrada.';
    end if;

    if not public.tem_papel(v_op.empresa_id, array['admin', 'vendedor']) then
        raise exception 'Você não tem permissão para converter leads desta empresa.';
    end if;

    if v_op.cliente_id is not null then
        raise exception 'Esta oportunidade já está vinculada a um cliente cadastrado.';
    end if;

    v_nome := coalesce(nullif(btrim(p_nome), ''), nullif(btrim(v_op.lead_nome), ''), btrim(v_op.titulo));
    if v_nome is null or v_nome = '' then
        raise exception 'Informe o nome do cliente para concluir a conversão.';
    end if;

    v_doc_raw := coalesce(nullif(btrim(p_documento), ''), nullif(btrim(v_op.lead_documento), ''));
    v_doc_digits := regexp_replace(coalesce(v_doc_raw, ''), '\D', '', 'g');
    if length(v_doc_digits) not in (11, 14) then
        raise exception 'O CPF ou CNPJ do lead está incompleto. Informe 11 ou 14 dígitos e tente de novo.';
    end if;

    v_telefone := coalesce(nullif(btrim(p_telefone), ''), nullif(btrim(v_op.lead_telefone), ''));
    v_email := coalesce(nullif(btrim(p_email), ''), nullif(btrim(v_op.lead_email), ''));
    v_cidade := coalesce(nullif(btrim(p_cidade), ''), nullif(btrim(v_op.lead_cidade), ''));

    insert into public.clientes (empresa_id, nome, documento, telefone, email, cidade)
    values (v_op.empresa_id, v_nome, v_doc_digits, v_telefone, v_email, v_cidade)
    returning id into v_cliente_id;

    update public.crm_oportunidades
       set cliente_id = v_cliente_id,
           lead_nome = v_nome,
           lead_documento = v_doc_digits,
           lead_telefone = v_telefone,
           lead_email = v_email,
           lead_cidade = v_cidade,
           convertido_em = now(),
           updated_at = now()
     where id = v_op.id;

    insert into public.crm_interacoes (
        empresa_id, oportunidade_id, cliente_id, canal, direcao, resumo, autor_id
    ) values (
        v_op.empresa_id, v_op.id, v_cliente_id, 'nota', 'interno',
        'Lead convertido em cliente (' || v_nome || ').',
        coalesce(auth.uid(), v_op.responsavel_id)
    );

    insert into public.auditoria (empresa_id, user_id, tabela, registro_id, acao, dados_antes, dados_depois)
    values (
        v_op.empresa_id,
        auth.uid(),
        'clientes',
        v_cliente_id::text,
        'INSERT',
        null,
        jsonb_build_object(
            'id', v_cliente_id,
            'empresa_id', v_op.empresa_id,
            'nome', v_nome,
            'documento', v_doc_digits,
            'origem_oportunidade_id', v_op.id
        )
    );

    return json_build_object(
        'sucesso', true,
        'oportunidade_id', v_op.id,
        'cliente_id', v_cliente_id,
        'nome', v_nome
    );
end;
$$;
revoke all on function public.converter_lead_em_cliente(uuid, text, text, text, text, text) from public, anon;
grant execute on function public.converter_lead_em_cliente(uuid, text, text, text, text, text) to authenticated;

-- --------------------------------------------------------------------
-- 2. COMUNICAÇÃO EXTERNA (n8n como motor único) & COMUNICADOS INTERNOS
-- --------------------------------------------------------------------
create table if not exists public.comunicacao_modelos (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    codigo text not null,
    nome text not null,
    canal text not null check (canal in ('whatsapp', 'email')),
    assunto text,
    corpo text not null check (btrim(corpo) <> ''),
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_comunicacao_modelos_empresa_codigo unique (empresa_id, codigo)
);

create table if not exists public.comunicacao_mensagens (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    modelo_id uuid references public.comunicacao_modelos(id) on delete set null,
    cliente_id uuid references public.clientes(id) on delete set null,
    oportunidade_id uuid references public.crm_oportunidades(id) on delete set null,
    canal text not null check (canal in ('whatsapp', 'email', 'interno')),
    destinatario text not null check (btrim(destinatario) <> ''),
    assunto text,
    conteudo text not null check (btrim(conteudo) <> ''),
    chave_idempotencia text not null check (btrim(chave_idempotencia) <> ''),
    status text not null default 'fila' check (status in ('fila', 'enviado', 'entregue', 'erro')),
    erro_detalhe text,
    n8n_execution_id text,
    payload_meta jsonb not null default '{}'::jsonb,
    criado_por uuid default auth.uid() references auth.users(id) on delete set null,
    enviado_em timestamptz,
    entregue_em timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint uk_comunicacao_mensagens_idempotencia unique (empresa_id, chave_idempotencia)
);
create index if not exists idx_comunicacao_mensagens_empresa_status
    on public.comunicacao_mensagens(empresa_id, status, created_at desc);

create or replace function public.fn_validar_comunicacao_mensagem()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if new.modelo_id is not null then
        if not exists (
            select 1 from public.comunicacao_modelos
             where id = new.modelo_id and empresa_id = new.empresa_id
        ) then
            raise exception 'Modelo de comunicação não pertence à empresa ativa.';
        end if;
    end if;

    if new.cliente_id is not null then
        if not exists (
            select 1 from public.clientes
             where id = new.cliente_id and empresa_id = new.empresa_id
        ) then
            raise exception 'Cliente informado não pertence à empresa ativa.';
        end if;
    end if;

    if new.oportunidade_id is not null then
        if not exists (
            select 1 from public.crm_oportunidades
             where id = new.oportunidade_id and empresa_id = new.empresa_id
        ) then
            raise exception 'Oportunidade informada não pertence à empresa ativa.';
        end if;
    end if;

    if tg_op = 'UPDATE' then
        if old.status = 'entregue' and new.status <> 'entregue' then
            raise exception 'Mensagem já entregue não pode retroceder de status.';
        end if;
    end if;

    new.updated_at := now();
    return new;
end;
$$;
revoke all on function public.fn_validar_comunicacao_mensagem() from public, anon, authenticated;

drop trigger if exists trg_validar_comunicacao_mensagem on public.comunicacao_mensagens;
create trigger trg_validar_comunicacao_mensagem
    before insert or update on public.comunicacao_mensagens
    for each row execute function public.fn_validar_comunicacao_mensagem();

-- RPC idempotente para enfileirar mensagem antes do disparo via Edge Function / n8n
create or replace function public.enfileirar_comunicacao_mensagem(
    p_empresa_id uuid,
    p_canal text,
    p_destinatario text,
    p_conteudo text,
    p_chave_idempotencia text,
    p_assunto text default null,
    p_modelo_id uuid default null,
    p_cliente_id uuid default null,
    p_oportunidade_id uuid default null,
    p_payload_meta jsonb default '{}'::jsonb
)
returns json
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_existente record;
    v_nova_id uuid;
begin
    if not public.tem_papel(p_empresa_id, array['admin', 'financeiro', 'vendedor']) then
        raise exception 'Você não tem permissão para enviar comunicações nesta empresa.';
    end if;

    if p_chave_idempotencia is null or btrim(p_chave_idempotencia) = '' then
        raise exception 'Chave de idempotência obrigatória para evitar envios duplicados.';
    end if;

    if p_destinatario is null or btrim(p_destinatario) = '' then
        raise exception 'Informe o destinatário antes de enviar.';
    end if;

    if p_conteudo is null or btrim(p_conteudo) = '' then
        raise exception 'Informe o conteúdo da mensagem.';
    end if;

    select id, status, n8n_execution_id into v_existente
      from public.comunicacao_mensagens
     where empresa_id = p_empresa_id
       and chave_idempotencia = btrim(p_chave_idempotencia);

    if found then
        return json_build_object(
            'sucesso', true,
            'duplicado', true,
            'mensagem_id', v_existente.id,
            'status', v_existente.status,
            'n8n_execution_id', v_existente.n8n_execution_id
        );
    end if;

    insert into public.comunicacao_mensagens (
        empresa_id, modelo_id, cliente_id, oportunidade_id,
        canal, destinatario, assunto, conteudo, chave_idempotencia,
        status, payload_meta, criado_por
    ) values (
        p_empresa_id, p_modelo_id, p_cliente_id, p_oportunidade_id,
        p_canal, btrim(p_destinatario), nullif(btrim(p_assunto), ''), btrim(p_conteudo),
        btrim(p_chave_idempotencia), 'fila', coalesce(p_payload_meta, '{}'::jsonb), auth.uid()
    )
    returning id into v_nova_id;

    return json_build_object(
        'sucesso', true,
        'duplicado', false,
        'mensagem_id', v_nova_id,
        'status', 'fila'
    );
end;
$$;
revoke all on function public.enfileirar_comunicacao_mensagem(uuid, text, text, text, text, text, uuid, uuid, uuid, jsonb) from public, anon;
grant execute on function public.enfileirar_comunicacao_mensagem(uuid, text, text, text, text, text, uuid, uuid, uuid, jsonb) to authenticated;

-- Comunicados internos e notificações com leitura confirmada
create table if not exists public.comunicados_internos (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    titulo text not null check (btrim(titulo) <> ''),
    mensagem text not null check (btrim(mensagem) <> ''),
    prioridade text not null default 'normal' check (prioridade in ('normal', 'importante', 'urgente')),
    publico_papeis text[],
    autor_id uuid not null default auth.uid() references auth.users(id) on delete restrict,
    ativo boolean not null default true,
    publicado_em timestamptz not null default now(),
    expira_em timestamptz,
    created_at timestamptz not null default now()
);
create index if not exists idx_comunicados_internos_empresa
    on public.comunicados_internos(empresa_id, publicado_em desc) where ativo;

create table if not exists public.notificacoes_internas (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    comunicado_id uuid references public.comunicados_internos(id) on delete cascade,
    usuario_id uuid not null references auth.users(id) on delete cascade,
    titulo text not null check (btrim(titulo) <> ''),
    mensagem text not null check (btrim(mensagem) <> ''),
    lida boolean not null default false,
    lida_em timestamptz,
    created_at timestamptz not null default now(),
    constraint uk_notificacao_comunicado_usuario unique (comunicado_id, usuario_id)
);
create index if not exists idx_notificacoes_internas_usuario
    on public.notificacoes_internas(empresa_id, usuario_id, lida, created_at desc);

create or replace function public.publicar_comunicado_interno(
    p_empresa_id uuid,
    p_titulo text,
    p_mensagem text,
    p_prioridade text default 'normal',
    p_publico_papeis text[] default null
)
returns json
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_comunicado_id uuid;
    v_qtd_notificacoes integer := 0;
begin
    if not public.tem_papel(p_empresa_id, array['admin', 'financeiro']) then
        raise exception 'Apenas administradores ou financeiro podem publicar comunicados internos.';
    end if;

    if p_titulo is null or btrim(p_titulo) = '' then
        raise exception 'Informe o título do comunicado.';
    end if;
    if p_mensagem is null or btrim(p_mensagem) = '' then
        raise exception 'Informe a mensagem do comunicado.';
    end if;

    insert into public.comunicados_internos (
        empresa_id, titulo, mensagem, prioridade, publico_papeis, autor_id
    ) values (
        p_empresa_id, btrim(p_titulo), btrim(p_mensagem),
        coalesce(nullif(p_prioridade, ''), 'normal'),
        p_publico_papeis,
        auth.uid()
    )
    returning id into v_comunicado_id;

    insert into public.notificacoes_internas (
        empresa_id, comunicado_id, usuario_id, titulo, mensagem
    )
    select distinct m.empresa_id, v_comunicado_id, m.user_id, btrim(p_titulo), btrim(p_mensagem)
      from public.membros m
     where m.empresa_id = p_empresa_id
       and m.ativo = true
       and (p_publico_papeis is null or m.papel = any(p_publico_papeis))
    on conflict (comunicado_id, usuario_id) do nothing;

    get diagnostics v_qtd_notificacoes = row_count;

    return json_build_object(
        'sucesso', true,
        'comunicado_id', v_comunicado_id,
        'notificacoes_criadas', v_qtd_notificacoes
    );
end;
$$;
revoke all on function public.publicar_comunicado_interno(uuid, text, text, text, text[]) from public, anon;
grant execute on function public.publicar_comunicado_interno(uuid, text, text, text, text[]) to authenticated;

create or replace function public.confirmar_leitura_notificacao(p_notificacao_id uuid)
returns json
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_not record;
begin
    select * into v_not from public.notificacoes_internas where id = p_notificacao_id for update;
    if not found then
        raise exception 'Notificação não encontrada.';
    end if;

    if v_not.usuario_id <> auth.uid() or not public.tem_papel(v_not.empresa_id, null::text[]) then
        raise exception 'Você só pode confirmar a leitura das suas próprias notificações.';
    end if;

    update public.notificacoes_internas
       set lida = true,
           lida_em = coalesce(lida_em, now())
     where id = p_notificacao_id;

    return json_build_object(
        'sucesso', true,
        'notificacao_id', p_notificacao_id,
        'lida', true
    );
end;
$$;
revoke all on function public.confirmar_leitura_notificacao(uuid) from public, anon;
grant execute on function public.confirmar_leitura_notificacao(uuid) to authenticated;

-- --------------------------------------------------------------------
-- 3. PROCESSOS: KANBAN & SCRUM
-- --------------------------------------------------------------------
create table if not exists public.quadros_processo (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    nome text not null check (btrim(nome) <> ''),
    area text not null check (area in ('financeiro', 'comercial', 'operacao')),
    descricao text,
    ativo boolean not null default true,
    created_at timestamptz not null default now(),
    constraint uk_quadros_empresa_nome unique (empresa_id, nome)
);

create table if not exists public.quadro_colunas (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    quadro_id uuid not null references public.quadros_processo(id) on delete cascade,
    nome text not null check (btrim(nome) <> ''),
    ordem integer not null default 1 check (ordem > 0),
    limite_wip integer check (limite_wip is null or limite_wip > 0),
    eh_concluido boolean not null default false,
    created_at timestamptz not null default now(),
    constraint uk_quadro_colunas_nome unique (quadro_id, nome)
);
create index if not exists idx_quadro_colunas_quadro_ordem
    on public.quadro_colunas(empresa_id, quadro_id, ordem);

create table if not exists public.sprints (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    quadro_id uuid not null references public.quadros_processo(id) on delete cascade,
    nome text not null check (btrim(nome) <> ''),
    objetivo text,
    data_inicio date not null,
    data_fim date not null,
    status text not null default 'planejada' check (status in ('planejada', 'ativa', 'concluida', 'cancelada')),
    created_at timestamptz not null default now(),
    constraint chk_sprints_datas check (data_fim >= data_inicio)
);
create index if not exists idx_sprints_empresa_quadro
    on public.sprints(empresa_id, quadro_id, status);

create table if not exists public.tarefas_processo (
    id uuid primary key default gen_random_uuid(),
    empresa_id uuid not null references public.empresas(id) on delete restrict,
    quadro_id uuid not null references public.quadros_processo(id) on delete cascade,
    coluna_id uuid references public.quadro_colunas(id) on delete set null,
    sprint_id uuid references public.sprints(id) on delete set null,
    titulo text not null check (btrim(titulo) <> ''),
    descricao text,
    prioridade text not null default 'media' check (prioridade in ('baixa', 'media', 'alta', 'urgente')),
    pontos integer check (pontos is null or pontos >= 0),
    responsavel_id uuid references auth.users(id) on delete set null,
    prazo date,
    ordem integer not null default 1 check (ordem > 0),
    cliente_id uuid references public.clientes(id) on delete set null,
    oportunidade_id uuid references public.crm_oportunidades(id) on delete set null,
    fatura_titulo_id uuid references public.titulos(id) on delete set null,
    concluida_em timestamptz,
    criado_por uuid default auth.uid() references auth.users(id) on delete set null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);
create index if not exists idx_tarefas_processo_quadro_col
    on public.tarefas_processo(empresa_id, quadro_id, coluna_id, ordem);
create index if not exists idx_tarefas_processo_sprint
    on public.tarefas_processo(empresa_id, sprint_id) where sprint_id is not null;

-- Validações cross-tenant em quadro_colunas, sprints e tarefas_processo
create or replace function public.fn_validar_quadro_filho()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if not exists (
        select 1 from public.quadros_processo
         where id = new.quadro_id and empresa_id = new.empresa_id
    ) then
        raise exception 'Quadro informado não pertence à empresa ativa.';
    end if;
    return new;
end;
$$;
revoke all on function public.fn_validar_quadro_filho() from public, anon, authenticated;

drop trigger if exists trg_validar_quadro_colunas on public.quadro_colunas;
create trigger trg_validar_quadro_colunas
    before insert or update on public.quadro_colunas
    for each row execute function public.fn_validar_quadro_filho();

drop trigger if exists trg_validar_sprints on public.sprints;
create trigger trg_validar_sprints
    before insert or update on public.sprints
    for each row execute function public.fn_validar_quadro_filho();

create or replace function public.fn_validar_tarefa_processo()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_eh_concluido boolean := false;
begin
    if not exists (
        select 1 from public.quadros_processo
         where id = new.quadro_id and empresa_id = new.empresa_id
    ) then
        raise exception 'Quadro da tarefa não pertence à empresa ativa.';
    end if;

    if new.coluna_id is not null then
        select eh_concluido into v_eh_concluido
          from public.quadro_colunas
         where id = new.coluna_id and quadro_id = new.quadro_id and empresa_id = new.empresa_id;
        if not found then
            raise exception 'Coluna não pertence ao quadro e empresa da tarefa.';
        end if;
        if v_eh_concluido and new.concluida_em is null then
            new.concluida_em := now();
        elsif not v_eh_concluido then
            new.concluida_em := null;
        end if;
    end if;

    if new.sprint_id is not null then
        if not exists (
            select 1 from public.sprints
             where id = new.sprint_id and quadro_id = new.quadro_id and empresa_id = new.empresa_id
        ) then
            raise exception 'Sprint não pertence ao quadro e empresa da tarefa.';
        end if;
    end if;

    if new.cliente_id is not null and not exists (
        select 1 from public.clientes where id = new.cliente_id and empresa_id = new.empresa_id
    ) then
        raise exception 'Cliente vinculado à tarefa não pertence à empresa ativa.';
    end if;

    if new.oportunidade_id is not null and not exists (
        select 1 from public.crm_oportunidades where id = new.oportunidade_id and empresa_id = new.empresa_id
    ) then
        raise exception 'Oportunidade vinculada à tarefa não pertence à empresa ativa.';
    end if;

    if new.fatura_titulo_id is not null and not exists (
        select 1 from public.titulos where id = new.fatura_titulo_id and empresa_id = new.empresa_id
    ) then
        raise exception 'Fatura/título vinculado à tarefa não pertence à empresa ativa.';
    end if;

    new.updated_at := now();
    return new;
end;
$$;
revoke all on function public.fn_validar_tarefa_processo() from public, anon, authenticated;

drop trigger if exists trg_validar_tarefa_processo on public.tarefas_processo;
create trigger trg_validar_tarefa_processo
    before insert or update on public.tarefas_processo
    for each row execute function public.fn_validar_tarefa_processo();

-- RPC atômica para mover tarefa no Kanban / Sprint respeitando limite WIP e acessibilidade
create or replace function public.mover_tarefa_processo(
    p_tarefa_id uuid,
    p_coluna_id uuid,
    p_sprint_id uuid default null,
    p_manter_sprint boolean default true
)
returns json
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_tarefa record;
    v_coluna record;
    v_em_wip integer;
begin
    select * into v_tarefa from public.tarefas_processo where id = p_tarefa_id for update;
    if not found then
        raise exception 'Tarefa não encontrada.';
    end if;

    if not public.tem_papel(v_tarefa.empresa_id, null::text[]) then
        raise exception 'Você não tem permissão para mover tarefas desta empresa.';
    end if;

    if p_coluna_id is not null then
        select * into v_coluna
          from public.quadro_colunas
         where id = p_coluna_id and quadro_id = v_tarefa.quadro_id and empresa_id = v_tarefa.empresa_id
         for update;
        if not found then
            raise exception 'Coluna de destino inválida para este quadro.';
        end if;

        if v_coluna.limite_wip is not null and v_tarefa.coluna_id is distinct from p_coluna_id then
            select count(*) into v_em_wip
              from public.tarefas_processo
             where coluna_id = p_coluna_id and empresa_id = v_tarefa.empresa_id;
            if v_em_wip >= v_coluna.limite_wip then
                raise exception 'A coluna "%" atingiu o limite de % tarefas em andamento.', v_coluna.nome, v_coluna.limite_wip;
            end if;
        end if;
    end if;

    update public.tarefas_processo
       set coluna_id = p_coluna_id,
           sprint_id = case when p_manter_sprint then sprint_id else p_sprint_id end,
           updated_at = now()
     where id = p_tarefa_id;

    return json_build_object(
        'sucesso', true,
        'tarefa_id', p_tarefa_id,
        'coluna_id', p_coluna_id
    );
end;
$$;
revoke all on function public.mover_tarefa_processo(uuid, uuid, uuid, boolean) from public, anon;
grant execute on function public.mover_tarefa_processo(uuid, uuid, uuid, boolean) to authenticated;

-- --------------------------------------------------------------------
-- 4. RPC IDEMPOTENTE DE INICIALIZAÇÃO PADRÃO P7 POR EMPRESA
-- --------------------------------------------------------------------
create or replace function public.inicializar_p7_empresa(p_empresa_id uuid)
returns json
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_quadro_fin uuid;
    v_quadro_com uuid;
begin
    if not public.tem_papel(p_empresa_id, array['admin', 'financeiro', 'vendedor']) then
        raise exception 'Você não tem permissão para inicializar o módulo na empresa.';
    end if;

    -- Etapas padrão do funil CRM
    insert into public.crm_etapas (empresa_id, nome, ordem, probabilidade_padrao, tipo) values
        (p_empresa_id, 'Novo contato',       1, 15,  'aberta'),
        (p_empresa_id, 'Qualificação',       2, 35,  'aberta'),
        (p_empresa_id, 'Proposta enviada',   3, 60,  'aberta'),
        (p_empresa_id, 'Em negociação',      4, 80,  'aberta'),
        (p_empresa_id, 'Ganho',              5, 100, 'ganha'),
        (p_empresa_id, 'Perdido',            6, 0,   'perdida')
    on conflict (empresa_id, nome) do nothing;

    -- Modelos de comunicação no tom de voz da marca
    insert into public.comunicacao_modelos (empresa_id, codigo, nome, canal, assunto, corpo) values
        (p_empresa_id, 'cobranca_vencida_wa', 'Cobrança cordial (WhatsApp)', 'whatsapp', null,
         'Olá, {cliente}. A fatura {numero} venceu ontem. Veja a segunda via.'),
        (p_empresa_id, 'cobranca_lembrete_email', 'Lembrete de vencimento (E-mail)', 'email',
         'Sua fatura {numero} vence em breve',
         'Olá, {cliente}. A fatura {numero} no valor de {valor} vence em {vencimento}. Caso já tenha pago, desconsidere este aviso.'),
        (p_empresa_id, 'boas_vindas_crm_wa', 'Primeiro contato comercial (WhatsApp)', 'whatsapp', null,
         'Olá, {cliente}. Tudo bem? Seguimos à disposição para apresentar nossa proposta comercial.')
    on conflict (empresa_id, codigo) do nothing;

    -- Quadros Kanban padrão (Financeiro e Comercial) conforme brandbook
    insert into public.quadros_processo (empresa_id, nome, area, descricao) values
        (p_empresa_id, 'Processo Financeiro', 'financeiro', 'Acompanhamento de cobranças e negociações financeiras.')
    on conflict (empresa_id, nome) do nothing;

    select id into v_quadro_fin from public.quadros_processo
     where empresa_id = p_empresa_id and nome = 'Processo Financeiro';

    insert into public.quadro_colunas (empresa_id, quadro_id, nome, ordem, eh_concluido) values
        (p_empresa_id, v_quadro_fin, 'A receber',      1, false),
        (p_empresa_id, v_quadro_fin, 'Em negociação',  2, false),
        (p_empresa_id, v_quadro_fin, 'Concluído',      3, true)
    on conflict (quadro_id, nome) do nothing;

    insert into public.quadros_processo (empresa_id, nome, area, descricao) values
        (p_empresa_id, 'Pipeline Operacional e Comercial', 'comercial', 'Execução de entregas comerciais e implantação.')
    on conflict (empresa_id, nome) do nothing;

    select id into v_quadro_com from public.quadros_processo
     where empresa_id = p_empresa_id and nome = 'Pipeline Operacional e Comercial';

    insert into public.quadro_colunas (empresa_id, quadro_id, nome, ordem, eh_concluido) values
        (p_empresa_id, v_quadro_com, 'A fazer',       1, false),
        (p_empresa_id, v_quadro_com, 'Em andamento',  2, false),
        (p_empresa_id, v_quadro_com, 'Concluído',     3, true)
    on conflict (quadro_id, nome) do nothing;

    return json_build_object(
        'sucesso', true,
        'quadro_financeiro_id', v_quadro_fin,
        'quadro_comercial_id', v_quadro_com
    );
end;
$$;
revoke all on function public.inicializar_p7_empresa(uuid) from public, anon;
grant execute on function public.inicializar_p7_empresa(uuid) to authenticated;

-- --------------------------------------------------------------------
-- 5. VIEW SEGURA (security_invoker = true) PARA RESUMO DE COMUNICAÇÃO
-- --------------------------------------------------------------------
create or replace view public.vw_comunicados_leitura
with (security_invoker = true) as
select
    c.id as comunicado_id,
    c.empresa_id,
    c.titulo,
    c.mensagem,
    c.prioridade,
    c.publicado_em,
    count(n.id)::integer as total_destinatarios,
    count(n.id) filter (where n.lida)::integer as total_lidos
from public.comunicados_internos c
left join public.notificacoes_internas n
  on n.comunicado_id = c.id and n.empresa_id = c.empresa_id
where c.ativo = true
group by c.id, c.empresa_id, c.titulo, c.mensagem, c.prioridade, c.publicado_em;

revoke all on public.vw_comunicados_leitura from anon;
revoke insert, update, delete, truncate on public.vw_comunicados_leitura from public, authenticated;
grant select on public.vw_comunicados_leitura to authenticated;

-- --------------------------------------------------------------------
-- 6. ROW LEVEL SECURITY (RLS) E GRANTS ESTRITOS
-- --------------------------------------------------------------------
alter table public.crm_etapas            enable row level security;
alter table public.crm_oportunidades     enable row level security;
alter table public.crm_interacoes        enable row level security;
alter table public.comunicacao_modelos   enable row level security;
alter table public.comunicacao_mensagens enable row level security;
alter table public.comunicados_internos  enable row level security;
alter table public.notificacoes_internas enable row level security;
alter table public.quadros_processo      enable row level security;
alter table public.quadro_colunas        enable row level security;
alter table public.sprints               enable row level security;
alter table public.tarefas_processo      enable row level security;

-- Revoga qualquer acesso de anon e redefine grants explícitos
revoke all on
    public.crm_etapas,
    public.crm_oportunidades,
    public.crm_interacoes,
    public.comunicacao_modelos,
    public.comunicacao_mensagens,
    public.comunicados_internos,
    public.notificacoes_internas,
    public.quadros_processo,
    public.quadro_colunas,
    public.sprints,
    public.tarefas_processo
from anon;

grant select, insert, update, delete on
    public.crm_etapas,
    public.crm_oportunidades,
    public.crm_interacoes,
    public.comunicacao_modelos,
    public.comunicados_internos,
    public.quadros_processo,
    public.quadro_colunas,
    public.sprints,
    public.tarefas_processo
to authenticated;

-- comunicacao_mensagens: authenticated só lê e enfileira (status = 'fila');
-- atualização de enviado/entregue/erro ocorre via service_role (Edge Function callback n8n).
revoke update, delete, truncate on public.comunicacao_mensagens from public, authenticated;
grant select, insert on public.comunicacao_mensagens to authenticated;

-- notificacoes_internas: authenticated lê e atualiza leitura (via RLS/RPC); sem delete direto por colaboradores
revoke delete, truncate on public.notificacoes_internas from public, authenticated;
grant select, insert, update on public.notificacoes_internas to authenticated;

-- Policies: CRM
drop policy if exists "CRM leitura por papel" on public.crm_etapas;
create policy "CRM leitura por papel" on public.crm_etapas
    for select to authenticated
    using (public.tem_papel(empresa_id, array['admin', 'vendedor', 'financeiro']));

drop policy if exists "Admin gerencia etapas CRM" on public.crm_etapas;
create policy "Admin gerencia etapas CRM" on public.crm_etapas
    for all to authenticated
    using (public.tem_papel(empresa_id, array['admin']))
    with check (public.tem_papel(empresa_id, array['admin']));

drop policy if exists "CRM oportunidades leitura" on public.crm_oportunidades;
create policy "CRM oportunidades leitura" on public.crm_oportunidades
    for select to authenticated
    using (public.tem_papel(empresa_id, array['admin', 'vendedor', 'financeiro']));

drop policy if exists "CRM oportunidades insercao" on public.crm_oportunidades;
create policy "CRM oportunidades insercao" on public.crm_oportunidades
    for insert to authenticated
    with check (public.tem_papel(empresa_id, array['admin', 'vendedor']));

drop policy if exists "CRM oportunidades edicao" on public.crm_oportunidades;
create policy "CRM oportunidades edicao" on public.crm_oportunidades
    for update to authenticated
    using (public.tem_papel(empresa_id, array['admin', 'vendedor']))
    with check (public.tem_papel(empresa_id, array['admin', 'vendedor']));

drop policy if exists "Admin exclui oportunidade CRM" on public.crm_oportunidades;
create policy "Admin exclui oportunidade CRM" on public.crm_oportunidades
    for delete to authenticated
    using (public.tem_papel(empresa_id, array['admin']));

drop policy if exists "CRM interacoes leitura" on public.crm_interacoes;
create policy "CRM interacoes leitura" on public.crm_interacoes
    for select to authenticated
    using (public.tem_papel(empresa_id, array['admin', 'vendedor', 'financeiro']));

drop policy if exists "CRM interacoes escrita" on public.crm_interacoes;
create policy "CRM interacoes escrita" on public.crm_interacoes
    for insert to authenticated
    with check (public.tem_papel(empresa_id, array['admin', 'vendedor']));

drop policy if exists "Admin gerencia interacoes CRM" on public.crm_interacoes;
create policy "Admin gerencia interacoes CRM" on public.crm_interacoes
    for update to authenticated
    using (public.tem_papel(empresa_id, array['admin']))
    with check (public.tem_papel(empresa_id, array['admin']));

-- Policies: Comunicação
drop policy if exists "Modelos leitura" on public.comunicacao_modelos;
create policy "Modelos leitura" on public.comunicacao_modelos
    for select to authenticated
    using (public.tem_papel(empresa_id, array['admin', 'financeiro', 'vendedor']));

drop policy if exists "Modelos gestao" on public.comunicacao_modelos;
create policy "Modelos gestao" on public.comunicacao_modelos
    for all to authenticated
    using (public.tem_papel(empresa_id, array['admin', 'financeiro']))
    with check (public.tem_papel(empresa_id, array['admin', 'financeiro']));

drop policy if exists "Mensagens leitura" on public.comunicacao_mensagens;
create policy "Mensagens leitura" on public.comunicacao_mensagens
    for select to authenticated
    using (public.tem_papel(empresa_id, array['admin', 'financeiro', 'vendedor']));

drop policy if exists "Mensagens enfileiramento" on public.comunicacao_mensagens;
create policy "Mensagens enfileiramento" on public.comunicacao_mensagens
    for insert to authenticated
    with check (
        public.tem_papel(empresa_id, array['admin', 'financeiro', 'vendedor'])
        and status = 'fila'
        and n8n_execution_id is null
    );

drop policy if exists "Comunicados leitura por membros" on public.comunicados_internos;
create policy "Comunicados leitura por membros" on public.comunicados_internos
    for select to authenticated
    using (public.tem_papel(empresa_id, null::text[]));

drop policy if exists "Comunicados gestao" on public.comunicados_internos;
create policy "Comunicados gestao" on public.comunicados_internos
    for all to authenticated
    using (public.tem_papel(empresa_id, array['admin', 'financeiro']))
    with check (public.tem_papel(empresa_id, array['admin', 'financeiro']));

drop policy if exists "Notificacoes leitura proprio ou admin" on public.notificacoes_internas;
create policy "Notificacoes leitura proprio ou admin" on public.notificacoes_internas
    for select to authenticated
    using (
        (usuario_id = auth.uid() and public.tem_papel(empresa_id, null::text[]))
        or public.tem_papel(empresa_id, array['admin'])
    );

drop policy if exists "Admin cria notificacao interna" on public.notificacoes_internas;
create policy "Admin cria notificacao interna" on public.notificacoes_internas
    for insert to authenticated
    with check (public.tem_papel(empresa_id, array['admin']));

drop policy if exists "Usuario confirma leitura da propria notificacao" on public.notificacoes_internas;
create policy "Usuario confirma leitura da propria notificacao" on public.notificacoes_internas
    for update to authenticated
    using (usuario_id = auth.uid() and public.tem_papel(empresa_id, null::text[]))
    with check (usuario_id = auth.uid() and public.tem_papel(empresa_id, null::text[]));

-- Policies: Kanban & Scrum
drop policy if exists "Quadros leitura por membros" on public.quadros_processo;
create policy "Quadros leitura por membros" on public.quadros_processo
    for select to authenticated
    using (public.tem_papel(empresa_id, null::text[]));

drop policy if exists "Quadros gestao admin" on public.quadros_processo;
create policy "Quadros gestao admin" on public.quadros_processo
    for all to authenticated
    using (public.tem_papel(empresa_id, array['admin']))
    with check (public.tem_papel(empresa_id, array['admin']));

drop policy if exists "Colunas leitura por membros" on public.quadro_colunas;
create policy "Colunas leitura por membros" on public.quadro_colunas
    for select to authenticated
    using (public.tem_papel(empresa_id, null::text[]));

drop policy if exists "Colunas gestao admin" on public.quadro_colunas;
create policy "Colunas gestao admin" on public.quadro_colunas
    for all to authenticated
    using (public.tem_papel(empresa_id, array['admin']))
    with check (public.tem_papel(empresa_id, array['admin']));

drop policy if exists "Sprints leitura por membros" on public.sprints;
create policy "Sprints leitura por membros" on public.sprints
    for select to authenticated
    using (public.tem_papel(empresa_id, null::text[]));

drop policy if exists "Sprints gestao" on public.sprints;
create policy "Sprints gestao" on public.sprints
    for all to authenticated
    using (public.tem_papel(empresa_id, array['admin', 'financeiro', 'vendedor']))
    with check (public.tem_papel(empresa_id, array['admin', 'financeiro', 'vendedor']));

drop policy if exists "Tarefas leitura por membros" on public.tarefas_processo;
create policy "Tarefas leitura por membros" on public.tarefas_processo
    for select to authenticated
    using (public.tem_papel(empresa_id, null::text[]));

drop policy if exists "Tarefas insercao por membros" on public.tarefas_processo;
create policy "Tarefas insercao por membros" on public.tarefas_processo
    for insert to authenticated
    with check (public.tem_papel(empresa_id, null::text[]));

drop policy if exists "Tarefas edicao por membros" on public.tarefas_processo;
create policy "Tarefas edicao por membros" on public.tarefas_processo
    for update to authenticated
    using (public.tem_papel(empresa_id, null::text[]))
    with check (public.tem_papel(empresa_id, null::text[]));

drop policy if exists "Admin exclui tarefa" on public.tarefas_processo;
create policy "Admin exclui tarefa" on public.tarefas_processo
    for delete to authenticated
    using (public.tem_papel(empresa_id, array['admin']));

-- --------------------------------------------------------------------
-- 7. TRIGGERS DE AUDITORIA (fn_auditar)
-- --------------------------------------------------------------------
drop trigger if exists trg_auditar_crm_etapas on public.crm_etapas;
create trigger trg_auditar_crm_etapas after insert or update or delete on public.crm_etapas
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_crm_oportunidades on public.crm_oportunidades;
create trigger trg_auditar_crm_oportunidades after insert or update or delete on public.crm_oportunidades
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_crm_interacoes on public.crm_interacoes;
create trigger trg_auditar_crm_interacoes after insert or update or delete on public.crm_interacoes
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_comunicacao_modelos on public.comunicacao_modelos;
create trigger trg_auditar_comunicacao_modelos after insert or update or delete on public.comunicacao_modelos
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_comunicacao_mensagens on public.comunicacao_mensagens;
create trigger trg_auditar_comunicacao_mensagens after insert or update or delete on public.comunicacao_mensagens
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_comunicados_internos on public.comunicados_internos;
create trigger trg_auditar_comunicados_internos after insert or update or delete on public.comunicados_internos
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_quadros_processo on public.quadros_processo;
create trigger trg_auditar_quadros_processo after insert or update or delete on public.quadros_processo
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_quadro_colunas on public.quadro_colunas;
create trigger trg_auditar_quadro_colunas after insert or update or delete on public.quadro_colunas
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_sprints on public.sprints;
create trigger trg_auditar_sprints after insert or update or delete on public.sprints
    for each row execute function public.fn_auditar();

drop trigger if exists trg_auditar_tarefas_processo on public.tarefas_processo;
create trigger trg_auditar_tarefas_processo after insert or update or delete on public.tarefas_processo
    for each row execute function public.fn_auditar();
