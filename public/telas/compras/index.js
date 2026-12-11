// public/telas/compras/index.js — Pacote P5: Pedidos de Compra, Itens e RPCs receber_compra / cancelar_compra (F4/F7)
import {
  registrarTela,
  fmt,
  esc,
  status,
  estado,
  mensagemErro,
} from '../../app.js';

// ---------- Helpers puros (exportados para testes automatizados) ----------
export const podeGerenciarCompras = (papeis = []) =>
  papeis.includes('admin') || papeis.includes('estoquista') || papeis.includes('comprador');

export const podeExcluirRascunhoCompra = (papeis = []) =>
  papeis.includes('admin');

export function lerNumeroBR(valor) {
  if (typeof valor === 'number') return Number.isFinite(valor) ? valor : null;
  const texto = String(valor ?? '').trim();
  if (!texto) return null;
  const normalizado = texto.includes(',')
    ? texto.replace(/[^\d,-]/g, '').replace(',', '.')
    : texto.replace(/[^\d.-]/g, '');
  if (!normalizado || normalizado === '-' || normalizado === '.') return null;
  const n = Number(normalizado);
  return Number.isFinite(n) ? n : null;
}

export function statusCompraPill(st) {
  const mapa = {
    rascunho: ['info', 'Rascunho'],
    pedida: ['alerta', 'Pedida'],
    recebida: ['ok', 'Recebida'],
    cancelada: ['erro', 'Cancelada'],
  };
  const [tipo, texto] = mapa[st] || ['info', st || '—'];
  return status(tipo, texto);
}

export function calcularTotalCompra(itens = []) {
  const total = itens.reduce((acc, it) => {
    const sub = it.subtotal !== undefined && it.subtotal !== null
      ? Number(it.subtotal)
      : Number(it.quantidade ?? 0) * Number(it.custo_unitario ?? 0);
    return acc + (Number.isFinite(sub) ? sub : 0);
  }, 0);
  return Math.round(total * 100) / 100;
}

export function validarCabecalhoCompra({ fornecedor_id }) {
  if (!fornecedor_id) {
    return { ok: false, erro: ['Selecione o fornecedor da compra.', 'Escolha um fornecedor ativo antes de salvar.'] };
  }
  return { ok: true, dados: { fornecedor_id } };
}

export function validarItemCompra({ produto_id, quantidade, custo_unitario }) {
  if (!produto_id) {
    return { ok: false, erro: ['Selecione um produto ou serviço.', 'Escolha um item ativo do catálogo.'] };
  }
  const qtd = lerNumeroBR(quantidade);
  if (qtd === null || qtd <= 0) {
    return { ok: false, erro: ['Quantidade inválida.', 'Informe uma quantidade maior que zero.'] };
  }
  const custo = lerNumeroBR(custo_unitario);
  if (custo === null || custo < 0) {
    return { ok: false, erro: ['Custo unitário inválido.', 'Informe um custo maior ou igual a zero.'] };
  }
  return {
    ok: true,
    dados: {
      produto_id,
      quantidade: Math.round(qtd * 10000) / 10000,
      custo_unitario: Math.round(custo * 100) / 100,
    },
  };
}

export function validarVencimentosCompra(datas = []) {
  const limpas = datas.map((d) => String(d ?? '').trim()).filter(Boolean);
  if (limpas.length === 0) {
    return { ok: false, erro: ['Informe ao menos uma data de vencimento.', 'Adicione a data de vencimento do título a pagar antes de receber a compra.'] };
  }
  const invalida = limpas.find((d) => !/^\d{4}-\d{2}-\d{2}$/.test(d));
  if (invalida) {
    return { ok: false, erro: ['Data de vencimento inválida.', 'Use datas válidas no formato completo para cada parcela.'] };
  }
  return { ok: true, vencimentos: limpas };
}

export function dataMaisDiasISO(dias = 30, base = new Date()) {
  const d = new Date(base.getTime() + dias * 86400000);
  return d.toISOString().slice(0, 10);
}

export function traduzirErroCompra(e) {
  const msg = e?.message || '';
  if (/Total (calculado )?da compra inv[áa]lido/i.test(msg)) {
    return ['Não foi possível receber a compra.', 'Adicione ao menos um item com valor maior que zero antes do recebimento.'];
  }
  if (/status "pedida"|Apenas compras com status/i.test(msg)) {
    return ['Marque o pedido como Pedida antes de receber.', 'Confirme o pedido ao fornecedor e tente receber novamente.'];
  }
  return mensagemErro(e);
}

// ============================================================================
// TELA PRINCIPAL: COMPRAS E ENTRADA DE NOTAS
// ============================================================================
export async function renderCompras(el, { sessao, supabase }) {
  const podeGerenciar = podeGerenciarCompras(sessao.papeis);
  const podeExcluir = podeExcluirRascunhoCompra(sessao.papeis);

  let compras = [];
  let fornecedores = [];
  let produtos = [];
  let compraAtiva = null;
  let itensAtivos = [];
  let vencimentos = [dataMaisDiasISO(30)];
  let busca = '';
  let filtroStatus = '';

  el.innerHTML = `
    <div id="comp-aviso" aria-live="polite" style="margin-bottom:var(--esp-3)"></div>

    <div class="acoes" style="justify-content:space-between;margin-bottom:var(--esp-4)">
      <div class="acoes">
        ${podeGerenciar ? '<button type="button" class="btn" id="btn-nova-compra">+ Nova compra</button>' : ''}
      </div>
      <button type="button" class="btn btn-sec" id="btn-voltar-compras" hidden>Voltar para a listagem</button>
    </div>

    <section id="comp-lista-card" class="card" aria-labelledby="comp-lista-titulo">
      <h2 id="comp-lista-titulo">Pedidos de compra e entrada de notas</h2>
      <div class="grade-campos" style="margin-bottom:var(--esp-4);align-items:end">
        <div class="campo" style="margin-bottom:0">
          <label for="comp-busca">Buscar compra</label>
          <input type="search" id="comp-busca" placeholder="Número da compra ou nome do fornecedor">
        </div>
        <div class="campo" style="margin-bottom:0">
          <label for="comp-filtro-status">Situação</label>
          <select id="comp-filtro-status">
            <option value="">Todas</option>
            <option value="rascunho">Rascunho</option>
            <option value="pedida">Pedida</option>
            <option value="recebida">Recebida</option>
            <option value="cancelada">Cancelada</option>
          </select>
        </div>
      </div>
      <div id="comp-lista">${estado.carregando('Carregando compras')}</div>
    </section>

    <div id="comp-detalhe" hidden></div>
  `;

  const elAviso = el.querySelector('#comp-aviso');
  const elListaCard = el.querySelector('#comp-lista-card');
  const elLista = el.querySelector('#comp-lista');
  const elDetalhe = el.querySelector('#comp-detalhe');
  const btnVoltar = el.querySelector('#btn-voltar-compras');
  const btnNova = el.querySelector('#btn-nova-compra');

  const avisar = (html) => { elAviso.innerHTML = html; };

  function mostrarLista() {
    compraAtiva = null;
    itensAtivos = [];
    elDetalhe.hidden = true;
    elDetalhe.innerHTML = '';
    elListaCard.hidden = false;
    btnVoltar.hidden = true;
    if (btnNova) btnNova.hidden = false;
  }

  function desenharLista() {
    if (compras.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhum pedido de compra registrado ainda.',
        podeGerenciar
          ? 'Clique em + Nova compra para lançar um pedido ao fornecedor.'
          : 'Os pedidos de compra e recebimentos da empresa aparecerão aqui.'
      );
      return;
    }

    const termo = busca.trim().toLowerCase();
    const filtradas = compras.filter((c) => {
      if (filtroStatus && c.status !== filtroStatus) return false;
      if (!termo) return true;
      return (
        String(c.numero || '').includes(termo) ||
        (c.fornecedores?.nome || '').toLowerCase().includes(termo)
      );
    });

    if (filtradas.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhuma compra encontrada para este filtro.',
        'Altere o termo de busca ou limpe o filtro de situação.'
      );
      return;
    }

    elLista.innerHTML = `
      <div style="overflow-x:auto">
        <table>
          <thead>
            <tr>
              <th>Pedido</th>
              <th>Data</th>
              <th>Fornecedor</th>
              <th class="num">Total</th>
              <th>Situação</th>
              <th>Ações</th>
            </tr>
          </thead>
          <tbody>
            ${filtradas.map((c) => `
              <tr>
                <td><strong>#${esc(c.numero)}</strong></td>
                <td>${esc(fmt.data(c.created_at))}</td>
                <td>${esc(c.fornecedores?.nome || '—')}</td>
                <td class="num"><strong>${esc(fmt.brl(c.total))}</strong></td>
                <td>${statusCompraPill(c.status)}</td>
                <td>
                  <button type="button" class="btn btn-sec" data-abrir-compra="${esc(c.id)}">${
                    podeGerenciar && (c.status === 'rascunho' || c.status === 'pedida') ? 'Abrir / Receber' : 'Visualizar'
                  }</button>
                </td>
              </tr>
            `).join('')}
          </tbody>
        </table>
      </div>
    `;
  }

  function desenharDetalhe() {
    elListaCard.hidden = true;
    elDetalhe.hidden = false;
    btnVoltar.hidden = false;
    if (btnNova) btnNova.hidden = true;

    const editavel = podeGerenciar && (!compraAtiva || compraAtiva.status === 'rascunho' || compraAtiva.status === 'pedida');
    const st = compraAtiva?.status || 'rascunho';
    const totalCompra = calcularTotalCompra(itensAtivos);

    const opcoesFornecedores = fornecedores
      .filter((f) => f.ativo || f.id === compraAtiva?.fornecedor_id)
      .map((f) => `<option value="${esc(f.id)}"${f.id === compraAtiva?.fornecedor_id ? ' selected' : ''}>${esc(f.nome)} (${esc(fmt.documento(f.documento) || f.documento)})</option>`)
      .join('');

    const opcoesProdutos = produtos
      .filter((p) => p.ativo)
      .map((p) => `<option value="${esc(p.id)}" data-custo="${esc(p.custo_medio ?? 0)}">${esc(p.sku)} — ${esc(p.nome)} (${p.tipo === 'servico' ? 'Serviço' : 'Produto'} · Custo médio atual: ${esc(fmt.brl(p.custo_medio))})</option>`)
      .join('');

    elDetalhe.innerHTML = `
      <section class="card" aria-labelledby="comp-det-titulo">
        <div class="acoes" style="justify-content:space-between;margin-bottom:var(--esp-3)">
          <div>
            <h2 id="comp-det-titulo" style="margin-bottom:var(--esp-1)">${compraAtiva ? `Compra #${esc(compraAtiva.numero)}` : 'Nova compra'}</h2>
            ${statusCompraPill(st)}
          </div>
          ${compraAtiva?.recebida_em ? `<span style="color:var(--cor-texto-suave);font-size:var(--tam-sm)">Recebida em ${esc(fmt.data(compraAtiva.recebida_em))}</span>` : ''}
        </div>

        <form id="comp-cab-form" novalidate>
          <div class="grade-campos">
            <div class="campo">
              <label for="comp-fornecedor">Fornecedor *</label>
              <select id="comp-fornecedor" required${editavel ? '' : ' disabled'}>
                <option value="">Selecione um fornecedor</option>
                ${opcoesFornecedores}
              </select>
            </div>
            <div class="campo">
              <label for="comp-obs">Observações / Número da NF</label>
              <input type="text" id="comp-obs" value="${esc(compraAtiva?.observacao || '')}"${editavel ? '' : ' disabled'} placeholder="Ex.: NF-e 45210, prazo de entrega">
            </div>
          </div>
          ${editavel ? `
          <div class="acoes">
            <button type="submit" class="btn" id="comp-salvar-cab">${compraAtiva ? 'Salvar dados da compra' : 'Criar rascunho e lançar itens'}</button>
          </div>` : ''}
        </form>
      </section>

      ${compraAtiva ? `
      <section class="card" aria-labelledby="comp-itens-titulo">
        <h2 id="comp-itens-titulo">Itens da nota / pedido</h2>
        ${editavel ? `
        <form id="comp-item-form" class="grade-campos" style="align-items:end;margin-bottom:var(--esp-4)" novalidate>
          <div class="campo" style="margin-bottom:0">
            <label for="comp-item-prod">Produto ou serviço *</label>
            <select id="comp-item-prod" required>
              <option value="">Selecione do catálogo</option>
              ${opcoesProdutos}
            </select>
          </div>
          <div class="campo" style="margin-bottom:0">
            <label for="comp-item-qtd">Quantidade *</label>
            <input type="text" id="comp-item-qtd" inputmode="decimal" value="1" required>
          </div>
          <div class="campo" style="margin-bottom:0">
            <label for="comp-item-custo">Custo unitário (R$) *</label>
            <input type="text" id="comp-item-custo" inputmode="decimal" value="0,00" required>
          </div>
          <div class="acoes">
            <button type="submit" class="btn" id="comp-add-item">Adicionar item</button>
          </div>
        </form>` : ''}

        <div id="comp-itens-tabela">
          ${itensAtivos.length === 0
            ? estado.vazio('Nenhum item incluído nesta compra.', editavel ? 'Adicione os produtos e respectivos custos unitários acima.' : '')
            : `
            <div style="overflow-x:auto">
              <table>
                <thead>
                  <tr>
                    <th>SKU</th>
                    <th>Produto / Serviço</th>
                    <th>Tipo</th>
                    <th class="num">Qtd</th>
                    <th class="num">Custo unit.</th>
                    <th class="num">Subtotal</th>
                    ${editavel ? '<th>Ações</th>' : ''}
                  </tr>
                </thead>
                <tbody>
                  ${itensAtivos.map((it) => `
                    <tr>
                      <td><code>${esc(it.produtos?.sku || '—')}</code></td>
                      <td><strong>${esc(it.produtos?.nome || it.produto_id)}</strong></td>
                      <td>${it.produtos?.tipo === 'servico' ? status('info', 'Serviço') : status('ok', 'Produto')}</td>
                      <td class="num">${esc(fmt.numero(it.quantidade))} ${esc(it.produtos?.unidade || '')}</td>
                      <td class="num">${esc(fmt.brl(it.custo_unitario))}</td>
                      <td class="num"><strong>${esc(fmt.brl(it.subtotal ?? (Number(it.quantidade) * Number(it.custo_unitario))))}</strong></td>
                      ${editavel ? `<td><button type="button" class="btn btn-sec" data-remover-item="${esc(it.id)}">Remover</button></td>` : ''}
                    </tr>
                  `).join('')}
                </tbody>
              </table>
            </div>`}
        </div>

        <div style="margin-top:var(--esp-4);display:flex;justify-content:flex-end">
          <div style="font-size:var(--tam-lg);font-family:var(--fonte-titulo)">Total da compra: <strong class="valor">${esc(fmt.brl(totalCompra))}</strong></div>
        </div>
      </section>

      ${podeGerenciar && st === 'pedida' ? `
      <section class="card" aria-labelledby="comp-venc-titulo">
        <h2 id="comp-venc-titulo">Vencimentos das parcelas a pagar</h2>
        <p style="margin-top:0;color:var(--cor-texto-suave);font-size:var(--tam-sm)">
          Ao receber a compra, o sistema dá entrada no estoque, recalcula o custo médio ponderado e gera os títulos a pagar para as datas abaixo.
        </p>
        <div id="comp-vencimentos-lista" class="grade-campos" style="margin-bottom:var(--esp-3)">
          ${vencimentos.map((dataIso, idx) => `
            <div class="campo" style="margin-bottom:0">
              <label for="comp-venc-${idx}">Vencimento parcela ${idx + 1} *</label>
              <div class="acoes" style="flex-wrap:nowrap">
                <input type="date" id="comp-venc-${idx}" class="comp-input-venc" data-idx="${idx}" value="${esc(dataIso)}" required>
                ${vencimentos.length > 1 ? `<button type="button" class="btn btn-sec" data-remover-parcela="${idx}" aria-label="Remover parcela ${idx + 1}">Remover</button>` : ''}
              </div>
            </div>
          `).join('')}
        </div>
        <button type="button" class="btn btn-sec" id="comp-add-parcela">+ Adicionar parcela</button>
      </section>` : ''}

      <section class="card" aria-labelledby="comp-acoes-titulo">
        <h2 id="comp-acoes-titulo">Ações da compra</h2>
        <div class="acoes">
          ${podeGerenciar && st === 'rascunho' ? '<button type="button" class="btn btn-sec" id="comp-btn-pedir">Marcar como pedida</button>' : ''}
          ${podeGerenciar && st === 'pedida' ? '<button type="button" class="btn" id="comp-btn-receber">Receber compra (entrada e custo médio)</button>' : ''}
          ${podeGerenciar && (st === 'rascunho' || st === 'pedida') ? '<button type="button" class="btn btn-perigo" id="comp-btn-cancelar">Cancelar compra</button>' : ''}
          ${podeExcluir && st === 'rascunho' ? '<button type="button" class="btn btn-sec" id="comp-btn-excluir">Excluir rascunho</button>' : ''}
        </div>
        ${st === 'rascunho' ? '<p style="margin:var(--esp-2) 0 0;font-size:var(--tam-sm);color:var(--cor-texto-suave)">Marque a compra como Pedida após confirmar com o fornecedor para liberar o recebimento.</p>' : ''}
        ${st === 'recebida' ? '<p style="margin:var(--esp-2) 0 0;font-size:var(--tam-sm);color:var(--cor-texto-suave)">Entrada de estoque, custo médio ponderado e títulos a pagar já processados. Compras recebidas são imutáveis.</p>' : ''}
      </section>` : ''}
    `;

    ligarEventosDetalhe();
  }

  async function sincronizarTotalCompra(compraId) {
    const { data: itens, error: errItens } = await supabase
      .from('compra_itens')
      .select('id, quantidade, custo_unitario, subtotal, produto_id, produtos(id, sku, nome, unidade, tipo)')
      .eq('compra_id', compraId)
      .eq('empresa_id', sessao.empresaId)
      .order('created_at', { ascending: true });
    if (errItens) throw errItens;

    itensAtivos = itens || [];
    const total = calcularTotalCompra(itensAtivos);
    const { error: errUpd } = await supabase
      .from('compras')
      .update({ total })
      .eq('id', compraId)
      .eq('empresa_id', sessao.empresaId);
    if (errUpd) throw errUpd;
    if (compraAtiva) compraAtiva.total = total;
  }

  async function abrirCompra(id) {
    avisar('');
    const [resC, resI] = await Promise.all([
      supabase
        .from('compras')
        .select('*, fornecedores(id, nome, documento)')
        .eq('id', id)
        .eq('empresa_id', sessao.empresaId)
        .single(),
      supabase
        .from('compra_itens')
        .select('id, compra_id, produto_id, quantidade, custo_unitario, subtotal, produtos(id, sku, nome, unidade, tipo)')
        .eq('compra_id', id)
        .eq('empresa_id', sessao.empresaId)
        .order('created_at', { ascending: true }),
    ]);
    if (resC.error || resI.error) {
      const [t, f] = traduzirErroCompra(resC.error || resI.error);
      avisar(estado.erro(t, f));
      return;
    }
    compraAtiva = resC.data;
    itensAtivos = resI.data || [];
    vencimentos = [dataMaisDiasISO(30)];
    desenharDetalhe();
  }

  function ligarEventosDetalhe() {
    const formCab = elDetalhe.querySelector('#comp-cab-form');
    if (formCab && podeGerenciar) {
      formCab.addEventListener('submit', async (ev) => {
        ev.preventDefault();
        avisar('');
        const validacao = validarCabecalhoCompra({
          fornecedor_id: elDetalhe.querySelector('#comp-fornecedor').value,
        });
        if (!validacao.ok) {
          avisar(estado.erro(validacao.erro[0], validacao.erro[1]));
          return;
        }
        const observacao = elDetalhe.querySelector('#comp-obs').value.trim() || null;
        const btn = elDetalhe.querySelector('#comp-salvar-cab');
        btn.disabled = true;

        try {
          if (!compraAtiva) {
            const { data, error } = await supabase
              .from('compras')
              .insert({
                ...validacao.dados,
                observacao,
                empresa_id: sessao.empresaId,
                status: 'rascunho',
                total: 0,
              })
              .select('id')
              .single();
            if (error) {
              const [t, f] = traduzirErroCompra(error);
              avisar(estado.erro(t, f));
              return;
            }
            avisar(estado.sucesso('Rascunho de compra criado. Lance os itens abaixo.'));
            await carregarListasBase();
            await abrirCompra(data.id);
          } else {
            const { error } = await supabase
              .from('compras')
              .update({ ...validacao.dados, observacao })
              .eq('id', compraAtiva.id)
              .eq('empresa_id', sessao.empresaId);
            if (error) {
              const [t, f] = traduzirErroCompra(error);
              avisar(estado.erro(t, f));
              return;
            }
            avisar(estado.sucesso('Dados da compra salvos.'));
            await carregarListasBase();
            await abrirCompra(compraAtiva.id);
          }
        } finally {
          btn.disabled = false;
        }
      });
    }

    const selProd = elDetalhe.querySelector('#comp-item-prod');
    if (selProd) {
      selProd.addEventListener('change', () => {
        const opt = selProd.selectedOptions[0];
        const custo = opt?.dataset?.custo;
        if (custo !== undefined) {
          elDetalhe.querySelector('#comp-item-custo').value = Number(custo).toFixed(2).replace('.', ',');
        }
      });
    }

    const formItem = elDetalhe.querySelector('#comp-item-form');
    if (formItem && podeGerenciar && compraAtiva) {
      formItem.addEventListener('submit', async (ev) => {
        ev.preventDefault();
        avisar('');
        const validacao = validarItemCompra({
          produto_id: elDetalhe.querySelector('#comp-item-prod').value,
          quantidade: elDetalhe.querySelector('#comp-item-qtd').value,
          custo_unitario: elDetalhe.querySelector('#comp-item-custo').value,
        });
        if (!validacao.ok) {
          avisar(estado.erro(validacao.erro[0], validacao.erro[1]));
          return;
        }
        const btn = elDetalhe.querySelector('#comp-add-item');
        btn.disabled = true;
        try {
          const { error } = await supabase.from('compra_itens').insert({
            empresa_id: sessao.empresaId,
            compra_id: compraAtiva.id,
            ...validacao.dados,
          });
          if (error) {
            const [t, f] = traduzirErroCompra(error);
            avisar(estado.erro(t, f));
            return;
          }
          await sincronizarTotalCompra(compraAtiva.id);
          avisar(estado.sucesso('Item incluído na compra.'));
          await carregarListasBase();
          await abrirCompra(compraAtiva.id);
        } finally {
          btn.disabled = false;
        }
      });
    }

    elDetalhe.querySelector('#comp-itens-tabela')?.addEventListener('click', async (ev) => {
      const btn = ev.target.closest('button[data-remover-item]');
      if (!btn || !compraAtiva) return;
      btn.disabled = true;
      const { error } = await supabase
        .from('compra_itens')
        .delete()
        .eq('id', btn.dataset.removerItem)
        .eq('empresa_id', sessao.empresaId);
      if (error) {
        btn.disabled = false;
        const [t, f] = traduzirErroCompra(error);
        avisar(estado.erro(t, f));
        return;
      }
      await sincronizarTotalCompra(compraAtiva.id);
      avisar(estado.sucesso('Item removido da compra.'));
      await carregarListasBase();
      await abrirCompra(compraAtiva.id);
    });

    elDetalhe.querySelector('#comp-vencimentos-lista')?.addEventListener('change', (ev) => {
      const input = ev.target.closest('.comp-input-venc');
      if (!input) return;
      vencimentos[Number(input.dataset.idx)] = input.value;
    });

    elDetalhe.querySelector('#comp-vencimentos-lista')?.addEventListener('click', (ev) => {
      const btn = ev.target.closest('button[data-remover-parcela]');
      if (!btn) return;
      const idx = Number(btn.dataset.removerParcela);
      vencimentos.splice(idx, 1);
      desenharDetalhe();
    });

    elDetalhe.querySelector('#comp-add-parcela')?.addEventListener('click', () => {
      const ultima = vencimentos[vencimentos.length - 1];
      const base = ultima && /^\d{4}-\d{2}-\d{2}$/.test(ultima) ? new Date(`${ultima}T12:00:00Z`) : new Date();
      vencimentos.push(dataMaisDiasISO(30, base));
      desenharDetalhe();
    });

    elDetalhe.querySelector('#comp-btn-pedir')?.addEventListener('click', async (ev) => {
      if (!compraAtiva) return;
      if (itensAtivos.length === 0) {
        avisar(estado.erro('Adicione pelo menos um item antes de confirmar o pedido.', 'Inclua os itens da compra antes de marcar como Pedida.'));
        return;
      }
      const btn = ev.currentTarget;
      btn.disabled = true;
      const { error } = await supabase
        .from('compras')
        .update({ status: 'pedida' })
        .eq('id', compraAtiva.id)
        .eq('empresa_id', sessao.empresaId);
      btn.disabled = false;
      if (error) {
        const [t, f] = traduzirErroCompra(error);
        avisar(estado.erro(t, f));
        return;
      }
      avisar(estado.sucesso('Compra marcada como Pedida. Informe os vencimentos para receber a nota.'));
      await carregarListasBase();
      await abrirCompra(compraAtiva.id);
    });

    elDetalhe.querySelector('#comp-btn-receber')?.addEventListener('click', async (ev) => {
      if (!compraAtiva) return;
      const inputs = [...elDetalhe.querySelectorAll('.comp-input-venc')].map((i) => i.value);
      const valVenc = validarVencimentosCompra(inputs);
      if (!valVenc.ok) {
        avisar(estado.erro(valVenc.erro[0], valVenc.erro[1]));
        return;
      }
      if (itensAtivos.length === 0) {
        avisar(estado.erro('Não há itens nesta compra.', 'Inclua ao menos um item antes de receber.'));
        return;
      }
      const btn = ev.currentTarget;
      btn.disabled = true;
      btn.classList.add('carregando');
      try {
        await sincronizarTotalCompra(compraAtiva.id);
        const { error } = await supabase.rpc('receber_compra', {
          p_compra_id: compraAtiva.id,
          p_vencimentos: valVenc.vencimentos,
        });
        if (error) {
          const [t, f] = traduzirErroCompra(error);
          avisar(estado.erro(t, f));
          return;
        }
        avisar(estado.sucesso('Compra recebida. Estoque atualizado, custo médio recalculado e contas a pagar geradas.'));
        await carregarListasBase();
        await abrirCompra(compraAtiva.id);
      } finally {
        btn.disabled = false;
        btn.classList.remove('carregando');
      }
    });

    elDetalhe.querySelector('#comp-btn-cancelar')?.addEventListener('click', async (ev) => {
      if (!compraAtiva) return;
      const motivo = window.prompt('Informe o motivo do cancelamento desta compra:');
      if (motivo === null) return;
      if (!motivo.trim()) {
        avisar(estado.erro('Motivo obrigatório para cancelar.', 'Informe a justificativa do cancelamento.'));
        return;
      }
      const btn = ev.currentTarget;
      btn.disabled = true;
      const { error } = await supabase.rpc('cancelar_compra', {
        p_compra_id: compraAtiva.id,
        p_motivo: motivo.trim(),
      });
      btn.disabled = false;
      if (error) {
        const [t, f] = traduzirErroCompra(error);
        avisar(estado.erro(t, f));
        return;
      }
      avisar(estado.sucesso('Compra cancelada.'));
      await carregarListasBase();
      await abrirCompra(compraAtiva.id);
    });

    elDetalhe.querySelector('#comp-btn-excluir')?.addEventListener('click', async (ev) => {
      if (!compraAtiva || compraAtiva.status !== 'rascunho') return;
      if (!window.confirm(`Excluir o rascunho de compra #${compraAtiva.numero}?`)) return;
      const btn = ev.currentTarget;
      btn.disabled = true;
      const { error } = await supabase
        .from('compras')
        .delete()
        .eq('id', compraAtiva.id)
        .eq('empresa_id', sessao.empresaId);
      btn.disabled = false;
      if (error) {
        const [t, f] = traduzirErroCompra(error);
        avisar(estado.erro(t, f));
        return;
      }
      avisar(estado.sucesso('Rascunho de compra excluído.'));
      mostrarLista();
      await carregarListasBase();
    });
  }

  async function carregarListasBase() {
    const [resCompras, resForn, resProd] = await Promise.all([
      supabase
        .from('compras')
        .select('id, numero, fornecedor_id, status, total, recebida_em, observacao, created_at, fornecedores(nome)')
        .eq('empresa_id', sessao.empresaId)
        .order('numero', { ascending: false })
        .limit(200),
      supabase
        .from('fornecedores')
        .select('id, nome, documento, ativo')
        .eq('empresa_id', sessao.empresaId)
        .order('nome', { ascending: true }),
      supabase
        .from('produtos')
        .select('id, sku, nome, tipo, unidade, custo_medio, ativo')
        .eq('empresa_id', sessao.empresaId)
        .order('nome', { ascending: true }),
    ]);

    if (resCompras.error) {
      const [t, f] = traduzirErroCompra(resCompras.error);
      elLista.innerHTML = estado.erro(t, f);
      return;
    }

    compras = resCompras.data || [];
    fornecedores = resForn.data || [];
    produtos = resProd.data || [];
    desenharLista();
  }

  el.querySelector('#comp-busca').addEventListener('input', (ev) => {
    busca = ev.target.value;
    desenharLista();
  });
  el.querySelector('#comp-filtro-status').addEventListener('change', (ev) => {
    filtroStatus = ev.target.value;
    desenharLista();
  });

  if (btnNova) {
    btnNova.addEventListener('click', () => {
      avisar('');
      compraAtiva = null;
      itensAtivos = [];
      vencimentos = [dataMaisDiasISO(30)];
      desenharDetalhe();
    });
  }

  btnVoltar.addEventListener('click', () => {
    avisar('');
    mostrarLista();
  });

  elLista.addEventListener('click', (ev) => {
    const btn = ev.target.closest('button[data-abrir-compra]');
    if (!btn) return;
    abrirCompra(btn.dataset.abrirCompra);
  });

  await carregarListasBase();
}

registrarTela('compras', {
  titulo: 'Compras',
  grupo: 'Operações',
  papeis: ['admin', 'estoquista', 'comprador', 'financeiro'],
  render: renderCompras,
});
