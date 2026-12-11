// public/telas/cadastros/index.js — Pacote P5: Clientes, Fornecedores, Produtos e Serviços (F1)
import {
  registrarTela,
   fmt,
  esc,
  status,
  estado,
  mensagemErro,
  validarDocumentoBR,
} from '../../app.js';

const TAM_PAGINA = 10;

// ---------- Helpers puros (exportados para testes automatizados) ----------
export const soDigitos = (v) => String(v ?? '').replace(/\D/g, '');

export function lerDecimalBR(valor) {
  if (typeof valor === 'number') return Number.isFinite(valor) ? valor : null;
  const texto = String(valor ?? '').trim();
  if (!texto) return null;
  // Se contém vírgula, trata ponto como milhar e vírgula como decimal (formato pt-BR)
  const normalizado = texto.includes(',')
    ? texto.replace(/[^\d,-]/g, '').replace(',', '.')
    : texto.replace(/[^\d.-]/g, '');
  if (!normalizado || normalizado === '-' || normalizado === '.') return null;
  const n = Number(normalizado);
  return Number.isFinite(n) ? n : null;
}

export const temAlgumPapel = (papeisUsuario = [], permitidos = []) =>
  papeisUsuario.includes('admin') || permitidos.some((p) => papeisUsuario.includes(p));

/** F1 RLS: clientes inseridos/editados por dono, gerente (admin) e vendedor. */
export const podeEditarClientes = (papeis = []) => temAlgumPapel(papeis, ['vendedor']);

/** F1 RLS + F0 tem_papel: fornecedores, categorias e produtos gerenciados por admin, estoquista e comprador. */
export const podeGerenciarCatalogo = (papeis = []) => temAlgumPapel(papeis, ['estoquista', 'comprador']);

/** F1 sigilo comercial: custo médio oculto para vendedor puro. */
export const podeVerCustoMedio = (papeis = []) =>
  temAlgumPapel(papeis, ['estoquista', 'comprador', 'financeiro']);

export function validarCadastroPessoa({ nome, documento, email }) {
  const nomeLimpo = String(nome ?? '').trim();
  if (!nomeLimpo) {
    return { ok: false, erro: ['Informe o nome ou razão social.', 'Preencha o campo obrigatório e salve novamente.'] };
  }
  const docLimpo = soDigitos(documento);
  if (!validarDocumentoBR(docLimpo)) {
    return { ok: false, erro: ['CPF ou CNPJ inválido.', 'Confira os dígitos do documento e tente de novo.'] };
  }
  const emailLimpo = String(email ?? '').trim();
  if (emailLimpo && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(emailLimpo)) {
    return { ok: false, erro: ['E-mail inválido.', 'Digite um endereço no formato nome@empresa.com.br.'] };
  }
  return {
    ok: true,
    dados: {
      nome: nomeLimpo,
      documento: docLimpo,
      email: emailLimpo || null,
    },
  };
}

export function validarCadastroProduto({ sku, nome, tipo, unidade, preco_venda, estoque_minimo, categoria_id }) {
  const skuLimpo = String(sku ?? '').trim().toUpperCase();
  if (!skuLimpo) {
    return { ok: false, erro: ['Informe o código SKU do item.', 'Defina um código único por empresa e salve novamente.'] };
  }
  const nomeLimpo = String(nome ?? '').trim();
  if (!nomeLimpo) {
    return { ok: false, erro: ['Informe o nome do produto ou serviço.', 'Preencha a descrição principal do item.'] };
  }
  if (!['produto', 'servico'].includes(tipo)) {
    return { ok: false, erro: ['Tipo de item inválido.', 'Escolha Produto ou Serviço.'] };
  }
  const unidadeLimpa = String(unidade ?? '').trim().toUpperCase() || (tipo === 'servico' ? 'SV' : 'UN');
  const preco = lerDecimalBR(preco_venda);
  if (preco === null || preco < 0) {
    return { ok: false, erro: ['Preço de venda inválido.', 'Informe um valor maior ou igual a zero.'] };
  }
  const estMin = tipo === 'servico' ? 0 : (lerDecimalBR(estoque_minimo) ?? 0);
  if (estMin < 0) {
    return { ok: false, erro: ['Estoque mínimo inválido.', 'Informe uma quantidade maior ou igual a zero.'] };
  }
  return {
    ok: true,
    dados: {
      sku: skuLimpo,
      nome: nomeLimpo,
      tipo,
      unidade: unidadeLimpa,
      preco_venda: Math.round(preco * 100) / 100,
      estoque_minimo: Math.round(estMin * 100) / 100,
      categoria_id: categoria_id ? String(categoria_id).trim() || null : null,
    },
  };
}

function paginar(lista, pagina) {
  const totalPaginas = Math.max(1, Math.ceil(lista.length / TAM_PAGINA));
  const pag = Math.min(Math.max(1, pagina), totalPaginas);
  const inicio = (pag - 1) * TAM_PAGINA;
  return {
    itens: lista.slice(inicio, inicio + TAM_PAGINA),
    pagina: pag,
    totalPaginas,
    total: lista.length,
  };
}

function htmlPaginacao(idPrefixo, pagInfo) {
  if (pagInfo.total <= TAM_PAGINA) return '';
  return `<div class="acoes" style="justify-content:space-between;margin-top:var(--esp-4)">
    <button type="button" class="btn btn-sec" id="${idPrefixo}-ant"${pagInfo.pagina <= 1 ? ' disabled' : ''}>Anterior</button>
    <span style="font-size:var(--tam-sm);color:var(--cor-texto-suave)">Página ${pagInfo.pagina} de ${pagInfo.totalPaginas} (${fmt.numero(pagInfo.total)} registros)</span>
    <button type="button" class="btn btn-sec" id="${idPrefixo}-prox"${pagInfo.pagina >= pagInfo.totalPaginas ? ' disabled' : ''}>Próxima</button>
  </div>`;
}

// ============================================================================
// 1. TELA: CLIENTES
// ============================================================================
export async function renderClientes(el, { sessao, supabase }) {
  const podeEditar = podeEditarClientes(sessao.papeis);
  let registros = [];
  let editandoId = null;
  let busca = '';
  let mostrarInativos = false;
  let pagina = 1;

  el.innerHTML = `
    <div id="cli-aviso" aria-live="polite" style="margin-bottom:var(--esp-3)"></div>
    ${podeEditar ? `
    <section class="card" aria-labelledby="cli-form-titulo">
      <h2 id="cli-form-titulo">Novo cliente</h2>
      <form id="cli-form" novalidate>
        <div class="grade-campos">
          <div class="campo">
            <label for="cli-nome">Nome completo ou razão social *</label>
            <input type="text" id="cli-nome" required autocomplete="organization">
          </div>
          <div class="campo">
            <label for="cli-doc">CPF ou CNPJ *</label>
            <input type="text" id="cli-doc" required inputmode="numeric" placeholder="000.000.000-00 ou 00.000.000/0000-00">
          </div>
          <div class="campo">
            <label for="cli-tel">Telefone</label>
            <input type="tel" id="cli-tel" placeholder="(11) 99999-0000">
          </div>
          <div class="campo">
            <label for="cli-email">E-mail</label>
            <input type="email" id="cli-email" placeholder="financeiro@cliente.com.br">
          </div>
          <div class="campo">
            <label for="cli-cidade">Cidade / UF</label>
            <input type="text" id="cli-cidade" placeholder="São Paulo - SP">
          </div>
        </div>
        <div class="acoes">
          <button type="submit" class="btn" id="cli-salvar">Salvar cliente</button>
          <button type="button" class="btn btn-sec" id="cli-cancelar" hidden>Cancelar edição</button>
        </div>
      </form>
    </section>` : ''}

    <section class="card" aria-labelledby="cli-lista-titulo">
      <div class="acoes" style="justify-content:space-between;margin-bottom:var(--esp-4)">
        <h2 id="cli-lista-titulo" style="margin:0">Clientes cadastrados</h2>
      </div>
      <div class="grade-campos" style="margin-bottom:var(--esp-4);align-items:end">
        <div class="campo" style="margin-bottom:0">
          <label for="cli-busca">Buscar cliente</label>
          <input type="search" id="cli-busca" placeholder="Nome, CPF/CNPJ, e-mail ou cidade">
        </div>
        <div class="campo" style="margin-bottom:0">
          <label style="display:inline-flex;align-items:center;gap:var(--esp-2);cursor:pointer;margin:0">
            <input type="checkbox" id="cli-inativos" style="width:auto"> Mostrar inativos
          </label>
        </div>
      </div>
      <div id="cli-lista">${estado.carregando('Carregando clientes')}</div>
    </section>
  `;

  const elAviso = el.querySelector('#cli-aviso');
  const elLista = el.querySelector('#cli-lista');

  const avisar = (html) => { elAviso.innerHTML = html; };

  function limparFormulario() {
    if (!podeEditar) return;
    editandoId = null;
    el.querySelector('#cli-form').reset();
    el.querySelector('#cli-form-titulo').textContent = 'Novo cliente';
    el.querySelector('#cli-salvar').textContent = 'Salvar cliente';
    el.querySelector('#cli-cancelar').hidden = true;
  }

  function desenharLista() {
    const termo = busca.trim().toLowerCase();
    const termoDig = soDigitos(termo);
    const filtrados = registros.filter((c) => {
      if (!mostrarInativos && !c.ativo) return false;
      if (!termo) return true;
      return (
        (c.nome || '').toLowerCase().includes(termo) ||
        (c.cidade || '').toLowerCase().includes(termo) ||
        (c.email || '').toLowerCase().includes(termo) ||
        (termoDig && soDigitos(c.documento).includes(termoDig)) ||
        (c.documento || '').toLowerCase().includes(termo)
      );
    });

    if (registros.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhum cliente cadastrado ainda.',
        podeEditar
          ? 'Preencha os campos acima para cadastrar o primeiro cliente.'
          : 'Os clientes cadastrados pela equipe comercial aparecerão aqui.'
      );
      return;
    }

    if (filtrados.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhum cliente encontrado.',
        'Altere os termos da busca ou marque Mostrar inativos.'
      );
      return;
    }

    const pag = paginar(filtrados, pagina);
    pagina = pag.pagina;

    elLista.innerHTML = `
      <div style="overflow-x:auto">
        <table>
          <thead>
            <tr>
              <th>Nome</th>
              <th>CPF / CNPJ</th>
              <th>Telefone</th>
              <th>E-mail</th>
              <th>Cidade</th>
              <th>Situação</th>
              ${podeEditar ? '<th>Ações</th>' : ''}
            </tr>
          </thead>
          <tbody>
            ${pag.itens.map((c) => `
              <tr>
                <td><strong>${esc(c.nome)}</strong></td>
                <td>${esc(fmt.documento(c.documento) || c.documento)}</td>
                <td>${esc(c.telefone || '—')}</td>
                <td>${esc(c.email || '—')}</td>
                <td>${esc(c.cidade || '—')}</td>
                <td>${c.ativo ? status('ok', 'Ativo') : status('erro', 'Inativo')}</td>
                ${podeEditar ? `
                <td>
                  <div class="acoes">
                    <button type="button" class="btn btn-sec" data-acao="editar" data-id="${esc(c.id)}">Editar</button>
                    <button type="button" class="btn btn-sec" data-acao="alternar" data-id="${esc(c.id)}">${c.ativo ? 'Inativar' : 'Ativar'}</button>
                  </div>
                </td>` : ''}
              </tr>
            `).join('')}
          </tbody>
        </table>
      </div>
      ${htmlPaginacao('cli-pag', pag)}
    `;

    elLista.querySelector('#cli-pag-ant')?.addEventListener('click', () => { pagina--; desenharLista(); });
    elLista.querySelector('#cli-pag-prox')?.addEventListener('click', () => { pagina++; desenharLista(); });
  }

  async function carregar() {
    const { data, error } = await supabase
      .from('clientes')
      .select('id, empresa_id, nome, documento, telefone, email, cidade, ativo, created_at')
      .eq('empresa_id', sessao.empresaId)
      .order('nome', { ascending: true });
    if (error) {
      const [t, f] = mensagemErro(error);
      elLista.innerHTML = estado.erro(t, f);
      return;
    }
    registros = data || [];
    desenharLista();
  }

  el.querySelector('#cli-busca').addEventListener('input', (ev) => {
    busca = ev.target.value;
    pagina = 1;
    desenharLista();
  });
  el.querySelector('#cli-inativos').addEventListener('change', (ev) => {
    mostrarInativos = ev.target.checked;
    pagina = 1;
    desenharLista();
  });

  if (podeEditar) {
    const inputDoc = el.querySelector('#cli-doc');
    inputDoc.addEventListener('blur', () => {
      const limpo = soDigitos(inputDoc.value);
      if (limpo.length === 11 || limpo.length === 14) inputDoc.value = fmt.documento(limpo);
    });

    el.querySelector('#cli-cancelar').addEventListener('click', () => {
      avisar('');
      limparFormulario();
    });

    el.querySelector('#cli-form').addEventListener('submit', async (ev) => {
      ev.preventDefault();
      avisar('');
      const validacao = validarCadastroPessoa({
        nome: el.querySelector('#cli-nome').value,
        documento: el.querySelector('#cli-doc').value,
        email: el.querySelector('#cli-email').value,
      });
      if (!validacao.ok) {
        avisar(estado.erro(validacao.erro[0], validacao.erro[1]));
        return;
      }

      const payload = {
        ...validacao.dados,
        telefone: el.querySelector('#cli-tel').value.trim() || null,
        cidade: el.querySelector('#cli-cidade').value.trim() || null,
      };

      const btn = el.querySelector('#cli-salvar');
      btn.disabled = true;
      try {
        const res = editandoId
          ? await supabase.from('clientes').update(payload).eq('id', editandoId).eq('empresa_id', sessao.empresaId)
          : await supabase.from('clientes').insert({ ...payload, empresa_id: sessao.empresaId, ativo: true });
        if (res.error) {
          const [t, f] = mensagemErro(res.error);
          avisar(estado.erro(t, f));
          return;
        }
        const msg = editandoId ? 'Cliente atualizado.' : 'Cliente cadastrado.';
        limparFormulario();
        avisar(estado.sucesso(msg));
        await carregar();
      } finally {
        btn.disabled = false;
      }
    });

    elLista.addEventListener('click', async (ev) => {
      const btn = ev.target.closest('button[data-acao]');
      if (!btn) return;
      const item = registros.find((r) => r.id === btn.dataset.id);
      if (!item) return;

      if (btn.dataset.acao === 'editar') {
        editandoId = item.id;
        el.querySelector('#cli-nome').value = item.nome || '';
        el.querySelector('#cli-doc').value = fmt.documento(item.documento) || item.documento || '';
        el.querySelector('#cli-tel').value = item.telefone || '';
        el.querySelector('#cli-email').value = item.email || '';
        el.querySelector('#cli-cidade').value = item.cidade || '';
        el.querySelector('#cli-form-titulo').textContent = `Editar cliente: ${item.nome}`;
        el.querySelector('#cli-salvar').textContent = 'Salvar alterações';
        el.querySelector('#cli-cancelar').hidden = false;
        el.querySelector('#cli-nome').focus();
      } else if (btn.dataset.acao === 'alternar') {
        btn.disabled = true;
        const novoAtivo = !item.ativo;
        const { error } = await supabase
          .from('clientes')
          .update({ ativo: novoAtivo })
          .eq('id', item.id)
          .eq('empresa_id', sessao.empresaId);
        btn.disabled = false;
        if (error) {
          const [t, f] = mensagemErro(error);
          avisar(estado.erro(t, f));
          return;
        }
        avisar(estado.sucesso(novoAtivo ? 'Cliente reativado.' : 'Cliente inativado.'));
        await carregar();
      }
    });
  }

  await carregar();
}

// ============================================================================
// 2. TELA: FORNECEDORES
// ============================================================================
export async function renderFornecedores(el, { sessao, supabase }) {
  const podeEditar = podeGerenciarCatalogo(sessao.papeis);
  let registros = [];
  let editandoId = null;
  let busca = '';
  let mostrarInativos = false;
  let pagina = 1;

  el.innerHTML = `
    <div id="forn-aviso" aria-live="polite" style="margin-bottom:var(--esp-3)"></div>
    ${podeEditar ? `
    <section class="card" aria-labelledby="forn-form-titulo">
      <h2 id="forn-form-titulo">Novo fornecedor</h2>
      <form id="forn-form" novalidate>
        <div class="grade-campos">
          <div class="campo">
            <label for="forn-nome">Razão social ou nome *</label>
            <input type="text" id="forn-nome" required>
          </div>
          <div class="campo">
            <label for="forn-contato">Pessoa de contato</label>
            <input type="text" id="forn-contato" placeholder="Responsável comercial">
          </div>
          <div class="campo">
            <label for="forn-doc">CNPJ ou CPF *</label>
            <input type="text" id="forn-doc" required inputmode="numeric" placeholder="00.000.000/0000-00">
          </div>
          <div class="campo">
            <label for="forn-tel">Telefone</label>
            <input type="tel" id="forn-tel" placeholder="(11) 3333-0000">
          </div>
          <div class="campo">
            <label for="forn-email">E-mail</label>
            <input type="email" id="forn-email" placeholder="vendas@fornecedor.com.br">
          </div>
          <div class="campo">
            <label for="forn-cidade">Cidade / UF</label>
            <input type="text" id="forn-cidade" placeholder="Joinville - SC">
          </div>
        </div>
        <div class="acoes">
          <button type="submit" class="btn" id="forn-salvar">Salvar fornecedor</button>
          <button type="button" class="btn btn-sec" id="forn-cancelar" hidden>Cancelar edição</button>
        </div>
      </form>
    </section>` : ''}

    <section class="card" aria-labelledby="forn-lista-titulo">
      <h2 id="forn-lista-titulo">Fornecedores cadastrados</h2>
      <div class="grade-campos" style="margin-bottom:var(--esp-4);align-items:end">
        <div class="campo" style="margin-bottom:0">
          <label for="forn-busca">Buscar fornecedor</label>
          <input type="search" id="forn-busca" placeholder="Razão social, contato, CNPJ/CPF ou cidade">
        </div>
        <div class="campo" style="margin-bottom:0">
          <label style="display:inline-flex;align-items:center;gap:var(--esp-2);cursor:pointer;margin:0">
            <input type="checkbox" id="forn-inativos" style="width:auto"> Mostrar inativos
          </label>
        </div>
      </div>
      <div id="forn-lista">${estado.carregando('Carregando fornecedores')}</div>
    </section>
  `;

  const elAviso = el.querySelector('#forn-aviso');
  const elLista = el.querySelector('#forn-lista');
  const avisar = (html) => { elAviso.innerHTML = html; };

  function limparFormulario() {
    if (!podeEditar) return;
    editandoId = null;
    el.querySelector('#forn-form').reset();
    el.querySelector('#forn-form-titulo').textContent = 'Novo fornecedor';
    el.querySelector('#forn-salvar').textContent = 'Salvar fornecedor';
    el.querySelector('#forn-cancelar').hidden = true;
  }

  function desenharLista() {
    const termo = busca.trim().toLowerCase();
    const termoDig = soDigitos(termo);
    const filtrados = registros.filter((f) => {
      if (!mostrarInativos && !f.ativo) return false;
      if (!termo) return true;
      return (
        (f.nome || '').toLowerCase().includes(termo) ||
        (f.contato || '').toLowerCase().includes(termo) ||
        (f.cidade || '').toLowerCase().includes(termo) ||
        (f.email || '').toLowerCase().includes(termo) ||
        (termoDig && soDigitos(f.documento).includes(termoDig)) ||
        (f.documento || '').toLowerCase().includes(termo)
      );
    });

    if (registros.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhum fornecedor cadastrado ainda.',
        podeEditar
          ? 'Cadastre um fornecedor acima para registrar compras e entradas de nota.'
          : 'Os fornecedores cadastrados pela equipe de compras aparecerão aqui.'
      );
      return;
    }

    if (filtrados.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhum fornecedor encontrado.',
        'Altere os termos da busca ou marque Mostrar inativos.'
      );
      return;
    }

    const pag = paginar(filtrados, pagina);
    pagina = pag.pagina;

    elLista.innerHTML = `
      <div style="overflow-x:auto">
        <table>
          <thead>
            <tr>
              <th>Fornecedor</th>
              <th>Contato</th>
              <th>CNPJ / CPF</th>
              <th>Telefone</th>
              <th>Cidade</th>
              <th>Situação</th>
              ${podeEditar ? '<th>Ações</th>' : ''}
            </tr>
          </thead>
          <tbody>
            ${pag.itens.map((f) => `
              <tr>
                <td><strong>${esc(f.nome)}</strong></td>
                <td>${esc(f.contato || '—')}</td>
                <td>${esc(fmt.documento(f.documento) || f.documento)}</td>
                <td>${esc(f.telefone || '—')}</td>
                <td>${esc(f.cidade || '—')}</td>
                <td>${f.ativo ? status('ok', 'Ativo') : status('erro', 'Inativo')}</td>
                ${podeEditar ? `
                <td>
                  <div class="acoes">
                    <button type="button" class="btn btn-sec" data-acao="editar" data-id="${esc(f.id)}">Editar</button>
                    <button type="button" class="btn btn-sec" data-acao="alternar" data-id="${esc(f.id)}">${f.ativo ? 'Inativar' : 'Ativar'}</button>
                  </div>
                </td>` : ''}
              </tr>
            `).join('')}
          </tbody>
        </table>
      </div>
      ${htmlPaginacao('forn-pag', pag)}
    `;

    elLista.querySelector('#forn-pag-ant')?.addEventListener('click', () => { pagina--; desenharLista(); });
    elLista.querySelector('#forn-pag-prox')?.addEventListener('click', () => { pagina++; desenharLista(); });
  }

  async function carregar() {
    const { data, error } = await supabase
      .from('fornecedores')
      .select('id, empresa_id, nome, contato, documento, telefone, email, cidade, ativo, created_at')
      .eq('empresa_id', sessao.empresaId)
      .order('nome', { ascending: true });
    if (error) {
      const [t, f] = mensagemErro(error);
      elLista.innerHTML = estado.erro(t, f);
      return;
    }
    registros = data || [];
    desenharLista();
  }

  el.querySelector('#forn-busca').addEventListener('input', (ev) => {
    busca = ev.target.value;
    pagina = 1;
    desenharLista();
  });
  el.querySelector('#forn-inativos').addEventListener('change', (ev) => {
    mostrarInativos = ev.target.checked;
    pagina = 1;
    desenharLista();
  });

  if (podeEditar) {
    const inputDoc = el.querySelector('#forn-doc');
    inputDoc.addEventListener('blur', () => {
      const limpo = soDigitos(inputDoc.value);
      if (limpo.length === 11 || limpo.length === 14) inputDoc.value = fmt.documento(limpo);
    });

    el.querySelector('#forn-cancelar').addEventListener('click', () => {
      avisar('');
      limparFormulario();
    });

    el.querySelector('#forn-form').addEventListener('submit', async (ev) => {
      ev.preventDefault();
      avisar('');
      const validacao = validarCadastroPessoa({
        nome: el.querySelector('#forn-nome').value,
        documento: el.querySelector('#forn-doc').value,
        email: el.querySelector('#forn-email').value,
      });
      if (!validacao.ok) {
        avisar(estado.erro(validacao.erro[0], validacao.erro[1]));
        return;
      }

      const payload = {
        ...validacao.dados,
        contato: el.querySelector('#forn-contato').value.trim() || null,
        telefone: el.querySelector('#forn-tel').value.trim() || null,
        cidade: el.querySelector('#forn-cidade').value.trim() || null,
      };

      const btn = el.querySelector('#forn-salvar');
      btn.disabled = true;
      try {
        const res = editandoId
          ? await supabase.from('fornecedores').update(payload).eq('id', editandoId).eq('empresa_id', sessao.empresaId)
          : await supabase.from('fornecedores').insert({ ...payload, empresa_id: sessao.empresaId, ativo: true });
        if (res.error) {
          const [t, f] = mensagemErro(res.error);
          avisar(estado.erro(t, f));
          return;
        }
        const msg = editandoId ? 'Fornecedor atualizado.' : 'Fornecedor cadastrado.';
        limparFormulario();
        avisar(estado.sucesso(msg));
        await carregar();
      } finally {
        btn.disabled = false;
      }
    });

    elLista.addEventListener('click', async (ev) => {
      const btn = ev.target.closest('button[data-acao]');
      if (!btn) return;
      const item = registros.find((r) => r.id === btn.dataset.id);
      if (!item) return;

      if (btn.dataset.acao === 'editar') {
        editandoId = item.id;
        el.querySelector('#forn-nome').value = item.nome || '';
        el.querySelector('#forn-contato').value = item.contato || '';
        el.querySelector('#forn-doc').value = fmt.documento(item.documento) || item.documento || '';
        el.querySelector('#forn-tel').value = item.telefone || '';
        el.querySelector('#forn-email').value = item.email || '';
        el.querySelector('#forn-cidade').value = item.cidade || '';
        el.querySelector('#forn-form-titulo').textContent = `Editar fornecedor: ${item.nome}`;
        el.querySelector('#forn-salvar').textContent = 'Salvar alterações';
        el.querySelector('#forn-cancelar').hidden = false;
        el.querySelector('#forn-nome').focus();
      } else if (btn.dataset.acao === 'alternar') {
        btn.disabled = true;
        const novoAtivo = !item.ativo;
        const { error } = await supabase
          .from('fornecedores')
          .update({ ativo: novoAtivo })
          .eq('id', item.id)
          .eq('empresa_id', sessao.empresaId);
        btn.disabled = false;
        if (error) {
          const [t, f] = mensagemErro(error);
          avisar(estado.erro(t, f));
          return;
        }
        avisar(estado.sucesso(novoAtivo ? 'Fornecedor reativado.' : 'Fornecedor inativado.'));
        await carregar();
      }
    });
  }

  await carregar();
}

// ============================================================================
// 3. TELA: PRODUTOS E SERVIÇOS (+ CATEGORIAS)
// ============================================================================
export async function renderProdutos(el, { sessao, supabase }) {
  const podeEditar = podeGerenciarCatalogo(sessao.papeis);
  const verCusto = podeVerCustoMedio(sessao.papeis);

  let produtos = [];
  let categorias = [];
  let editandoId = null;
  let busca = '';
  let filtroTipo = '';
  let mostrarInativos = false;
  let pagina = 1;

  el.innerHTML = `
    <div id="prod-aviso" aria-live="polite" style="margin-bottom:var(--esp-3)"></div>
    ${podeEditar ? `
    <section class="card" aria-labelledby="prod-form-titulo">
      <h2 id="prod-form-titulo">Novo produto ou serviço</h2>
      <form id="prod-form" novalidate>
        <div class="grade-campos">
          <div class="campo">
            <label for="prod-sku">SKU / Código interno *</label>
            <input type="text" id="prod-sku" required placeholder="Ex.: MP-ACO-001 ou SRV-MANUT">
          </div>
          <div class="campo">
            <label for="prod-nome">Nome do produto ou serviço *</label>
            <input type="text" id="prod-nome" required placeholder="Ex.: Chapa de aço carbono 2mm">
          </div>
          <div class="campo">
            <label for="prod-tipo">Natureza do item *</label>
            <select id="prod-tipo" required>
              <option value="produto">Produto / Insumo físico</option>
              <option value="servico">Serviço prestado</option>
            </select>
          </div>
          <div class="campo">
            <label for="prod-categoria">Categoria</label>
            <select id="prod-categoria">
              <option value="">Sem categoria</option>
            </select>
          </div>
          <div class="campo">
            <label for="prod-unidade">Unidade de medida *</label>
            <input type="text" id="prod-unidade" list="lista-unidades-erp" value="UN" required>
            <datalist id="lista-unidades-erp">
              <option value="UN">Unidade</option>
              <option value="KG">Quilograma (industrial)</option>
              <option value="TON">Tonelada (industrial)</option>
              <option value="MT">Metro linear</option>
              <option value="M2">Metro quadrado</option>
              <option value="LT">Litro</option>
              <option value="PC">Peça</option>
              <option value="CX">Caixa</option>
              <option value="HR">Hora técnica (serviço)</option>
              <option value="SV">Serviço fechado</option>
            </datalist>
          </div>
          <div class="campo">
            <label for="prod-preco">Preço de venda (R$) *</label>
            <input type="text" id="prod-preco" inputmode="decimal" required placeholder="0,00">
          </div>
          <div class="campo">
            <label for="prod-est-min">Estoque mínimo (ponto de reposição)</label>
            <input type="text" id="prod-est-min" inputmode="decimal" value="0">
            <small id="prod-est-dica" style="color:var(--cor-texto-suave);font-size:var(--tam-xs)">Alerta quando o saldo físico ficar abaixo deste limite.</small>
          </div>
          ${verCusto ? `
          <div class="campo">
            <label for="prod-custo-exibicao">Custo médio ponderado</label>
            <input type="text" id="prod-custo-exibicao" value="${esc(fmt.brl(0))}" readonly aria-readonly="true" style="background:var(--cor-fundo)">
            <small style="color:var(--cor-texto-suave);font-size:var(--tam-xs)">Calculado automaticamente a cada entrada de compra.</small>
          </div>` : ''}
        </div>
        <div class="acoes">
          <button type="submit" class="btn" id="prod-salvar">Salvar item</button>
          <button type="button" class="btn btn-sec" id="prod-cancelar" hidden>Cancelar edição</button>
        </div>
      </form>
    </section>

    <details class="card" id="secao-categorias">
      <summary style="cursor:pointer;font-family:var(--fonte-titulo);font-weight:600">Gerenciar categorias (matéria-prima, produto acabado, serviços)</summary>
      <form id="cat-form" class="acoes" style="margin-top:var(--esp-3)" novalidate>
        <div style="flex:1;min-width:220px">
          <label for="cat-nome">Nova categoria</label>
          <input type="text" id="cat-nome" required placeholder="Ex.: Matéria-prima, Produto acabado, Manutenção">
        </div>
        <button type="submit" class="btn btn-sec" id="cat-salvar" style="align-self:end">Adicionar categoria</button>
      </form>
      <div id="cat-lista" style="margin-top:var(--esp-3)"></div>
    </details>` : ''}

    <section class="card" aria-labelledby="prod-lista-titulo">
      <h2 id="prod-lista-titulo">Catálogo de produtos e serviços</h2>
      <div class="grade-campos" style="margin-bottom:var(--esp-4);align-items:end">
        <div class="campo" style="margin-bottom:0">
          <label for="prod-busca">Buscar no catálogo</label>
          <input type="search" id="prod-busca" placeholder="SKU, nome ou categoria">
        </div>
        <div class="campo" style="margin-bottom:0">
          <label for="prod-filtro-tipo">Filtrar por tipo</label>
          <select id="prod-filtro-tipo">
            <option value="">Todos os itens</option>
            <option value="produto">Somente produtos</option>
            <option value="servico">Somente serviços</option>
          </select>
        </div>
        <div class="campo" style="margin-bottom:0">
          <label style="display:inline-flex;align-items:center;gap:var(--esp-2);cursor:pointer;margin:0">
            <input type="checkbox" id="prod-inativos" style="width:auto"> Mostrar inativos
          </label>
        </div>
      </div>
      <div id="prod-lista">${estado.carregando('Carregando catálogo')}</div>
    </section>
  `;

  const elAviso = el.querySelector('#prod-aviso');
  const elLista = el.querySelector('#prod-lista');
  const avisar = (html) => { elAviso.innerHTML = html; };

  const mapaCategorias = () => new Map(categorias.map((c) => [c.id, c.nome]));

  function atualizarCamposPorTipo() {
    if (!podeEditar) return;
    const tipo = el.querySelector('#prod-tipo').value;
    const elEstMin = el.querySelector('#prod-est-min');
    const elUnid = el.querySelector('#prod-unidade');
    const elDica = el.querySelector('#prod-est-dica');
    if (tipo === 'servico') {
      elEstMin.value = '0';
      elEstMin.disabled = true;
      if (elUnid.value === 'UN' && !editandoId) elUnid.value = 'SV';
      elDica.textContent = 'Serviços não controlam saldo físico em estoque.';
    } else {
      elEstMin.disabled = false;
      if (elUnid.value === 'SV' && !editandoId) elUnid.value = 'UN';
      elDica.textContent = 'Alerta quando o saldo físico ficar abaixo deste limite.';
    }
  }

  function preencherSelectCategorias(selecionadaId = '') {
    if (!podeEditar) return;
    const sel = el.querySelector('#prod-categoria');
    const opcoes = categorias
      .filter((c) => c.ativo || c.id === selecionadaId)
      .map((c) => `<option value="${esc(c.id)}"${c.id === selecionadaId ? ' selected' : ''}>${esc(c.nome)}${c.ativo ? '' : ' (inativa)'}</option>`)
      .join('');
    sel.innerHTML = `<option value="">Sem categoria</option>${opcoes}`;

    const elCatLista = el.querySelector('#cat-lista');
    if (elCatLista) {
      if (!categorias.length) {
        elCatLista.innerHTML = `<p style="font-size:var(--tam-sm);color:var(--cor-texto-suave);margin:0">Nenhuma categoria criada ainda.</p>`;
      } else {
        elCatLista.innerHTML = `<div class="acoes">${categorias.map((c) => `
          <span style="display:inline-flex;align-items:center;gap:var(--esp-2);border:1px solid var(--cor-borda);border-radius:var(--raio);padding:var(--esp-1) var(--esp-2)">
            ${c.ativo ? status('ok', c.nome) : status('erro', `${c.nome} (inativa)`)}
            <button type="button" class="btn btn-sec" style="padding:2px var(--esp-2);font-size:var(--tam-xs)" data-cat-toggle="${esc(c.id)}">${c.ativo ? 'Inativar' : 'Ativar'}</button>
          </span>
        `).join('')}</div>`;
      }
    }
  }

  function limparFormulario() {
    if (!podeEditar) return;
    editandoId = null;
    el.querySelector('#prod-form').reset();
    el.querySelector('#prod-unidade').value = 'UN';
    el.querySelector('#prod-est-min').value = '0';
    if (verCusto) el.querySelector('#prod-custo-exibicao').value = fmt.brl(0);
    el.querySelector('#prod-form-titulo').textContent = 'Novo produto ou serviço';
    el.querySelector('#prod-salvar').textContent = 'Salvar item';
    el.querySelector('#prod-cancelar').hidden = true;
    preencherSelectCategorias('');
    atualizarCamposPorTipo();
  }

  function desenharLista() {
    const termo = busca.trim().toLowerCase();
    const nomesCat = mapaCategorias();
    const filtrados = produtos.filter((p) => {
      if (!mostrarInativos && !p.ativo) return false;
      if (filtroTipo && p.tipo !== filtroTipo) return false;
      if (!termo) return true;
      const nomeCat = (nomesCat.get(p.categoria_id) || '').toLowerCase();
      return (
        (p.sku || '').toLowerCase().includes(termo) ||
        (p.nome || '').toLowerCase().includes(termo) ||
        nomeCat.includes(termo)
      );
    });

    if (produtos.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhum produto ou serviço cadastrado ainda.',
        podeEditar
          ? 'Cadastre itens acima para liberar pedidos de venda, compras e controle de estoque.'
          : 'O catálogo da empresa aparecerá aqui assim que os itens forem cadastrados.'
      );
      return;
    }

    if (filtrados.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhum item encontrado para os filtros aplicados.',
        'Altere a busca, o filtro de tipo ou marque Mostrar inativos.'
      );
      return;
    }

    const pag = paginar(filtrados, pagina);
    pagina = pag.pagina;

    elLista.innerHTML = `
      <div style="overflow-x:auto">
        <table>
          <thead>
            <tr>
              <th>SKU</th>
              <th>Item</th>
              <th>Categoria</th>
              <th>Tipo</th>
              <th>Unid.</th>
              <th class="num">Preço de venda</th>
              ${verCusto ? '<th class="num">Custo médio</th>' : ''}
              <th class="num">Estoque mín.</th>
              <th>Situação</th>
              ${podeEditar ? '<th>Ações</th>' : ''}
            </tr>
          </thead>
          <tbody>
            ${pag.itens.map((p) => `
              <tr>
                <td><code>${esc(p.sku)}</code></td>
                <td><strong>${esc(p.nome)}</strong></td>
                <td>${esc(nomesCat.get(p.categoria_id) || '—')}</td>
                <td>${p.tipo === 'servico' ? status('info', 'Serviço') : status('ok', 'Produto')}</td>
                <td>${esc(p.unidade)}</td>
                <td class="num">${esc(fmt.brl(p.preco_venda))}</td>
                ${verCusto ? `<td class="num">${esc(p.tipo === 'servico' ? '—' : fmt.brl(p.custo_medio))}</td>` : ''}
                <td class="num">${esc(p.tipo === 'servico' ? '—' : fmt.numero(p.estoque_minimo))}</td>
                <td>${p.ativo ? status('ok', 'Ativo') : status('erro', 'Inativo')}</td>
                ${podeEditar ? `
                <td>
                  <div class="acoes">
                    <button type="button" class="btn btn-sec" data-acao="editar" data-id="${esc(p.id)}">Editar</button>
                    <button type="button" class="btn btn-sec" data-acao="alternar" data-id="${esc(p.id)}">${p.ativo ? 'Inativar' : 'Ativar'}</button>
                  </div>
                </td>` : ''}
              </tr>
            `).join('')}
          </tbody>
        </table>
      </div>
      ${htmlPaginacao('prod-pag', pag)}
    `;

    elLista.querySelector('#prod-pag-ant')?.addEventListener('click', () => { pagina--; desenharLista(); });
    elLista.querySelector('#prod-pag-prox')?.addEventListener('click', () => { pagina++; desenharLista(); });
  }

  async function carregar() {
    // Nunca requisita custo_medio na query se o papel for vendedor puro
    const colunasProduto = verCusto
      ? 'id, empresa_id, categoria_id, sku, nome, unidade, tipo, preco_venda, custo_medio, estoque_minimo, ativo, created_at'
      : 'id, empresa_id, categoria_id, sku, nome, unidade, tipo, preco_venda, estoque_minimo, ativo, created_at';

    const [resCat, resProd] = await Promise.all([
      supabase.from('categorias').select('id, nome, ativo').eq('empresa_id', sessao.empresaId).order('nome', { ascending: true }),
      supabase.from('produtos').select(colunasProduto).eq('empresa_id', sessao.empresaId).order('nome', { ascending: true }),
    ]);

    if (resCat.error || resProd.error) {
      const [t, f] = mensagemErro(resProd.error || resCat.error);
      elLista.innerHTML = estado.erro(t, f);
      return;
    }

    categorias = resCat.data || [];
    produtos = resProd.data || [];
    const catSel = podeEditar ? el.querySelector('#prod-categoria')?.value || '' : '';
    preencherSelectCategorias(catSel);
    desenharLista();
  }

  el.querySelector('#prod-busca').addEventListener('input', (ev) => {
    busca = ev.target.value;
    pagina = 1;
    desenharLista();
  });
  el.querySelector('#prod-filtro-tipo').addEventListener('change', (ev) => {
    filtroTipo = ev.target.value;
    pagina = 1;
    desenharLista();
  });
  el.querySelector('#prod-inativos').addEventListener('change', (ev) => {
    mostrarInativos = ev.target.checked;
    pagina = 1;
    desenharLista();
  });

  if (podeEditar) {
    el.querySelector('#prod-tipo').addEventListener('change', atualizarCamposPorTipo);
    el.querySelector('#prod-cancelar').addEventListener('click', () => {
      avisar('');
      limparFormulario();
    });

    el.querySelector('#prod-form').addEventListener('submit', async (ev) => {
      ev.preventDefault();
      avisar('');
      const validacao = validarCadastroProduto({
        sku: el.querySelector('#prod-sku').value,
        nome: el.querySelector('#prod-nome').value,
        tipo: el.querySelector('#prod-tipo').value,
        unidade: el.querySelector('#prod-unidade').value,
        preco_venda: el.querySelector('#prod-preco').value,
        estoque_minimo: el.querySelector('#prod-est-min').value,
        categoria_id: el.querySelector('#prod-categoria').value,
      });
      if (!validacao.ok) {
        avisar(estado.erro(validacao.erro[0], validacao.erro[1]));
        return;
      }

      const btn = el.querySelector('#prod-salvar');
      btn.disabled = true;
      try {
        const res = editandoId
          ? await supabase.from('produtos').update(validacao.dados).eq('id', editandoId).eq('empresa_id', sessao.empresaId)
          : await supabase.from('produtos').insert({ ...validacao.dados, empresa_id: sessao.empresaId, ativo: true });
        if (res.error) {
          const [t, f] = mensagemErro(res.error);
          avisar(estado.erro(t, f));
          return;
        }
        const msg = editandoId ? 'Item atualizado.' : 'Item cadastrado.';
        limparFormulario();
        avisar(estado.sucesso(msg));
        await carregar();
      } finally {
        btn.disabled = false;
      }
    });

    el.querySelector('#cat-form').addEventListener('submit', async (ev) => {
      ev.preventDefault();
      avisar('');
      const nomeCat = el.querySelector('#cat-nome').value.trim();
      if (!nomeCat) {
        avisar(estado.erro('Informe o nome da categoria.', 'Digite um nome antes de adicionar.'));
        return;
      }
      const btn = el.querySelector('#cat-salvar');
      btn.disabled = true;
      const { error } = await supabase
        .from('categorias')
        .insert({ empresa_id: sessao.empresaId, nome: nomeCat, ativo: true });
      btn.disabled = false;
      if (error) {
        const [t, f] = mensagemErro(error);
        avisar(estado.erro(t, f));
        return;
      }
      el.querySelector('#cat-nome').value = '';
      avisar(estado.sucesso('Categoria adicionada.'));
      await carregar();
    });

    el.querySelector('#cat-lista').addEventListener('click', async (ev) => {
      const btn = ev.target.closest('button[data-cat-toggle]');
      if (!btn) return;
      const cat = categorias.find((c) => c.id === btn.dataset.catToggle);
      if (!cat) return;
      btn.disabled = true;
      const { error } = await supabase
        .from('categorias')
        .update({ ativo: !cat.ativo })
        .eq('id', cat.id)
        .eq('empresa_id', sessao.empresaId);
      btn.disabled = false;
      if (error) {
        const [t, f] = mensagemErro(error);
        avisar(estado.erro(t, f));
        return;
      }
      avisar(estado.sucesso(!cat.ativo ? 'Categoria ativada.' : 'Categoria inativada.'));
      await carregar();
    });

    elLista.addEventListener('click', async (ev) => {
      const btn = ev.target.closest('button[data-acao]');
      if (!btn) return;
      const item = produtos.find((p) => p.id === btn.dataset.id);
      if (!item) return;

      if (btn.dataset.acao === 'editar') {
        editandoId = item.id;
        el.querySelector('#prod-sku').value = item.sku || '';
        el.querySelector('#prod-nome').value = item.nome || '';
        el.querySelector('#prod-tipo').value = item.tipo || 'produto';
        preencherSelectCategorias(item.categoria_id || '');
        el.querySelector('#prod-unidade').value = item.unidade || 'UN';
        el.querySelector('#prod-preco').value = Number(item.preco_venda ?? 0).toFixed(2).replace('.', ',');
        el.querySelector('#prod-est-min').value = String(item.estoque_minimo ?? 0).replace('.', ',');
        if (verCusto) {
          el.querySelector('#prod-custo-exibicao').value = item.tipo === 'servico' ? '—' : fmt.brl(item.custo_medio);
        }
        atualizarCamposPorTipo();
        el.querySelector('#prod-form-titulo').textContent = `Editar item: ${item.nome}`;
        el.querySelector('#prod-salvar').textContent = 'Salvar alterações';
        el.querySelector('#prod-cancelar').hidden = false;
        el.querySelector('#prod-sku').focus();
      } else if (btn.dataset.acao === 'alternar') {
        btn.disabled = true;
        const novoAtivo = !item.ativo;
        const { error } = await supabase
          .from('produtos')
          .update({ ativo: novoAtivo })
          .eq('id', item.id)
          .eq('empresa_id', sessao.empresaId);
        btn.disabled = false;
        if (error) {
          const [t, f] = mensagemErro(error);
          avisar(estado.erro(t, f));
          return;
        }
        avisar(estado.sucesso(novoAtivo ? 'Item reativado.' : 'Item inativado.'));
        await carregar();
      }
    });
  }

  await carregar();
}

// ---------- Registro no shell ----------
registrarTela('clientes', {
  titulo: 'Clientes',
  grupo: 'Cadastros',
  papeis: ['admin', 'vendedor', 'financeiro'],
  render: renderClientes,
});

registrarTela('fornecedores', {
  titulo: 'Fornecedores',
  grupo: 'Cadastros',
  papeis: ['admin', 'estoquista', 'comprador', 'financeiro'],
  render: renderFornecedores,
});

registrarTela('produtos', {
  titulo: 'Produtos e Serviços',
  grupo: 'Cadastros',
  papeis: ['admin', 'estoquista', 'comprador', 'vendedor', 'financeiro'],
  render: renderProdutos,
});
