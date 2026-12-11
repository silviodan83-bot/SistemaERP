// app.js — shell único do ERP (HTML/JS puro, ES modules).
// Contrato (PLANO.md §3): exporta supabase, sessao, registrarTela(id,{titulo,papeis,render}), fmt.*, estado.*
import { createClient } from 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm';
import { SUPABASE_URL, SUPABASE_ANON_KEY } from './assets/config.js';

export const PAPEIS = ['admin', 'financeiro', 'vendedor', 'estoquista', 'comprador'];
const PAPEL_EQUIV = { dono: 'admin', gerente: 'admin', estoque: 'estoquista' };
export const normalizarPapel = (p) => PAPEL_EQUIV[p] || p;

export const supabase = (SUPABASE_URL && SUPABASE_ANON_KEY)
  ? createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
      global: {
        fetch: (url, opts = {}) => {
          const headers = new Headers(opts.headers || {});
          const emp = sessao.empresaId || (typeof localStorage !== 'undefined' && localStorage.getItem('empresa_id'));
          if (emp) headers.set('x-empresa-id', emp);
          return fetch(url, { ...opts, headers });
        },
      },
    })
  : null;

/** Sessão atual: preenchida por iniciar(). papeis = papéis do usuário na empresa ativa. */
export const sessao = { usuario: null, empresaId: null, empresaNome: '', papeis: [], empresas: [] };

const ouvintesEmpresa = new Set();
/** Registra callback chamado sempre que a empresa ativa muda (trocarEmpresa / onboarding / cross-tab). */
export function aoTrocarEmpresa(fn) {
  ouvintesEmpresa.add(fn);
  return () => ouvintesEmpresa.delete(fn);
}

// ---------- Validação e formatos brasileiros ----------
const brl = new Intl.NumberFormat('pt-BR', { style: 'currency', currency: 'BRL' });
const num = new Intl.NumberFormat('pt-BR');
const so = (v) => String(v ?? '').replace(/\D/g, '');

export function validarCPF(cpf) {
  const limpo = so(cpf);
  if (limpo.length !== 11 || /^(\d)\1{10}$/.test(limpo)) return false;
  let soma = 0;
  for (let i = 0; i < 9; i++) soma += parseInt(limpo.charAt(i), 10) * (10 - i);
  let resto = (soma * 10) % 11;
  if (resto === 10 || resto === 11) resto = 0;
  if (resto !== parseInt(limpo.charAt(9), 10)) return false;
  soma = 0;
  for (let i = 0; i < 10; i++) soma += parseInt(limpo.charAt(i), 10) * (11 - i);
  resto = (soma * 10) % 11;
  if (resto === 10 || resto === 11) resto = 0;
  return resto === parseInt(limpo.charAt(10), 10);
}

export function validarCNPJ(cnpj) {
  const limpo = so(cnpj);
  if (limpo.length !== 14 || /^(\d)\1{13}$/.test(limpo)) return false;
  const calc = (tam) => {
    let soma = 0, pos = tam - 7;
    for (let i = tam; i >= 1; i--) {
      soma += parseInt(limpo.charAt(tam - i), 10) * pos--;
      if (pos < 2) pos = 9;
    }
    const r = soma % 11;
    return r < 2 ? 0 : 11 - r;
  };
  return calc(12) === parseInt(limpo.charAt(12), 10) && calc(13) === parseInt(limpo.charAt(13), 10);
}

export function validarDocumentoBR(doc) {
  const limpo = so(doc);
  if (limpo.length === 11) return validarCPF(limpo);
  if (limpo.length === 14) return validarCNPJ(limpo);
  return false;
}
const semNumero = (v) => v === null || v === undefined || (typeof v === 'string' && v.trim() === '') || Number.isNaN(Number(v));
export const fmt = {
  /** R$ 1.234,56 — sem valor real devolve "R$ — — —" (nunca inventa número). */
  brl: (v) => semNumero(v) ? 'R$ — — —' : brl.format(Number(v)),
  /** Valor com sinal: + R$ 10,00 / − R$ 5,00 */
  brlSinal: (v) => semNumero(v) ? 'R$ — — —'
    : (Number(v) < 0 ? '− ' : '+ ') + brl.format(Math.abs(Number(v))),
  numero: (v) => semNumero(v) ? '—' : num.format(Number(v)),
  data: (v) => {
    if (!v) return '—';
    const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(v));
    if (m) return `${m[3]}/${m[2]}/${m[1]}`;
    const d = new Date(v); return isNaN(d) ? '—' : d.toLocaleDateString('pt-BR');
  },
  cpf: (v) => so(v).replace(/^(\d{3})(\d{3})(\d{3})(\d{2})$/, '$1.$2.$3-$4'),
  cnpj: (v) => so(v).replace(/^(\d{2})(\d{3})(\d{3})(\d{4})(\d{2})$/, '$1.$2.$3/$4-$5'),
  documento: (v) => so(v).length === 14 ? fmt.cnpj(v) : fmt.cpf(v),
  cep: (v) => so(v).replace(/^(\d{5})(\d{3})$/, '$1-$2'),
  /** Converte "1.234,56" ou "− R$ 8.960,50" em número (ou null). */
  lerBRL: (t) => {
    const s = String(t ?? '').replace(/−/g, '-').replace(/[^\d,-]/g, '').replace(',', '.');
    return s === '' || s === '-' || Number.isNaN(Number(s)) ? null : Number(s);
  },
};

// ---------- Utilidades DOM ----------
export const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

/** HTML de status com ícone + texto. tipo: ok | alerta | erro | info */
export const status = (tipo, texto) => `<span class="status status-${esc(tipo)}">${esc(texto)}</span>`;

/** Estados da tela. Todos devolvem HTML seguro. */
export const estado = {
  carregando: (msg = 'Carregando') => `<p class="carregando" role="status" aria-live="polite">${esc(msg)}</p>`,
  vazio: (titulo, orientacao = '') => `<div class="estado" role="status"><strong>${esc(titulo)}</strong>${esc(orientacao)}</div>`,
  erro: (titulo, oQueFazer = 'Tente de novo em instantes.') => `<div class="estado estado-erro" role="alert"><strong>${esc(titulo)}</strong>${esc(oQueFazer)}</div>`,
  sucesso: (msg) => `<div class="estado estado-sucesso" role="status">${esc(msg)}</div>`,
};

/** Traduz erros do Supabase/Postgres para frases do tom de voz (diz o que houve e o que fazer). */
export function mensagemErro(e) {
  const c = e?.code || '';
  if (c === '42501' || /permission|row-level/i.test(e?.message || '')) return ['Você não tem permissão para esta ação.', 'Peça acesso ao administrador da empresa.'];
  if (c === '23505') return ['Este registro já existe.', 'Confira os dados e tente com outro valor.'];
  if (c === '23503') return ['Este registro está em uso.', 'Remova os vínculos antes de continuar.'];
  if (c === 'P0001' && e?.message) return [e.message, 'Corrija e tente de novo.'];
  if (/fetch|network/i.test(e?.message || '')) return ['Sem conexão com o servidor.', 'Verifique a internet e tente de novo.'];
  return ['Não foi possível concluir.', 'Tente de novo. Se continuar, avise o suporte.'];
}

// ---------- Registro de telas e menu por papel ----------
const telas = new Map();
/** registrarTela('clientes', { titulo:'Clientes', papeis:['admin','vendedor'], grupo:'Cadastros', render: async (el) => {...} }) */
export function registrarTela(id, def) {
  if (!def?.titulo || typeof def.render !== 'function') throw new Error(`Tela ${id}: titulo e render são obrigatórios`);
  telas.set(id, { papeis: [], grupo: '', ...def, id });
  if (sessao.usuario) { montarMenu(); if (rotaAtual() === id) abrir(id); }
}
export const podeVer = (def) => !def.papeis?.length || sessao.papeis.includes('admin') || def.papeis.some((p) => sessao.papeis.includes(p));

const rotaAtual = () => decodeURIComponent(location.hash.replace(/^#\/?/, '')) || 'inicio';

function montarMenu() {
  const nav = document.getElementById('menu-telas');
  if (!nav) return;
  const visiveis = [...telas.values()].filter(podeVer);
  const grupos = {};
  visiveis.forEach((t) => (grupos[t.grupo] ||= []).push(t));
  const atual = rotaAtual();
  nav.innerHTML = Object.entries(grupos).map(([g, lista]) =>
    (g ? `<h2 class="sr-only">${esc(g)}</h2><p style="font-size:var(--tam-xs);text-transform:uppercase;opacity:.8;margin:var(--esp-3) 0 var(--esp-1)">${esc(g)}</p>` : '') +
    `<ul>${lista.map((t) => `<li><a href="#/${esc(t.id)}"${t.id === atual ? ' aria-current="page"' : ''}>${esc(t.titulo)}</a></li>`).join('')}</ul>`
  ).join('');
}

async function abrir(id) {
  const main = document.getElementById('conteudo');
  if (!main) return;
  const def = telas.get(id);
  montarMenu();
  if (!def) { main.innerHTML = estado.vazio('Página não encontrada.', 'Escolha uma opção no menu.'); return; }
  if (!podeVer(def)) { main.innerHTML = estado.erro('Você não tem acesso a esta tela.', 'Peça acesso ao administrador da empresa.'); return; }
  document.title = `${def.titulo} · Simples`;
  main.innerHTML = `<h1 tabindex="-1" id="titulo-tela">${esc(def.titulo)}</h1><div id="corpo-tela">${estado.carregando()}</div>`;
  main.querySelector('#titulo-tela').focus();
  const corpo = main.querySelector('#corpo-tela');
  try { corpo.innerHTML = ''; await def.render(corpo, { sessao, supabase }); }
  catch (e) { console.error(e); const [t, f] = mensagemErro(e); corpo.innerHTML = estado.erro(t, f); }
}

// Tela inicial padrão: consulta apenas dados reais da empresa ativa; sem dado, mostra orientação e "R$ — — —".
async function carregarResumoInicio() {
  if (!supabase || !sessao.empresaId) return null;
  const emp = sessao.empresaId;
  const hoje = new Date();
  const d30 = new Date(hoje.getTime() + 30 * 86400000);
  const iso = (d) => d.toISOString().slice(0, 10);
  const hojeStr = iso(hoje);
  const d30Str = iso(d30);

  // Prioriza vw_fluxo_caixa (P3, se migrada) ou parcelas (P3) ou titulos (F3/F4) — nunca inventa números.
  const fc = await supabase.from('vw_fluxo_caixa').select('*').eq('empresa_id', emp);
  if (!fc.error && Array.isArray(fc.data) && fc.data.length > 0) {
    const row = fc.data[0];
    if ('saldo_previsto_30d' in row || 'receber_30d' in row || 'pagar_30d' in row) {
      const rec = row.receber_30d ?? null;
      const pag = row.pagar_30d ?? null;
      const sal = row.saldo_previsto_30d ?? ((rec !== null && pag !== null) ? Number(rec) - Number(pag) : null);
      const tem = rec !== null || pag !== null || sal !== null;
      return { total: tem ? 1 : 0, receber30: rec, pagar30: pag, saldo30: sal, vencidos: Number(row.vencidos || 0) };
    }
  }

  const parc = await supabase.from('parcelas')
    .select('valor, status, vencimento, titulos!inner(tipo, empresa_id)')
    .eq('empresa_id', emp);
  if (!parc.error && Array.isArray(parc.data)) {
    const abertas = parc.data.filter((p) => p.status === 'aberto' || p.status === 'pendente' || p.status === 'parcial');
    return resumirTitulos(
      abertas.filter((p) => p.titulos?.tipo === 'receber'),
      abertas.filter((p) => p.titulos?.tipo === 'pagar'),
      hojeStr,
      d30Str
    );
  }

  const [cr, cp] = await Promise.all([
    supabase.from('contas_receber').select('valor, status, vencimento').eq('empresa_id', emp),
    supabase.from('contas_pagar').select('valor, status, vencimento').eq('empresa_id', emp),
  ]);
  if (!cr.error && !cp.error) {
    const abertosR = (cr.data || []).filter((t) => t.status === 'aberto' || t.status === 'pendente');
    const abertosP = (cp.data || []).filter((t) => t.status === 'aberto' || t.status === 'pendente');
    return resumirTitulos(abertosR, abertosP, hojeStr, d30Str);
  }

  const { data, error } = await supabase.from('titulos')
    .select('tipo, valor, status, vencimento')
    .eq('empresa_id', emp)
    .eq('status', 'aberto');
  if (error || !data) return null;
  return resumirTitulos(
    data.filter((t) => t.tipo === 'receber'),
    data.filter((t) => t.tipo === 'pagar'),
    hojeStr,
    d30Str
  );
}

function resumirTitulos(receber, pagar, hojeStr, d30Str) {
  if (!receber.length && !pagar.length) return { total: 0, receber30: null, pagar30: null, saldo30: null, vencidos: 0 };
  const soma = (arr) => arr.reduce((acc, r) => acc + Number(r.valor || 0), 0);
  const ate30 = (arr) => arr.filter((r) => !r.vencimento || String(r.vencimento).slice(0, 10) <= d30Str);
  const rec30 = soma(ate30(receber));
  const pag30 = soma(ate30(pagar));
  const vencidos = [...receber, ...pagar].filter((r) => r.vencimento && String(r.vencimento).slice(0, 10) < hojeStr).length;
  return { total: receber.length + pagar.length, receber30: rec30, pagar30: pag30, saldo30: rec30 - pag30, vencidos };
}

registrarTela('inicio', {
  titulo: 'Início', papeis: [],
  render: async (el) => {
    const podeFin = sessao.papeis.includes('admin') || sessao.papeis.includes('financeiro') || sessao.papeis.includes('vendedor');
    const resumo = podeFin ? await carregarResumoInicio() : null;
    const temDados = resumo && resumo.total > 0;
    const soVendedor = !sessao.papeis.includes('admin') && !sessao.papeis.includes('financeiro') && sessao.papeis.includes('vendedor');
    const saldoVal = temDados && !soVendedor ? resumo.saldo30 : null;
    el.innerHTML = `
      <div class="grade-campos">
        <section class="card indicador" aria-labelledby="ind-saldo">
          <h2 id="ind-saldo">Saldo previsto em 30 dias</h2>
          <p class="valor">${saldoVal === null ? fmt.brl(null) : fmt.brlSinal(saldoVal)}</p>
          <p>${saldoVal === null ? 'Cadastre contas a pagar e a receber para ver a previsão.' : 'Calculado a partir dos títulos em aberto até os próximos 30 dias.'}</p>
        </section>
        <section class="card indicador" aria-labelledby="ind-rec">
          <h2 id="ind-rec">A receber (30 dias)</h2>
          <p class="valor">${temDados ? fmt.brl(resumo.receber30) : fmt.brl(null)}</p>
          <p>${temDados ? 'Títulos a receber em aberto no período.' : 'Nenhum título a receber em aberto.'}</p>
        </section>
        <section class="card indicador" aria-labelledby="ind-pag">
          <h2 id="ind-pag">A pagar (30 dias)</h2>
          <p class="valor">${temDados && !soVendedor ? fmt.brl(resumo.pagar30) : fmt.brl(null)}</p>
          <p>${soVendedor ? 'Visível para perfis Financeiro e Administração.' : (temDados ? 'Títulos a pagar em aberto no período.' : 'Nenhum título a pagar em aberto.')}</p>
        </section>
      </div>
      ${temDados && resumo.vencidos > 0 ? `<div class="card">${status('erro', `${resumo.vencidos} título(s) vencido(s)`)} <span style="margin-left:var(--esp-2)">Confira os lançamentos em aberto para regularizar o caixa.</span></div>` : ''}`;
  },
});

// ---------- Sessão e papéis ----------
/** Lê papéis do usuário na(s) empresa(s). Tabela membros (user_id, empresa_id, papel, ativo). */
async function carregarPapeis() {
  const { data, error } = await supabase.from('membros')
    .select('empresa_id, papel, ativo, empresas(nome, ativo)')
    .eq('user_id', sessao.usuario.id)
    .eq('ativo', true);
  if (error) throw error;
  const ativos = (data || []).filter((r) => r.empresas?.ativo !== false);
  let padraoId = null;
  const rp = await supabase.from('perfis').select('empresa_padrao_id').eq('id', sessao.usuario.id).maybeSingle();
  if (!rp.error && rp.data?.empresa_padrao_id) padraoId = rp.data.empresa_padrao_id;
  const salva = localStorage.getItem('empresa_id');
  const empresaId = ativos.find((r) => r.empresa_id === salva)?.empresa_id
    || ativos.find((r) => r.empresa_id === padraoId)?.empresa_id
    || ativos[0]?.empresa_id
    || null;
  sessao.empresaId = empresaId;
  if (empresaId) {
    localStorage.setItem('empresa_id', empresaId);
  } else {
    localStorage.removeItem('empresa_id');
  }
  sessao.empresaNome = ativos.find((r) => r.empresa_id === empresaId)?.empresas?.nome || '';
  sessao.papeis = [...new Set(
    ativos
      .filter((r) => r.empresa_id === empresaId)
      .map((r) => normalizarPapel(r.papel))
      .filter((p) => PAPEIS.includes(p))
  )];
  sessao.empresas = [];
  const vistas = new Set();
  for (const r of ativos) {
    if (!vistas.has(r.empresa_id)) {
      vistas.add(r.empresa_id);
      sessao.empresas.push({ id: r.empresa_id, nome: r.empresas?.nome || r.empresa_id });
    }
  }
}

function renderizarEmpresaTopo() {
  const elEmpresa = document.getElementById('empresa-nome');
  if (!elEmpresa) return;
  if (sessao.empresas && sessao.empresas.length > 1) {
    const sel = elEmpresa.querySelector('#seletor-empresa');
    if (sel) {
      sel.value = sessao.empresaId || '';
    } else {
      elEmpresa.innerHTML = `<label for="seletor-empresa" class="sr-only">Empresa ativa</label><select id="seletor-empresa">${
        sessao.empresas.map((e) => `<option value="${esc(e.id)}"${e.id === sessao.empresaId ? ' selected' : ''}>${esc(e.nome)}</option>`).join('')
      }</select>`;
      elEmpresa.querySelector('#seletor-empresa').addEventListener('change', (ev) => trocarEmpresa(ev.target.value));
    }
  } else {
    elEmpresa.textContent = sessao.empresaNome || 'Sem empresa vinculada';
  }
}

function notificarEmpresa() {
  ouvintesEmpresa.forEach((fn) => { try { fn(sessao.empresaId, sessao); } catch (e) { console.error(e); } });
}

export async function trocarEmpresa(empresaId) {
  localStorage.setItem('empresa_id', empresaId);
  if (supabase && sessao.usuario && empresaId) {
    await supabase.from('perfis').update({ empresa_padrao_id: empresaId }).eq('id', sessao.usuario.id);
  }
  await carregarPapeis();
  renderizarEmpresaTopo();
  montarMenu();
  notificarEmpresa();
  abrir(rotaAtual());
}

function renderizarOnboarding(main) {
  main.innerHTML = `
    <h1 tabindex="-1" id="titulo-onboarding">Comece sua empresa</h1>
    <section class="card" aria-labelledby="sub-criar">
      <h2 id="sub-criar">Criar primeira empresa</h2>
      <p>Cadastre os dados básicos para ativar seu ambiente com isolamento completo.</p>
      <div id="aviso-onboarding" aria-live="polite"></div>
      <form id="form-onboarding" novalidate>
        <div class="grade-campos">
          <div class="campo">
            <label for="onb-nome">Nome da empresa *</label>
            <input id="onb-nome" type="text" required placeholder="Ex.: Metalúrgica Alfa Ltda">
          </div>
          <div class="campo">
            <label for="onb-cnpj">CNPJ (opcional)</label>
            <input id="onb-cnpj" type="text" inputmode="numeric" placeholder="00.000.000/0000-00">
          </div>
        </div>
        <div class="campo">
          <label for="onb-endereco">Endereço (opcional)</label>
          <input id="onb-endereco" type="text" placeholder="Rua, número, bairro, cidade - UF">
        </div>
        <div class="acoes">
          <button type="submit" class="btn" id="btn-criar-emp">Criar empresa</button>
        </div>
      </form>
    </section>
    <section class="card" aria-labelledby="sub-convite">
      <h2 id="sub-convite">Aguardando convite de outra empresa?</h2>
      <p>Informe seu e-mail (<strong>${esc(sessao.usuario?.email || '')}</strong>) ou identificador de usuário (<code>${esc(sessao.usuario?.id || '')}</code>) ao administrador da empresa e atualize a página após a liberação.</p>
      <div class="acoes">
        <button type="button" class="btn btn-sec" id="btn-recarregar-vinculo">Verificar vínculo</button>
      </div>
    </section>`;
  main.querySelector('#titulo-onboarding').focus();
  main.querySelector('#btn-recarregar-vinculo').addEventListener('click', () => location.reload());
  const form = main.querySelector('#form-onboarding');
  const aviso = main.querySelector('#aviso-onboarding');
  const btn = main.querySelector('#btn-criar-emp');
  form.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const nome = main.querySelector('#onb-nome').value.trim();
    const cnpjRaw = main.querySelector('#onb-cnpj').value.trim();
    const endereco = main.querySelector('#onb-endereco').value.trim();
    if (!nome) {
      aviso.innerHTML = estado.erro('Informe o nome da empresa.', 'Preencha o campo obrigatório e tente de novo.');
      return;
    }
    const cnpjLimpo = cnpjRaw.replace(/\D/g, '');
    if (cnpjRaw && !validarCNPJ(cnpjLimpo)) {
      aviso.innerHTML = estado.erro('CNPJ inválido.', 'Confira os 14 dígitos do CNPJ ou deixe o campo em branco.');
      return;
    }
    btn.disabled = true;
    btn.classList.add('carregando');
    const { data: novaId, error } = await supabase.rpc('criar_empresa', {
      p_nome: nome,
      p_cnpj: cnpjLimpo ? fmt.cnpj(cnpjLimpo) : null,
      p_endereco: endereco || null,
    });
    btn.disabled = false;
    btn.classList.remove('carregando');
    if (error) {
      const [t, f] = mensagemErro(error);
      aviso.innerHTML = estado.erro(t, f);
      return;
    }
    if (novaId) localStorage.setItem('empresa_id', novaId);
    await carregarPapeis();
    renderizarEmpresaTopo();
    montarMenu();
    notificarEmpresa();
    abrir(rotaAtual());
  });
}

export async function sair() {
  if (supabase) await supabase.auth.signOut();
  localStorage.removeItem('empresa_id');
  location.replace('login.html');
}

let ouvintesGlobaisAtivos = false;

/** Ponto de entrada do index.html */
export async function iniciar() {
  const main = document.getElementById('conteudo');
  if (!supabase) { main.innerHTML = estado.erro('Sistema sem configuração de servidor.', 'Preencha SUPABASE_URL e SUPABASE_ANON_KEY em assets/config.js.'); return; }
  main.innerHTML = estado.carregando('Abrindo sua empresa');
  const { data: { session } } = await supabase.auth.getSession();
  if (!session) { location.replace('login.html'); return; }
  sessao.usuario = session.user;
  supabase.auth.onAuthStateChange((ev) => { if (ev === 'SIGNED_OUT') location.replace('login.html'); });
  try { await carregarPapeis(); }
  catch (e) { const [t, f] = mensagemErro(e); main.innerHTML = estado.erro(t, f); return; }
  document.getElementById('usuario-nome').textContent = session.user.email;
  renderizarEmpresaTopo();
  if (!ouvintesGlobaisAtivos) {
    document.getElementById('btn-sair').addEventListener('click', sair);
    window.addEventListener('hashchange', () => { if (sessao.empresaId) abrir(rotaAtual()); });
    window.addEventListener('storage', async (ev) => {
      if (ev.key === 'empresa_id' && ev.newValue && ev.newValue !== sessao.empresaId) {
        await carregarPapeis();
        renderizarEmpresaTopo();
        montarMenu();
        notificarEmpresa();
        if (sessao.empresaId) abrir(rotaAtual());
      }
    });
    ouvintesGlobaisAtivos = true;
  }
  if (!sessao.empresaId) { renderizarOnboarding(main); return; }
  montarMenu();
  abrir(rotaAtual());
}
