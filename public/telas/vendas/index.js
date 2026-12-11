// public/telas/vendas/index.js — Pacote P5: Pedidos de Venda, Itens e RPCs faturar_venda / cancelar_venda (F3/F7)
import {
  registrarTela,
  fmt,
  esc,
  status,
  estado,
  mensagemErro,
} from '../../app.js';

// ---------- Helpers puros (exportados para testes automatizados) ----------
export const podeEditarVendas = (papeis = []) =>
  papeis.includes('admin') || papeis.includes('vendedor');

export const podeCancelarVenda = (papeis = []) =>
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

export function statusVendaPill(st) {
  const mapa = {
    orcamento: ['info', 'Orçamento'],
    pedido: ['alerta', 'Pedido confirmado'],
    faturada: ['ok', 'Faturada'],
    cancelada: ['erro', 'Cancelada'],
  };
  const [tipo, texto] = mapa[st] || ['info', st || '—'];
  return status(tipo, texto);
}

export function calcularTotaisVenda(itens = [], desconto = 0) {
  const subtotalItens = itens.reduce((acc, it) => {
    const sub = it.subtotal !== undefined && it.subtotal !== null
      ? Number(it.subtotal)
      : Number(it.quantidade ?? 0) * Number(it.preco_unitario ?? 0);
    return acc + (Number.isFinite(sub) ? sub : 0);
  }, 0);
  const desc = Math.max(0, Number(desconto || 0));
  const total = Math.round((subtotalItens - desc) * 100) / 100;
  return {
    subtotalItens: Math.round(subtotalItens * 100) / 100,
    desconto: Math.round(desc * 100) / 100,
    total,
  };
}

export function validarCabecalhoVenda({ cliente_id, forma_pagamento, parcelas, desconto }) {
  if (!cliente_id) {
    return { ok: false, erro: ['Selecione o cliente da venda.', 'Escolha um cliente ativo antes de salvar.'] };
  }
  const forma = String(forma_pagamento ?? '').trim();
  if (!forma) {
    return { ok: false, erro: ['Informe a forma de pagamento.', 'Selecione boleto, PIX, cartão ou transferência.'] };
  }
  const parc = parseInt(parcelas, 10);
  if (!Number.isInteger(parc) || parc < 1 || parc > 12) {
    return { ok: false, erro: ['Número de parcelas inválido.', 'Informe entre 1 e 12 parcelas.'] };
  }
  const desc = lerNumeroBR(desconto ?? 0);
  if (desc === null || desc < 0) {
    return { ok: false, erro: ['Desconto inválido.', 'Informe um desconto maior ou igual a zero.'] };
  }
  return {
    ok: true,
    dados: {
      cliente_id,
      forma_pagamento: forma,
      parcelas: parc,
      desconto: Math.round(desc * 100) / 100,
    },
  };
}

export function validarItemVenda({ produto_id, quantidade }) {
  if (!produto_id) {
    return { ok: false, erro: ['Selecione um produto ou serviço.', 'Escolha um item ativo do catálogo.'] };
  }
  const qtd = lerNumeroBR(quantidade);
  if (qtd === null || qtd <= 0) {
    return { ok: false, erro: ['Quantidade inválida.', 'Informe uma quantidade maior que zero.'] };
  }
  return { ok: true, dados: { produto_id, quantidade: Math.round(qtd * 10000) / 10000 } };
}

/** Traduz mensagens das RPCs faturar_venda / cancelar_venda e triggers F3/F7 para tom de voz da marca. */
export function traduzirErroVenda(e) {
  const msg = e?.message || '';
  if (/Estoque insuficiente/i.test(msg)) {
    return [msg, 'Registre uma entrada de compra ou ajuste de estoque antes de faturar.'];
  }
  if (/Total (calculado )?da venda inv[áa]lido/i.test(msg)) {
    return ['Não foi possível faturar o pedido.', 'Adicione ao menos um item e verifique se o desconto não supera o subtotal.'];
  }
  if (/status "pedido"|Apenas vendas em estado/i.test(msg)) {
    return ['Confirme o orçamento como pedido antes de faturar.', 'Clique em Confirmar pedido e tente faturar novamente.'];
  }
  return mensagemErro(e);
}

// ============================================================================
// TELA PRINCIPAL: VENDAS E ORÇAMENTOS
// ============================================================================
export async function renderVendas(el, { sessao, supabase }) {
  const podeEditar = podeEditarVendas(sessao.papeis);
  const podeCancelar = podeCancelarVenda(sessao.papeis);

  let vendas = [];
  let clientes = [];
  let produtos = [];
  let vendaAtiva = null;
  let itensAtivos = [];
  let busca = '';
  let filtroStatus = '';

  el.innerHTML = `
    <div id="ven-aviso" aria-live="polite" style="margin-bottom:var(--esp-3)"></div>

    <div class="acoes" style="justify-content:space-between;margin-bottom:var(--esp-4)">
      <div class="acoes">
        ${podeEditar ? '<button type="button" class="btn" id="btn-nova-venda">+ Nova venda / orçamento</button>' : ''}
      </div>
      <button type="button" class="btn btn-sec" id="btn-voltar-lista" hidden>Voltar para a listagem</button>
    </div>

    <section id="ven-lista-card" class="card" aria-labelledby="ven-lista-titulo">
      <h2 id="ven-lista-titulo">Pedidos de venda e orçamentos</h2>
      <div class="grade-campos" style="margin-bottom:var(--esp-4);align-items:end">
        <div class="campo" style="margin-bottom:0">
          <label for="ven-busca">Buscar pedido</label>
          <input type="search" id="ven-busca" placeholder="Número do pedido ou nome do cliente">
        </div>
        <div class="campo" style="margin-bottom:0">
          <label for="ven-filtro-status">Situação</label>
          <select id="ven-filtro-status">
            <option value="">Todas</option>
            <option value="orcamento">Orçamento</option>
            <option value="pedido">Pedido confirmado</option>
            <option value="faturada">Faturada</option>
            <option value="cancelada">Cancelada</option>
          </select>
        </div>
      </div>
      <div id="ven-lista">${estado.carregando('Carregando vendas')}</div>
    </section>

    <div id="ven-detalhe" hidden></div>
  `;

  const elAviso = el.querySelector('#ven-aviso');
  const elListaCard = el.querySelector('#ven-lista-card');
  const elLista = el.querySelector('#ven-lista');
  const elDetalhe = el.querySelector('#ven-detalhe');
  const btnVoltar = el.querySelector('#btn-voltar-lista');
  const btnNova = el.querySelector('#btn-nova-venda');

  const avisar = (html) => { elAviso.innerHTML = html; };

  function mostrarLista() {
    vendaAtiva = null;
    itensAtivos = [];
    elDetalhe.hidden = true;
    elDetalhe.innerHTML = '';
    elListaCard.hidden = false;
    btnVoltar.hidden = true;
    if (btnNova) btnNova.hidden = false;
  }

  function desenharLista() {
    if (vendas.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhuma venda registrada ainda.',
        podeEditar
          ? 'Clique em + Nova venda / orçamento para montar seu primeiro pedido.'
          : 'Os orçamentos e pedidos faturados da empresa aparecerão aqui.'
      );
      return;
    }

    const termo = busca.trim().toLowerCase();
    const filtradas = vendas.filter((v) => {
      if (filtroStatus && v.status !== filtroStatus) return false;
      if (!termo) return true;
      return (
        String(v.numero || '').includes(termo) ||
        (v.clientes?.nome || '').toLowerCase().includes(termo)
      );
    });

    if (filtradas.length === 0) {
      elLista.innerHTML = estado.vazio(
        'Nenhuma venda encontrada para este filtro.',
        'Altere a busca ou limpe o filtro de situação.'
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
              <th>Cliente</th>
              <th>Pagamento</th>
              <th class="num">Parcelas</th>
              <th class="num">Total</th>
              <th>Situação</th>
              <th>Ações</th>
            </tr>
          </thead>
          <tbody>
            ${filtradas.map((v) => `
              <tr>
                <td><strong>#${esc(v.numero)}</strong></td>
                <td>${esc(fmt.data(v.created_at))}</td>
                <td>${esc(v.clientes?.nome || '—')}</td>
                <td>${esc((v.forma_pagamento || '—').toUpperCase())}</td>
                <td class="num">${esc(fmt.numero(v.parcelas))}×</td>
                <td class="num"><strong>${esc(fmt.brl(v.total))}</strong></td>
                <td>${statusVendaPill(v.status)}</td>
                <td>
                  <button type="button" class="btn btn-sec" data-abrir-venda="${esc(v.id)}">${
                    podeEditar && (v.status === 'orcamento' || v.status === 'pedido') ? 'Abrir / Editar' : 'Visualizar'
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

    const editavel = podeEditar && (!vendaAtiva || vendaAtiva.status === 'orcamento' || vendaAtiva.status === 'pedido');
    const st = vendaAtiva?.status || 'orcamento';
    const totais = calcularTotaisVenda(itensAtivos, vendaAtiva?.desconto ?? 0);

    const opcoesClientes = clientes
      .filter((c) => c.ativo || c.id === vendaAtiva?.cliente_id)
      .map((c) => `<option value="${esc(c.id)}"${c.id === vendaAtiva?.cliente_id ? ' selected' : ''}>${esc(c.nome)} (${esc(fmt.documento(c.documento) || c.documento)})</option>`)
      .join('');

    const opcoesProdutos = produtos
      .filter((p) => p.ativo)
      .map((p) => `<option value="${esc(p.id)}">${esc(p.sku)} — ${esc(p.nome)} (${p.tipo === 'servico' ? 'Serviço' : 'Produto'} · ${esc(fmt.brl(p.preco_venda))})</option>`)
      .join('');

    elDetalhe.innerHTML = `
      <section class="card" aria-labelledby="ven-det-titulo">
        <div class="acoes" style="justify-content:space-between;margin-bottom:var(--esp-3)">
          <div>
            <h2 id="ven-det-titulo" style="margin-bottom:var(--esp-1)">${vendaAtiva ? `Venda #${esc(vendaAtiva.numero)}` : 'Nova venda / orçamento'}</h2>
            ${statusVendaPill(st)}
          </div>
          ${vendaAtiva?.faturada_em ? `<span style="color:var(--cor-texto-suave);font-size:var(--tam-sm)">Faturada em ${esc(fmt.data(vendaAtiva.faturada_em))}</span>` : ''}
        </div>

        <form id="ven-cab-form" novalidate>
          <div class="grade-campos">
            <div class="campo">
              <label for="ven-cliente">Cliente *</label>
              <select id="ven-cliente" required${editavel ? '' : ' disabled'}>
                <option value="">Selecione um cliente</option>
                ${opcoesClientes}
              </select>
            </div>
            <div class="campo">
              <label for="ven-forma">Forma de pagamento *</label>
              <select id="ven-forma" required${editavel ? '' : ' disabled'}>
                <option value="boleto"${vendaAtiva?.forma_pagamento === 'boleto' ? ' selected' : ''}>Boleto</option>
                <option value="pix"${vendaAtiva?.forma_pagamento === 'pix' ? ' selected' : ''}>PIX</option>
                <option value="cartao"${vendaAtiva?.forma_pagamento === 'cartao' ? ' selected' : ''}>Cartão</option>
                <option value="transferencia"${vendaAtiva?.forma_pagamento === 'transferencia' ? ' selected' : ''}>Transferência</option>
              </select>
            </div>
            <div class="campo">
              <label for="ven-parcelas">Parcelas (1 a 12) *</label>
              <input type="number" id="ven-parcelas" min="1" max="12" value="${esc(vendaAtiva?.parcelas ?? 1)}" required${editavel ? '' : ' disabled'}>
            </div>
            <div class="campo">
              <label for="ven-desconto">Desconto (R$)</label>
              <input type="text" id="ven-desconto" inputmode="decimal" value="${esc(Number(vendaAtiva?.desconto ?? 0).toFixed(2).replace('.', ','))}"${editavel ? '' : ' disabled'}>
            </div>
          </div>
          <div class="campo">
            <label for="ven-obs">Observações</label>
            <textarea id="ven-obs" rows="2"${editavel ? '' : ' disabled'} placeholder="Condições comerciais ou observações do pedido">${esc(vendaAtiva?.observacao || '')}</textarea>
          </div>
          ${editavel ? `
          <div class="acoes">
            <button type="submit" class="btn" id="ven-salvar-cab">${vendaAtiva ? 'Salvar dados do pedido' : 'Criar orçamento e adicionar itens'}</button>
          </div>` : ''}
        </form>
      </section>

      ${vendaAtiva ? `
      <section class="card" aria-labelledby="ven-itens-titulo">
        <h2 id="ven-itens-titulo">Itens do pedido</h2>
        ${editavel ? `
        <form id="ven-item-form" class="grade-campos" style="align-items:end;margin-bottom:var(--esp-4)" novalidate>
          <div class="campo" style="margin-bottom:0">
            <label for="ven-item-prod">Produto ou serviço *</label>
            <select id="ven-item-prod" required>
              <option value="">Selecione do catálogo</option>
              ${opcoesProdutos}
            </select>
          </div>
          <div class="campo" style="margin-bottom:0">
            <label for="ven-item-qtd">Quantidade *</label>
            <input type="text" id="ven-item-qtd" inputmode="decimal" value="1" required>
          </div>
          <div class="acoes">
            <button type="submit" class="btn" id="ven-add-item">Adicionar item</button>
          </div>
        </form>` : ''}

        <div id="ven-itens-tabela">
          ${itensAtivos.length === 0
            ? estado.vazio('Nenhum item incluído neste pedido.', editavel ? 'Selecione um produto ou serviço acima para calcular o total.' : '')
            : `
            <div style="overflow-x:auto">
              <table>
                <thead>
                  <tr>
                    <th>SKU</th>
                    <th>Produto / Serviço</th>
                    <th>Tipo</th>
                    <th class="num">Qtd</th>
                    <th class="num">Preço unit.</th>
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
                      <td class="num">${esc(fmt.brl(it.preco_unitario))}</td>
                      <td class="num"><strong>${esc(fmt.brl(it.subtotal ?? (Number(it.quantidade) * Number(it.preco_unitario))))}</strong></td>
                      ${editavel ? `<td><button type="button" class="btn btn-sec" data-remover-item="${esc(it.id)}">Remover</button></td>` : ''}
                    </tr>
                  `).join('')}
                </tbody>
              </table>
            </div>`}
        </div>

        <div style="margin-top:var(--esp-4);display:flex;flex-direction:column;align-items:flex-end;gap:var(--esp-1)">
          <div style="font-size:var(--tam-sm);color:var(--cor-texto-suave)">Subtotal dos itens: <strong class="valor">${esc(fmt.brl(totais.subtotalItens))}</strong></div>
          ${totais.desconto > 0 ? `<div style="font-size:var(--tam-sm);color:var(--cor-texto-suave)">Desconto: <strong class="valor">− ${esc(fmt.brl(totais.desconto))}</strong></div>` : ''}
          <div style="font-size:var(--tam-lg);font-family:var(--fonte-titulo)">Total do pedido: <strong class="valor">${esc(fmt.brl(totais.total))}</strong></div>
        </div>
      </section>

      <section class="card" aria-labelledby="ven-acoes-titulo">
        <h2 id="ven-acoes-titulo">Ações do pedido</h2>
        <div class="acoes">
          ${podeEditar && st === 'orcamento' ? '<button type="button" class="btn btn-sec" id="ven-btn-confirmar">Confirmar pedido</button>' : ''}
          ${podeEditar && st === 'pedido' ? '<button type="button" class="btn" id="ven-btn-faturar">Faturar venda (baixar estoque e gerar receber)</button>' : ''}
          ${podeCancelar && st !== 'cancelada' ? '<button type="button" class="btn btn-perigo" id="ven-btn-cancelar">Cancelar venda</button>' : ''}
          ${podeCancelar && st === 'orcamento' ? '<button type="button" class="btn btn-sec" id="ven-btn-excluir">Excluir orçamento</button>' : ''}
        </div>
        ${st === 'orcamento' ? '<p style="margin:var(--esp-2) 0 0;font-size:var(--tam-sm);color:var(--cor-texto-suave)">Confirme o orçamento como pedido para liberar o faturamento.</p>' : ''}
        ${st === 'faturada' ? '<p style="margin:var(--esp-2) 0 0;font-size:var(--tam-sm);color:var(--cor-texto-suave)">Estoque baixado e títulos a receber gerados. Apenas Administração pode cancelar uma venda faturada.</p>' : ''}
      </section>` : ''}
    `;

    ligarEventosDetalhe();
  }

  async function sincronizarTotalVenda(vendaId, desconto) {
    const { data: itens, error: errItens } = await supabase
      .from('venda_itens')
      .select('id, quantidade, preco_unitario, subtotal, produto_id, produtos(id, sku, nome, unidade, tipo)')
      .eq('venda_id', vendaId)
      .eq('empresa_id', sessao.empresaId)
      .order('created_at', { ascending: true });
    if (errItens) throw errItens;

    itensAtivos = itens || [];
    const { total } = calcularTotaisVenda(itensAtivos, desconto);
    const totalSeguro = Math.max(0, total);
    const { error: errUpd } = await supabase
      .from('vendas')
      .update({ total: totalSeguro })
      .eq('id', vendaId)
      .eq('empresa_id', sessao.empresaId);
    if (errUpd) throw errUpd;
    if (vendaAtiva) vendaAtiva.total = totalSeguro;
  }

  async function abrirVenda(id) {
    avisar('');
    const [resV, resI] = await Promise.all([
      supabase
        .from('vendas')
        .select('*, clientes(id, nome, documento)')
        .eq('id', id)
        .eq('empresa_id', sessao.empresaId)
        .single(),
      supabase
        .from('venda_itens')
        .select('id, venda_id, produto_id, quantidade, preco_unitario, subtotal, produtos(id, sku, nome, unidade, tipo)')
        .eq('venda_id', id)
        .eq('empresa_id', sessao.empresaId)
        .order('created_at', { ascending: true }),
    ]);
    if (resV.error || resI.error) {
      const [t, f] = traduzirErroVenda(resV.error || resI.error);
      avisar(estado.erro(t, f));
      return;
    }
    vendaAtiva = resV.data;
    itensAtivos = resI.data || [];
    desenharDetalhe();
  }

  function ligarEventosDetalhe() {
    const formCab = elDetalhe.querySelector('#ven-cab-form');
    if (formCab && podeEditar) {
      formCab.addEventListener('submit', async (ev) => {
        ev.preventDefault();
        avisar('');
        const validacao = validarCabecalhoVenda({
          cliente_id: elDetalhe.querySelector('#ven-cliente').value,
          forma_pagamento: elDetalhe.querySelector('#ven-forma').value,
          parcelas: elDetalhe.querySelector('#ven-parcelas').value,
          desconto: elDetalhe.querySelector('#ven-desconto').value,
        });
        if (!validacao.ok) {
          avisar(estado.erro(validacao.erro[0], validacao.erro[1]));
          return;
        }
        const observacao = elDetalhe.querySelector('#ven-obs').value.trim() || null;
        const btn = elDetalhe.querySelector('#ven-salvar-cab');
        btn.disabled = true;

        try {
          if (!vendaAtiva) {
            const { data, error } = await supabase
              .from('vendas')
              .insert({
                ...validacao.dados,
                observacao,
                empresa_id: sessao.empresaId,
                vendedor_id: sessao.usuario.id,
                status: 'orcamento',
                total: 0,
              })
              .select('id')
              .single();
            if (error) {
              const [t, f] = traduzirErroVenda(error);
              avisar(estado.erro(t, f));
              return;
            }
            avisar(estado.sucesso('Orçamento criado. Adicione os itens abaixo.'));
            await carregarListasBase();
            await abrirVenda(data.id);
          } else {
            const { total } = calcularTotaisVenda(itensAtivos, validacao.dados.desconto);
            const { error } = await supabase
              .from('vendas')
              .update({ ...validacao.dados, observacao, total: Math.max(0, total) })
              .eq('id', vendaAtiva.id)
              .eq('empresa_id', sessao.empresaId);
            if (error) {
              const [t, f] = traduzirErroVenda(error);
              avisar(estado.erro(t, f));
              return;
            }
            avisar(estado.sucesso('Dados da venda salvos.'));
            await carregarListasBase();
            await abrirVenda(vendaAtiva.id);
          }
        } finally {
          btn.disabled = false;
        }
      });
    }

    const formItem = elDetalhe.querySelector('#ven-item-form');
    if (formItem && podeEditar && vendaAtiva) {
      formItem.addEventListener('submit', async (ev) => {
        ev.preventDefault();
        avisar('');
        const validacao = validarItemVenda({
          produto_id: elDetalhe.querySelector('#ven-item-prod').value,
          quantidade: elDetalhe.querySelector('#ven-item-qtd').value,
        });
        if (!validacao.ok) {
          avisar(estado.erro(validacao.erro[0], validacao.erro[1]));
          return;
        }
        const prod = produtos.find((p) => p.id === validacao.dados.produto_id);
        const btn = elDetalhe.querySelector('#ven-add-item');
        btn.disabled = true;
        try {
          // O trigger fn_bloquear_itens_venda_fechada sobrescreve preco_unitario com produtos.preco_venda no servidor
          const { error } = await supabase.from('venda_itens').insert({
            empresa_id: sessao.empresaId,
            venda_id: vendaAtiva.id,
            produto_id: validacao.dados.produto_id,
            quantidade: validacao.dados.quantidade,
            preco_unitario: Number(prod?.preco_venda ?? 0),
          });
          if (error) {
            const [t, f] = traduzirErroVenda(error);
            avisar(estado.erro(t, f));
            return;
          }
          await sincronizarTotalVenda(vendaAtiva.id, vendaAtiva.desconto);
          avisar(estado.sucesso('Item adicionado ao pedido.'));
          await carregarListasBase();
          await abrirVenda(vendaAtiva.id);
        } finally {
          btn.disabled = false;
        }
      });
    }

    elDetalhe.querySelector('#ven-itens-tabela')?.addEventListener('click', async (ev) => {
      const btn = ev.target.closest('button[data-remover-item]');
      if (!btn || !vendaAtiva) return;
      btn.disabled = true;
      const { error } = await supabase
        .from('venda_itens')
        .delete()
        .eq('id', btn.dataset.removerItem)
        .eq('empresa_id', sessao.empresaId);
      if (error) {
        btn.disabled = false;
        const [t, f] = traduzirErroVenda(error);
        avisar(estado.erro(t, f));
        return;
      }
      await sincronizarTotalVenda(vendaAtiva.id, vendaAtiva.desconto);
      avisar(estado.sucesso('Item removido.'));
      await carregarListasBase();
      await abrirVenda(vendaAtiva.id);
    });

    elDetalhe.querySelector('#ven-btn-confirmar')?.addEventListener('click', async (ev) => {
      if (!vendaAtiva) return;
      if (itensAtivos.length === 0) {
        avisar(estado.erro('Adicione pelo menos um item antes de confirmar.', 'Inclua produtos ou serviços para gerar o pedido.'));
        return;
      }
      const btn = ev.currentTarget;
      btn.disabled = true;
      const { error } = await supabase
        .from('vendas')
        .update({ status: 'pedido' })
        .eq('id', vendaAtiva.id)
        .eq('empresa_id', sessao.empresaId);
      btn.disabled = false;
      if (error) {
        const [t, f] = traduzirErroVenda(error);
        avisar(estado.erro(t, f));
        return;
      }
      avisar(estado.sucesso('Pedido confirmado. Agora você pode faturar a venda.'));
      await carregarListasBase();
      await abrirVenda(vendaAtiva.id);
    });

    elDetalhe.querySelector('#ven-btn-faturar')?.addEventListener('click', async (ev) => {
      if (!vendaAtiva) return;
      if (itensAtivos.length === 0) {
        avisar(estado.erro('Não há itens no pedido.', 'Adicione itens antes de faturar.'));
        return;
      }
      const btn = ev.currentTarget;
      btn.disabled = true;
      btn.classList.add('carregando');
      try {
        await sincronizarTotalVenda(vendaAtiva.id, vendaAtiva.desconto);
        const { error } = await supabase.rpc('faturar_venda', { p_venda_id: vendaAtiva.id });
        if (error) {
          const [t, f] = traduzirErroVenda(error);
          avisar(estado.erro(t, f));
          return;
        }
        avisar(estado.sucesso('Venda faturada. Estoque movimentado e títulos a receber gerados.'));
        await carregarListasBase();
        await abrirVenda(vendaAtiva.id);
      } finally {
        btn.disabled = false;
        btn.classList.remove('carregando');
      }
    });

    elDetalhe.querySelector('#ven-btn-cancelar')?.addEventListener('click', async (ev) => {
      if (!vendaAtiva) return;
      const motivo = window.prompt('Informe o motivo do cancelamento desta venda:');
      if (motivo === null) return;
      if (!motivo.trim()) {
        avisar(estado.erro('Motivo obrigatório para cancelar.', 'Informe a justificativa do cancelamento.'));
        return;
      }
      const btn = ev.currentTarget;
      btn.disabled = true;
      const { error } = await supabase.rpc('cancelar_venda', {
        p_venda_id: vendaAtiva.id,
        p_motivo: motivo.trim(),
      });
      btn.disabled = false;
      if (error) {
        const [t, f] = traduzirErroVenda(error);
        avisar(estado.erro(t, f));
        return;
      }
      avisar(estado.sucesso('Venda cancelada e estornos processados.'));
      await carregarListasBase();
      await abrirVenda(vendaAtiva.id);
    });

    elDetalhe.querySelector('#ven-btn-excluir')?.addEventListener('click', async (ev) => {
      if (!vendaAtiva || vendaAtiva.status !== 'orcamento') return;
      if (!window.confirm(`Excluir o orçamento #${vendaAtiva.numero}?`)) return;
      const btn = ev.currentTarget;
      btn.disabled = true;
      const { error } = await supabase
        .from('vendas')
        .delete()
        .eq('id', vendaAtiva.id)
        .eq('empresa_id', sessao.empresaId);
      btn.disabled = false;
      if (error) {
        const [t, f] = traduzirErroVenda(error);
        avisar(estado.erro(t, f));
        return;
      }
      avisar(estado.sucesso('Orçamento excluído.'));
      mostrarLista();
      await carregarListasBase();
    });
  }

  async function carregarListasBase() {
    const [resVendas, resCli, resProd] = await Promise.all([
      supabase
        .from('vendas')
        .select('id, numero, cliente_id, status, desconto, parcelas, forma_pagamento, total, faturada_em, created_at, clientes(nome)')
        .eq('empresa_id', sessao.empresaId)
        .order('numero', { ascending: false })
        .limit(200),
      supabase
        .from('clientes')
        .select('id, nome, documento, ativo')
        .eq('empresa_id', sessao.empresaId)
        .order('nome', { ascending: true }),
      supabase
        .from('produtos')
        .select('id, sku, nome, tipo, unidade, preco_venda, ativo')
        .eq('empresa_id', sessao.empresaId)
        .order('nome', { ascending: true }),
    ]);

    if (resVendas.error) {
      const [t, f] = traduzirErroVenda(resVendas.error);
      elLista.innerHTML = estado.erro(t, f);
      return;
    }

    vendas = resVendas.data || [];
    clientes = resCli.data || [];
    produtos = resProd.data || [];
    desenharLista();
  }

  el.querySelector('#ven-busca').addEventListener('input', (ev) => {
    busca = ev.target.value;
    desenharLista();
  });
  el.querySelector('#ven-filtro-status').addEventListener('change', (ev) => {
    filtroStatus = ev.target.value;
    desenharLista();
  });

  if (btnNova) {
    btnNova.addEventListener('click', () => {
      avisar('');
      vendaAtiva = null;
      itensAtivos = [];
      desenharDetalhe();
    });
  }

  btnVoltar.addEventListener('click', () => {
    avisar('');
    mostrarLista();
  });

  elLista.addEventListener('click', (ev) => {
    const btn = ev.target.closest('button[data-abrir-venda]');
    if (!btn) return;
    abrirVenda(btn.dataset.abrirVenda);
  });

  await carregarListasBase();
}

registrarTela('vendas', {
  titulo: 'Vendas',
  grupo: 'Operações',
  papeis: ['admin', 'vendedor', 'financeiro'],
  render: renderVendas,
});
