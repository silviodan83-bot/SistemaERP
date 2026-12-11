// Edge Function: n8n-webhook (P7 — Comunicação via n8n + Evolution/SMTP)
// Responsabilidades:
// 1. Disparo autenticado: valida JWT, empresa_id, papel (tem_papel), idempotência
//    e encaminha o payload com organization_id + assinatura HMAC para N8N_WEBHOOK_URL.
// 2. Callback assinado: recebe retorno de entrega (entregue/erro) do n8n validando
//    N8N_WEBHOOK_SECRET e atualiza comunicacao_mensagens via service_role.
// Segredos (N8N_WEBHOOK_URL, N8N_WEBHOOK_SECRET, SUPABASE_SERVICE_ROLE_KEY) ficam
// exclusivamente no servidor via Deno.env.get().

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import {
  signHmacSha256Hex,
  validateCallbackPayload,
  validateDispatchPayload,
  verifyCallbackAuth,
} from './lib.ts';

const CORS_HEADERS = {
  'Access-Control-Allow-Origin': Deno.env.get('ALLOWED_ORIGIN') || '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-empresa-id, x-n8n-signature, x-n8n-secret',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, 'Content-Type': 'application/json; charset=utf-8' },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: CORS_HEADERS });
  }
  if (req.method !== 'POST') {
    return jsonResponse({ ok: false, erro: 'Método não permitido.' }, 405);
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL') || '';
  const supabaseAnonKey = Deno.env.get('SUPABASE_ANON_KEY') || '';
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || '';
  if (!supabaseUrl || !supabaseAnonKey || !serviceRoleKey) {
    return jsonResponse({
      ok: false,
      erro: 'Configuração do Supabase ausente no servidor da Edge Function.',
    }, 500);
  }

  const url = new URL(req.url);
  const rawBody = await req.text();
  let parsedBody: Record<string, unknown>;
  try {
    parsedBody = rawBody ? JSON.parse(rawBody) : {};
  } catch {
    return jsonResponse({ ok: false, erro: 'Corpo JSON inválido.' }, 400);
  }

  const isCallback = url.searchParams.get('action') === 'callback'
    || req.headers.get('x-n8n-callback') === '1'
    || parsedBody.action === 'callback';

  const supabaseAdmin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // -------------------------------------------------------------------------
  // FLUXO 2: CALLBACK ASSINADO DO N8N (entregue / erro)
  // -------------------------------------------------------------------------
  if (isCallback) {
    const n8nSecret = Deno.env.get('N8N_WEBHOOK_SECRET');
    const authCheck = await verifyCallbackAuth(
      n8nSecret,
      rawBody,
      req.headers.get('x-n8n-signature'),
      req.headers.get('x-n8n-secret'),
    );
    if (!authCheck.ok) {
      const code = authCheck.reason?.includes('não configurado') ? 503 : 401;
      return jsonResponse({ ok: false, erro: authCheck.reason }, code);
    }

    const valid = validateCallbackPayload(parsedBody);
    if (!valid.ok) {
      return jsonResponse({ ok: false, erro: valid.error }, 400);
    }
    const cb = valid.data;

    let query = supabaseAdmin
      .from('comunicacao_mensagens')
      .select('id, empresa_id, status')
      .eq('empresa_id', cb.empresa_id);

    if (cb.mensagem_id) {
      query = query.eq('id', cb.mensagem_id);
    } else if (cb.chave_idempotencia) {
      query = query.eq('chave_idempotencia', cb.chave_idempotencia);
    }

    const { data: msg, error: findErr } = await query.maybeSingle();
    if (findErr) {
      return jsonResponse({ ok: false, erro: 'Falha ao localizar mensagem.', detalhe: findErr.message }, 500);
    }
    if (!msg) {
      return jsonResponse({ ok: false, erro: 'Mensagem não encontrada para esta organização.' }, 404);
    }

    const patch: Record<string, unknown> = {
      status: cb.status,
      erro_detalhe: cb.status === 'erro' ? (cb.erro_detalhe || 'Falha reportada pelo n8n.') : null,
    };
    if (cb.n8n_execution_id) patch.n8n_execution_id = cb.n8n_execution_id;
    if (cb.status === 'enviado') patch.enviado_em = new Date().toISOString();
    if (cb.status === 'entregue') patch.entregue_em = new Date().toISOString();

    const { error: updErr } = await supabaseAdmin
      .from('comunicacao_mensagens')
      .update(patch)
      .eq('id', msg.id)
      .eq('empresa_id', cb.empresa_id);

    if (updErr) {
      return jsonResponse({ ok: false, erro: updErr.message }, 409);
    }

    return jsonResponse({ ok: true, mensagem_id: msg.id, status: cb.status });
  }

  // -------------------------------------------------------------------------
  // FLUXO 1: DISPARO AUTENTICADO PARA O N8N
  // -------------------------------------------------------------------------
  const authHeader = req.headers.get('authorization');
  if (!authHeader || !authHeader.toLowerCase().startsWith('bearer ')) {
    return jsonResponse({ ok: false, erro: 'Sessão ausente. Faça login novamente.' }, 401);
  }

  const supabaseUser = createClient(supabaseUrl, supabaseAnonKey, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: userData, error: userErr } = await supabaseUser.auth.getUser();
  if (userErr || !userData?.user) {
    return jsonResponse({ ok: false, erro: 'Sessão inválida ou expirada.' }, 401);
  }

  const valid = validateDispatchPayload(parsedBody, req.headers.get('x-empresa-id'));
  if (!valid.ok) {
    return jsonResponse({ ok: false, erro: valid.error }, 400);
  }
  const d = valid.data;

  // Confirma vínculo e papel na empresa informada
  const { data: permitido, error: papelErr } = await supabaseUser.rpc('tem_papel', {
    p_empresa_id: d.empresa_id,
    p_papeis: ['admin', 'financeiro', 'vendedor'],
  });
  if (papelErr || !permitido) {
    return jsonResponse({
      ok: false,
      erro: 'Você não tem permissão para enviar mensagens nesta empresa.',
    }, 403);
  }

  // Enfileira com idempotência atômica no banco
  const { data: filaRes, error: filaErr } = await supabaseUser.rpc('enfileirar_comunicacao_mensagem', {
    p_empresa_id: d.empresa_id,
    p_canal: d.canal,
    p_destinatario: d.destinatario,
    p_conteudo: d.conteudo,
    p_chave_idempotencia: d.chave_idempotencia,
    p_assunto: d.assunto,
    p_modelo_id: d.modelo_id,
    p_cliente_id: d.cliente_id,
    p_oportunidade_id: d.oportunidade_id,
    p_payload_meta: d.payload_meta,
  });

  if (filaErr || !filaRes?.mensagem_id) {
    return jsonResponse({
      ok: false,
      erro: filaErr?.message || 'Não foi possível registrar a mensagem na fila.',
    }, 400);
  }

  // Se já existia a mesma chave de idempotência, retorna o registro existente sem reenviar ao n8n
  if (filaRes.duplicado) {
    return jsonResponse({
      ok: true,
      duplicado: true,
      mensagem_id: filaRes.mensagem_id,
      status: filaRes.status,
      n8n_execution_id: filaRes.n8n_execution_id || null,
    });
  }

  const n8nWebhookUrl = Deno.env.get('N8N_WEBHOOK_URL') || '';
  const n8nSecret = Deno.env.get('N8N_WEBHOOK_SECRET') || '';

  if (!n8nWebhookUrl.trim()) {
    const detalhe = 'N8N_WEBHOOK_URL não configurado no servidor. A mensagem permaneceu registrada sem envio externo.';
    await supabaseAdmin
      .from('comunicacao_mensagens')
      .update({ status: 'erro', erro_detalhe: detalhe })
      .eq('id', filaRes.mensagem_id);

    return jsonResponse({
      ok: false,
      mensagem_id: filaRes.mensagem_id,
      status: 'erro',
      erro: 'Integração com n8n não configurada no servidor.',
      orientacao: 'Configure N8N_WEBHOOK_URL e N8N_WEBHOOK_SECRET nas variáveis da função n8n-webhook.',
    }, 503);
  }

  const outboundPayload = {
    mensagem_id: filaRes.mensagem_id,
    organization_id: d.empresa_id,
    empresa_id: d.empresa_id,
    canal: d.canal,
    destinatario: d.destinatario,
    assunto: d.assunto,
    conteudo: d.conteudo,
    chave_idempotencia: d.chave_idempotencia,
    modelo_id: d.modelo_id,
    cliente_id: d.cliente_id,
    oportunidade_id: d.oportunidade_id,
    meta: d.payload_meta,
    callback_url: `${supabaseUrl}/functions/v1/n8n-webhook?action=callback`,
  };
  const outboundJson = JSON.stringify(outboundPayload);

  const n8nHeaders: Record<string, string> = {
    'Content-Type': 'application/json',
    'x-organization-id': d.empresa_id,
    'x-idempotency-key': d.chave_idempotencia,
  };
  if (n8nSecret.trim()) {
    const sig = await signHmacSha256Hex(n8nSecret, outboundJson);
    n8nHeaders['x-erp-signature'] = `sha256=${sig}`;
    n8nHeaders['x-n8n-secret'] = n8nSecret.trim();
  }

  try {
    const resp = await fetch(n8nWebhookUrl, {
      method: 'POST',
      headers: n8nHeaders,
      body: outboundJson,
    });
    const respText = await resp.text();
    let respJson: Record<string, unknown> = {};
    try { respJson = respText ? JSON.parse(respText) : {}; } catch { /* texto simples */ }

    if (!resp.ok) {
      const errMsg = `n8n respondeu HTTP ${resp.status}: ${respText.slice(0, 300)}`;
      await supabaseAdmin
        .from('comunicacao_mensagens')
        .update({ status: 'erro', erro_detalhe: errMsg })
        .eq('id', filaRes.mensagem_id);
      return jsonResponse({
        ok: false,
        mensagem_id: filaRes.mensagem_id,
        status: 'erro',
        erro: 'O motor n8n recusou o envio.',
        orientacao: errMsg,
      }, 502);
    }

    const execId = respJson.executionId || respJson.n8n_execution_id || null;
    await supabaseAdmin
      .from('comunicacao_mensagens')
      .update({
        status: 'enviado',
        enviado_em: new Date().toISOString(),
        n8n_execution_id: execId ? String(execId) : null,
      })
      .eq('id', filaRes.mensagem_id);

    return jsonResponse({
      ok: true,
      duplicado: false,
      mensagem_id: filaRes.mensagem_id,
      status: 'enviado',
      n8n_execution_id: execId ? String(execId) : null,
    });
  } catch (err) {
    const errMsg = err instanceof Error ? err.message : String(err);
    await supabaseAdmin
      .from('comunicacao_mensagens')
      .update({ status: 'erro', erro_detalhe: `Falha de rede ao chamar n8n: ${errMsg}` })
      .eq('id', filaRes.mensagem_id);

    return jsonResponse({
      ok: false,
      mensagem_id: filaRes.mensagem_id,
      status: 'erro',
      erro: 'Não foi possível alcançar o servidor n8n.',
      orientacao: 'Verifique se o n8n está ativo e acessível pela rede do servidor.',
    }, 502);
  }
});
