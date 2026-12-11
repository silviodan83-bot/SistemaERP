// Funções puras da Edge Function n8n-webhook (assinatura HMAC, validação e renderização).
// Sem dependências externas para permitir testes em Deno e Node.

export const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const CANAIS_DISPARO = new Set(['whatsapp', 'email']);
export const STATUS_CALLBACK = new Set(['enviado', 'entregue', 'erro']);

export function timingSafeEqualStr(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  if (ab.length !== bb.length) return false;
  let diff = 0;
  for (let i = 0; i < ab.length; i++) {
    diff |= ab[i] ^ bb[i];
  }
  return diff === 0;
}

export async function signHmacSha256Hex(secret: string, payload: string): Promise<string> {
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey(
    'raw',
    enc.encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = await crypto.subtle.sign('HMAC', key, enc.encode(payload));
  return Array.from(new Uint8Array(sig))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

export async function verifyCallbackAuth(
  secret: string | undefined,
  rawBody: string,
  signatureHeader: string | null,
  secretHeader: string | null,
): Promise<{ ok: boolean; reason?: string }> {
  if (!secret || !secret.trim()) {
    return { ok: false, reason: 'N8N_WEBHOOK_SECRET não configurado no servidor.' };
  }
  if (signatureHeader) {
    const cleanSig = signatureHeader.replace(/^sha256=/i, '').trim().toLowerCase();
    const expected = await signHmacSha256Hex(secret, rawBody);
    if (timingSafeEqualStr(cleanSig, expected)) {
      return { ok: true };
    }
    return { ok: false, reason: 'Assinatura HMAC inválida.' };
  }
  if (secretHeader) {
    if (timingSafeEqualStr(secretHeader.trim(), secret.trim())) {
      return { ok: true };
    }
    return { ok: false, reason: 'Segredo do webhook inválido.' };
  }
  return { ok: false, reason: 'Cabeçalho de assinatura ausente.' };
}

export interface DispatchInput {
  empresa_id?: unknown;
  organization_id?: unknown;
  canal?: unknown;
  destinatario?: unknown;
  assunto?: unknown;
  conteudo?: unknown;
  chave_idempotencia?: unknown;
  modelo_id?: unknown;
  cliente_id?: unknown;
  oportunidade_id?: unknown;
  payload_meta?: unknown;
}

export function validateDispatchPayload(body: DispatchInput, headerEmpresaId?: string | null) {
  const empRaw = String(body.empresa_id || body.organization_id || headerEmpresaId || '').trim();
  if (!UUID_RE.test(empRaw)) {
    return { ok: false as const, error: 'Identificador da empresa (empresa_id) inválido.' };
  }

  const canal = String(body.canal || '').trim().toLowerCase();
  if (!CANAIS_DISPARO.has(canal)) {
    return { ok: false as const, error: 'Canal inválido. Escolha WhatsApp ou E-mail.' };
  }

  const destinatario = String(body.destinatario || '').trim();
  if (!destinatario) {
    return { ok: false as const, error: 'Informe o destinatário da mensagem.' };
  }

  const conteudo = String(body.conteudo || '').trim();
  if (!conteudo) {
    return { ok: false as const, error: 'Informe o conteúdo da mensagem.' };
  }

  const chaveIdempotencia = String(body.chave_idempotencia || '').trim();
  if (!chaveIdempotencia) {
    return { ok: false as const, error: 'Informe a chave de idempotência para evitar envios duplicados.' };
  }

  const optUuid = (v: unknown) => {
    const s = String(v || '').trim();
    return s && UUID_RE.test(s) ? s : null;
  };

  return {
    ok: true as const,
    data: {
      empresa_id: empRaw,
      canal: canal as 'whatsapp' | 'email',
      destinatario,
      assunto: body.assunto ? String(body.assunto).trim() : null,
      conteudo,
      chave_idempotencia: chaveIdempotencia,
      modelo_id: optUuid(body.modelo_id),
      cliente_id: optUuid(body.cliente_id),
      oportunidade_id: optUuid(body.oportunidade_id),
      payload_meta: (body.payload_meta && typeof body.payload_meta === 'object' && !Array.isArray(body.payload_meta))
        ? body.payload_meta as Record<string, unknown>
        : {},
    },
  };
}

export interface CallbackInput {
  mensagem_id?: unknown;
  empresa_id?: unknown;
  organization_id?: unknown;
  chave_idempotencia?: unknown;
  status?: unknown;
  erro_detalhe?: unknown;
  n8n_execution_id?: unknown;
}

export function validateCallbackPayload(body: CallbackInput) {
  const empRaw = String(body.organization_id || body.empresa_id || '').trim();
  if (!UUID_RE.test(empRaw)) {
    return { ok: false as const, error: 'organization_id/empresa_id inválido no callback.' };
  }

  const status = String(body.status || '').trim().toLowerCase();
  if (!STATUS_CALLBACK.has(status)) {
    return { ok: false as const, error: 'Status de callback inválido. Use enviado, entregue ou erro.' };
  }

  const msgIdRaw = String(body.mensagem_id || '').trim();
  const chaveRaw = String(body.chave_idempotencia || '').trim();
  if (!UUID_RE.test(msgIdRaw) && !chaveRaw) {
    return { ok: false as const, error: 'Informe mensagem_id ou chave_idempotencia.' };
  }

  return {
    ok: true as const,
    data: {
      empresa_id: empRaw,
      mensagem_id: UUID_RE.test(msgIdRaw) ? msgIdRaw : null,
      chave_idempotencia: chaveRaw || null,
      status: status as 'enviado' | 'entregue' | 'erro',
      erro_detalhe: body.erro_detalhe ? String(body.erro_detalhe).slice(0, 1000) : null,
      n8n_execution_id: body.n8n_execution_id ? String(body.n8n_execution_id).slice(0, 200) : null,
    },
  };
}
