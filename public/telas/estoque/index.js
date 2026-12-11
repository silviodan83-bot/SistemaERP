// public/telas/estoque/index.js — Pacote P5: Saldos (estoque_saldo), Movimentações, Kardex e Baixas (F2)
import {
  registrarTela,
  fmt,
  esc,
  status,
  estado,
  mensagemErro,
} from '../../app.js';

const TAM_PAGINA = 12;

// ---------- Helpers puros (exportados para testes automatizados) ----------
export const podeMovimentarEstoque = (papeis = []) =>
  papeis.includes('admin') || papeis.includes('estoquista') || papeis.includes('comprador');

export const podeVerCustoEstoque = (papeis = []) =>
  papeis.includes('admin') || papeis.includes('estoquista') || papeis.includes('comprador') || papeis.includes('financeiro');

export function lerQuantidadeBR(valor) {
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

export function statusSaldoItem(item) {
  if (!item.ativo) return status('erro', 'Inativo');
  const saldo = Number(item.saldo_atual ?? 0);
  if (saldo <= 0) return status('erro', 'Sem saldo');
  if (item.abaixo_do_minimo || saldo < Number(item.estoque_minimo ?? 0)) {
    return status('alerta', 'Abaixo do mínimo');
  }
  return status('ok', 'Saldo regular');
}

export function rotuloOrigemMovimento(origem) {
  const mapa = {
    compra: 'Entrada de compra',
    venda: 'Baixa por venda',
    cancelamento: 'Estorno por cancelamento',
    ajuste: 'Ajuste manual',
    inventario: 'Acerto de inventário',
  };
  return mapa[origem] || origem || '—';
}

export function statusTipoMovimento(tipo, quantidade) {
  const qtd = Number(quantidade ?? 0);
  if (tipo === 'entrada' || (tipo === 'ajuste' && qtd > 0)) {
    return status('ok', tipo === 'ajuste' ? 'Ajuste (+)' : 'Entrada');
  }
  if (tipo === 'saida' || (tipo === 'ajuste' && qtd < 0)) {
    return status('alerta', tipo === 'ajuste' ? 'Ajuste (−)' : 'Saída / Baixa');
  }
  return status('info', 'Ajuste');
}

/** Calcula saldo sequencial acumulado (Ficha Kardex) a partir de movimentos em ordem cronológica. */
export function calcularKardex(movimentos = []) {
  const ordenados = [...movimentos].sort(
    (a, b) => new Date(a.criado_em || 0).getTime() - new Date(b.criado_em || 0).getTime()
  );
  let acumulado = 0;
  return ordenados.map((m) => {
    const qtd = Number(m.quantidade ?? 0);
    acumulado = Math.round((acumulado + qtd) * 10000) / 10000;
    return {
      ...m,
      entrada: qtd > 0 ? qtd : null,
      saida: qtd < 0 ? Math.abs(qtd) : null,
      saldo_acumulado: acumulado,
    };
  });
}

/** Valida e monta payload de movimentação manual compatível com RLS e trigger de 003_f2_estoque.sql. */
export function prepararMovimentoManual({
  empresaId,
  usuarioId,
  produto,
  operacao,
  sentido = 'entrada',
  quantidade,
  custo_unitario = 0,
  motivo,
  saldoAtual = null,
}) {
  if (!produto || !produto.id) {
    return { ok: false, erro: ['Selecione um produto.', 'Escolha o item físico que terá o saldo movimentado.'] };
  }
  if (produto.tipo === 'servico') {
    return {
      ok: false,
      erro: [
        'Serviços não controlam estoque físico.',
        'Registre e fature um pedido de venda para concluir a prestação do serviço.',
      ],
    };
  }

  const qtdAbs = lerQuantidadeBR(quantidade);
  if (qtdAbs === null || qtdAbs <= 0) {
    return { ok: false, erro: ['Quantidade inválida.', 'Informe uma quantidade positiva maior que zero.'] };
  }

  const custo = lerQuantidadeBR(custo_unitario ?? 0);
  if (custo === null || custo < 0) {
    return { ok: false, erro: ['Custo unitário inválido.', 'Informe um valor maior ou igual a zero.'] };
  }

  const motivoLimpo = String(motivo ?? '').trim();
  if (!motivoLimpo) {
    return {
      ok: false,
      erro: ['Informe o motivo da movimentação.', 'Todo ajuste, baixa manual ou inventário exige justificativa para auditoria.'],
    };
  }

  let tipo = 'ajuste';
  let origem = 'ajuste';
  let sinal = 1;

  if (operacao === 'entrada_manual') {
    tipo = 'entrada';
    origem = 'ajuste';
    sinal = 1;
  } else if (operacao === 'baixa_produto') {
    tipo = 'saida';
    origem = 'ajuste';
    sinal = -1;
  } else if (operacao === 'inventario') {
    tipo = 'ajuste';
    origem = 'inventario';
    sinal = sentido === 'saida' ? -1 : 1;
  } else {
    tipo = 'ajuste';
    origem = 'ajuste';
    sinal = sentido === 'saida' ? -1 : 1;
  }

  const qtdAssinada = Math.round(qtdAbs * sinal * 10000) / 10000;
  if (saldoAtual !== null && saldoAtual !== undefined) {
    const projetado = Number(saldoAtual) + qtdAssinada;
    if (projetado < -0.00001) {
      return {
        ok: false,
        erro: [
          `Saldo insuficiente para esta baixa (saldo atual: ${fmt.numero(saldoAtual)}).`,
          'Reduza a quantidade informada ou registre uma entrada antes da saída.',
        ],
      };
    }
  }

  return {
    ok: true,
    dados: {
      empresa_id: empresaId,
      produto_id: produto.id,
      tipo,
      quantidade: qtdAssinada,
      custo_unitario: Math.round(custo * 100) / 100,
      origem,
      motivo: motivoLimpo,
      criado_por: usuarioId,
    },
  };
}

function formatarDataHoraBR(iso) {
  if (!iso) return '—';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return fmt.data(iso);
  return `${d.toLocaleDateString('pt-BR')} ${d.toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' })}`;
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

// ============================================================================
// TELA PRINCIPAL: ESTOQUE (SALDOS + MOVIMENTAÇÕES / KARDEX + BAIXAS DE SERVIÇO)
// ============================================================================
export async function renderEstoque(el, { sessao, supabase }) {
  const podeMovimentar = podeMovimentarEstoque(sessao.papeis);
  const verCusto = podeVerCustoEstoque(sessao.papeis);

  let aba = 'saldos'; // 'saldos' | 'movimentos' | 'servicos'
  let saldos = [];
  let movimentos = [];
  let baixasServico = [];
  let kardexProdutoId = '';

  let buscaSaldos = '';
  let apenasAbaixoMinimo = false;
  let mostrarInativos = false;
  let pagSaldos = 1;

  let filtroTipoMov = '';
  let filtroOrigemMov = '';
  let pagMov = 1;

  el.innerHTML = `
    <div id="est-aviso" aria-live="polite" style="margin-bottom:var(--esp-3)"></div>

    <div class="grade-campos" id="est-indicadores" style="margin-bottom:var(--esp-4)"></div>

    <div class="acoes" role="tablist" aria-label="Visões de estoque" style="margin-bottom:var(--esp-4)">
      <button type="button" class="btn" role="tab" id="tab-saldos" aria-selected="true">Posição de saldos</button>
      <button type="button" class="btn btn-sec" role="tab" id="tab-movimentos" aria-selected="false">Movimentações e Kardex</button>
      <button type="button" class="btn btn-sec" role="tab" id="tab-servicos" aria-selected="false">Baixas de serviço</button>
    </div>

    ${podeMovimentar ? `
    <section class="card" id="secao-form-mov" aria-labelledby="mov-form-titulo">
      <h2 id="mov-form-titulo">Registrar movimentação ou baixa de estoque</h2>
      <form id="mov-form" novalidate>
        <div class="grade-campos">
          <div class="campo">
            <label for="mov-produto">Produto físico *</label>
            <select id="mov-produto" required>
              <option value="">Selecione um produto</option>
            </select>
          </div>
          <div class="campo">
            <label for="mov-operacao">Operação *</label>
            <select id="mov-operacao" required>
              <option value="entrada_manual">Entrada manual (+)</option>
              <option value="baixa_produto">Saída / Baixa de produto (−)</option>
              <option value="ajuste">Ajuste manual (+ ou −)</option>
              <option value="inventario">Acerto de inventário (+ ou −)</option>
            </select>
          </div>
          <div class="campo" id="campo-mov-sentido" hidden>
            <label for="mov-sentido">Sentido do ajuste *</label>
            <select id="mov-sentido">
              <option value="entrada">Somar ao saldo (+)</option>
              <option value="saida">Deduzir do saldo (−)</option>
            </select>
          </div>
          <div class="campo">
            <label for="mov-qtd">Quantidade *</label>
            <input type="text" id="mov-qtd" inputmode="decimal" required placeholder="Ex.: 10 ou 2,5">
            <small id="mov-saldo-dica" style="color:var(--cor-texto-suave);font-size:var(--tam-xs)">Selecione um produto para ver o saldo disponível.</small>
          </div>
          <div class="campo">
            <label for="mov-custo">Custo unitário (R$)</label>
            <input type="text" id="mov-custo" inputmode="decimal" value="0,00">
          </div>
          <div class="campo">
            <label for="mov-motivo">Motivo obrigatório *</label>
            <input type="text" id="mov-motivo" required placeholder="Ex.: Contagem física, consumo interno, avaria">
          </div>
        </div>
        <div class="acoes">
          <button type="submit" class="btn" id="mov-salvar">Registrar movimento</button>
        </div>
      </form>
    </section>` : ''}

    <section class="card" id="painel-saldos" aria-labelledby="saldos-titulo">
      <h2 id="saldos-titulo">Saldos físicos por produto</h2>
      <div class="grade-campos" style="margin-bottom:var(--esp-4);align-items:end">
        <div class="campo" style="margin-bottom:0">
          <label for="est-busca">Buscar produto</label>
          <input type="search" id="est-busca" placeholder="SKU ou nome do produto">
        </div>
        <div class="campo" style="margin-bottom:0">
          <label style="display:inline-flex;align-items:center;gap:var(--esp-2);cursor:pointer;margin:0">
            <input type="checkbox" id="est-abaixo" style="width:auto"> Apenas abaixo do estoque mínimo
          </label>
        </div>
        <div class="campo" style="margin-bottom:0">
          <label style="display:inline-flex;align-items:center;gap:var(--esp-2);cursor:pointer;margin:0">
            <input type="checkbox" id="est-inativos" style="width:auto"> Mostrar inativos
          </label>
        </div>
      </div>
      <div id="est-tabela-saldos">${estado.carregando('Consultando saldos')}</div>
    </section>

    <section class="card" id="painel-movimentos" aria-labelledby="mov-lista-titulo" hidden>
      <div class="acoes" style="justify-content:space-between;margin-bottom:var(--esp-3)">
        <h2 id="mov-lista-titulo" style="margin:0">Histórico de movimentações</h2>
        <button type="button" class="btn btn-sec" id="btn-limpar-kardex" hidden>Ver todos os produtos</button>
      </div>
      <div class="grade-campos" style="margin-bottom:var(--esp-4);align-items:end">
        <div class="campo" style="margin-bottom:0">
          <label for="mov-filtro-produto">Produto (Ficha Kardex com saldo acumulado)</label>
          <select id="mov-filtro-produto">
            <option value="">Todos os produtos</option>
          </select>
        </div>
        <div class="campo" style="margin-bottom:0">
          <label for="mov-filtro-tipo">Tipo</label>
          <select id="mov-filtro-tipo">
            <option value="">Todos</option>
            <option value="entrada">Entradas</option>
            <option value="saida">Saídas / Baixas</option>
            <option value="ajuste">Ajustes</option>
          </select>
        </div>
        <div class="campo" style="margin-bottom:0">
          <label for="mov-filtro-origem">Origem</label>
          <select id="mov-filtro-origem">
            <option value="">Todas as origens</option>
            <option value="compra">Compra</option>
            <option value="venda">Venda</option>
            <option value="cancelamento">Cancelamento</option>
            <option value="ajuste">Ajuste manual</option>
            <option value="inventario">Inventário</option>
          </select>
        </div>
      </div>
      <div id="est-tabela-movimentos">${estado.carregando('Consultando movimentações')}</div>
    </section>

    <section class="card" id="painel-servicos" aria-labelledby="srv-lista-titulo" hidden>
      <h2 id="srv-lista-titulo">Baixas de serviços prestados</h2>
      <p style="color:var(--cor-texto-suave);font-size:var(--tam-sm);margin-top:0">
        Serviços não mantêm estoque físico. A baixa é registrada automaticamente quando o pedido de venda é faturado.
      </p>
      <div id="est-tabela-servicos">${estado.carregando('Consultando serviços faturados')}</div>
    </section>
  `;

  const elAviso = el.querySelector('#est-aviso');
  const avisar = (html) => { elAviso.innerHTML = html; };

  function trocarAba(novaAba) {
    aba = novaAba;
    const abas = [
      ['saldos', '#tab-saldos', '#painel-saldos'],
      ['movimentos', '#tab-movimentos', '#painel-movimentos'],
      ['servicos', '#tab-servicos', '#painel-servicos'],
    ];
    for (const [id, selTab, selPainel] of abas) {
      const ativo = id === novaAba;
      const btnTab = el.querySelector(selTab);
      btnTab.className = ativo ? 'btn' : 'btn btn-sec';
      btnTab.setAttribute('aria-selected', String(ativo));
      el.querySelector(selPainel).hidden = !ativo;
    }
    const secForm = el.querySelector('#secao-form-mov');
    if (secForm) secForm.hidden = novaAba === 'servicos';
  }

  function desenharIndicadores() {
    const elInd = el.querySelector('#est-indicadores');
    const ativos = saldos.filter((s) => s.ativo);
    if (ativos.length === 0) {
      elInd.innerHTML = `
        <section class="card indicador" style="margin-bottom:0">
          <h2>Produtos com controle físico</h2>
          <p class="valor">${fmt.numero(null)}</p>
          <p style="margin:0;color:var(--cor-texto-suave);font-size:var(--tam-sm)">Cadastre produtos físicos para acompanhar saldos e reposição.</p>
        </section>
        <section class="card indicador" style="margin-bottom:0">
          <h2>Valor potencial em estoque</h2>
          <p class="valor">${fmt.brl(null)}</p>
          <p style="margin:0;color:var(--cor-texto-suave);font-size:var(--tam-sm)">Calculado sobre saldos reais existentes.</p>
        </section>
      `;
      return;
    }

    const abaixo = ativos.filter((s) => s.abaixo_do_minimo || Number(s.saldo_atual) < Number(s.estoque_minimo));
    const valorVendaTotal = ativos.reduce(
      (acc, s) => acc + Math.max(0, Number(s.saldo_atual ?? 0)) * Number(s.preco_venda ?? 0),
      0
    );

    elInd.innerHTML = `
      <section class="card indicador" style="margin-bottom:0">
        <h2>Produtos monitorados</h2>
        <p class="valor">${esc(fmt.numero(ativos.length))}</p>
        <p style="margin:0;color:var(--cor-texto-suave);font-size:var(--tam-sm)">Itens ativos na visão estoque_saldo.</p>
      </section>
      <section class="card indicador" style="margin-bottom:0">
        <h2>Itens para reposição</h2>
        <p class="valor">${esc(fmt.numero(abaixo.length))}</p>
        <p style="margin:0;font-size:var(--tam-sm)">${
          abaixo.length > 0
            ? status('alerta', `${fmt.numero(abaixo.length)} abaixo do mínimo`)
            : status('ok', 'Todos os itens dentro do mínimo')
        }</p>
      </section>
      <section class="card indicador" style="margin-bottom:0">
        <h2>Estoque a preço de venda</h2>
        <p class="valor">${esc(fmt.brl(valorVendaTotal))}</p>
        <p style="margin:0;color:var(--cor-texto-suave);font-size:var(--tam-sm)">Soma real de saldo atual × preço de venda.</p>
      </section>
    `;
  }

  function preencherSeletoresProduto() {
    const opcoes = saldos
      .filter((s) => s.ativo)
      .map((s) => `<option value="${esc(s.produto_id)}">${esc(s.sku)} — ${esc(s.nome)} (Saldo: ${esc(fmt.numero(s.saldo_atual))} ${esc(s.unidade)})</option>`)
      .join('');

    if (podeMovimentar) {
      const selMov = el.querySelector('#mov-produto');
      const atual = selMov.value;
      selMov.innerHTML = `<option value="">Selecione um produto</option>${opcoes}`;
      if (atual && saldos.some((s) => s.produto_id === atual)) selMov.value = atual;
    }

    const selKardex = el.querySelector('#mov-filtro-produto');
    const opcoesTodos = saldos
      .map((s) => `<option value="${esc(s.produto_id)}"${s.produto_id === kardexProdutoId ? ' selected' : ''}>${esc(s.sku)} — ${esc(s.nome)}</option>`)
      .join('');
    selKardex.innerHTML = `<option value="">Todos os produtos</option>${opcoesTodos}`;
    el.querySelector('#btn-limpar-kardex').hidden = !kardexProdutoId;
  }

  function atualizarDicaSaldoForm() {
    if (!podeMovimentar) return;
    const prodId = el.querySelector('#mov-produto').value;
    const elDica = el.querySelector('#mov-saldo-dica');
    const item = saldos.find((s) => s.produto_id === prodId);
    if (!item) {
      elDica.textContent = 'Selecione um produto para ver o saldo disponível.';
    } else {
      elDica.textContent = `Saldo atual: ${fmt.numero(item.saldo_atual)} ${item.unidade} · Mínimo: ${fmt.numero(item.estoque_minimo)} ${item.unidade}`;
    }
  }

  function desenharSaldos() {
    const elTab = el.querySelector('#est-tabela-saldos');
    if (saldos.length === 0) {
      elTab.innerHTML = estado.vazio(
        'Nenhum produto físico cadastrado.',
        'Cadastre itens do tipo Produto em Produtos e Serviços para iniciar o controle de saldos.'
      );
      return;
    }

    const termo = buscaSaldos.trim().toLowerCase();
    const filtrados = saldos.filter((s) => {
      if (!mostrarInativos && !s.ativo) return false;
      if (apenasAbaixoMinimo && !s.abaixo_do_minimo) return false;
      if (!termo) return true;
      return (s.sku || '').toLowerCase().includes(termo) || (s.nome || '').toLowerCase().includes(termo);
    });

    if (filtrados.length === 0) {
      elTab.innerHTML = estado.vazio(
        'Nenhum produto atende aos filtros selecionados.',
        'Desmarque o filtro de estoque mínimo ou altere os termos da busca.'
      );
      return;
    }

    const pag = paginar(filtrados, pagSaldos);
    pagSaldos = pag.pagina;

    elTab.innerHTML = `
      <div style="overflow-x:auto">
        <table>
          <thead>
            <tr>
              <th>SKU</th>
              <th>Produto</th>
              <th>Unid.</th>
              <th class="num">Estoque mínimo</th>
              <th class="num">Saldo atual</th>
              <th class="num">Preço de venda</th>
              <th>Situação</th>
              <th>Ações</th>
            </tr>
          </thead>
          <tbody>
            ${pag.itens.map((s) => `
              <tr>
                <td><code>${esc(s.sku)}</code></td>
                <td><strong>${esc(s.nome)}</strong></td>
                <td>${esc(s.unidade)}</td>
                <td class="num">${esc(fmt.numero(s.estoque_minimo))}</td>
                <td class="num"><strong>${esc(fmt.numero(s.saldo_atual))}</strong></td>
                <td class="num">${esc(fmt.brl(s.preco_venda))}</td>
                <td>${statusSaldoItem(s)}</td>
                <td>
                  <div class="acoes">
                    <button type="button" class="btn btn-sec" data-kardex="${esc(s.produto_id)}">Ficha Kardex</button>
                    ${podeMovimentar && s.ativo ? `<button type="button" class="btn btn-sec" data-movimentar="${esc(s.produto_id)}">Movimentar</button>` : ''}
                  </div>
                </td>
              </tr>
            `).join('')}
          </tbody>
        </table>
      </div>
      ${pag.total > TAM_PAGINA ? `
      <div class="acoes" style="justify-content:space-between;margin-top:var(--esp-4)">
        <button type="button" class="btn btn-sec" id="sal-ant"${pag.pagina <= 1 ? ' disabled' : ''}>Anterior</button>
        <span style="font-size:var(--tam-sm);color:var(--cor-texto-suave)">Página ${pag.pagina} de ${pag.totalPaginas}</span>
        <button type="button" class="btn btn-sec" id="sal-prox"${pag.pagina >= pag.totalPaginas ? ' disabled' : ''}>Próxima</button>
      </div>` : ''}
    `;

    elTab.querySelector('#sal-ant')?.addEventListener('click', () => { pagSaldos--; desenharSaldos(); });
    elTab.querySelector('#sal-prox')?.addEventListener('click', () => { pagSaldos++; desenharSaldos(); });
  }

  function desenharMovimentos() {
    const elTab = el.querySelector('#est-tabela-movimentos');
    const elTitulo = el.querySelector('#mov-lista-titulo');
    const mapaProd = new Map(saldos.map((s) => [s.produto_id, s]));

    if (kardexProdutoId) {
      const prod = mapaProd.get(kardexProdutoId);
      elTitulo.textContent = prod
        ? `Ficha Kardex: ${prod.sku} — ${prod.nome}`
        : 'Ficha Kardex do produto';

      const doProduto = movimentos.filter((m) => m.produto_id === kardexProdutoId);
      const kardexCompleto = calcularKardex(doProduto);
      const filtrado = kardexCompleto
        .filter((m) => (!filtroTipoMov || m.tipo === filtroTipoMov) && (!filtroOrigemMov || m.origem === filtroOrigemMov))
        .reverse(); // Mais recentes no topo mantendo saldo acumulado real de cada linha

      if (filtrado.length === 0) {
        elTab.innerHTML = estado.vazio(
          'Nenhuma movimentação registrada para este produto.',
          podeMovimentar
            ? 'Registre uma entrada de compra ou ajuste manual acima para iniciar o histórico.'
            : 'As entradas e baixas deste produto aparecerão aqui.'
        );
        return;
      }

      const pag = paginar(filtrado, pagMov);
      pagMov = pag.pagina;

      elTab.innerHTML = `
        <div style="overflow-x:auto">
          <table>
            <thead>
              <tr>
                <th>Data e hora</th>
                <th>Origem</th>
                <th>Tipo</th>
                <th class="num">Entrada</th>
                <th class="num">Saída</th>
                ${verCusto ? '<th class="num">Custo unit.</th>' : ''}
                <th class="num">Saldo acumulado</th>
                <th>Motivo</th>
              </tr>
            </thead>
            <tbody>
              ${pag.itens.map((m) => `
                <tr>
                  <td>${esc(formatarDataHoraBR(m.criado_em))}</td>
                  <td>${esc(rotuloOrigemMovimento(m.origem))}</td>
                  <td>${statusTipoMovimento(m.tipo, m.quantidade)}</td>
                  <td class="num">${m.entrada !== null ? `+ ${esc(fmt.numero(m.entrada))}` : '—'}</td>
                  <td class="num">${m.saida !== null ? `− ${esc(fmt.numero(m.saida))}` : '—'}</td>
                  ${verCusto ? `<td class="num">${esc(fmt.brl(m.custo_unitario))}</td>` : ''}
                  <td class="num"><strong>${esc(fmt.numero(m.saldo_acumulado))}</strong></td>
                  <td>${esc(m.motivo || '—')}</td>
                </tr>
              `).join('')}
            </tbody>
          </table>
        </div>
      `;
      return;
    }

    elTitulo.textContent = 'Histórico de movimentações';
    const filtrados = movimentos.filter((m) => {
      if (filtroTipoMov && m.tipo !== filtroTipoMov) return false;
      if (filtroOrigemMov && m.origem !== filtroOrigemMov) return false;
      return true;
    });

    if (movimentos.length === 0) {
      elTab.innerHTML = estado.vazio(
        'Nenhuma movimentação de estoque registrada ainda.',
        'Entradas de compras, baixas de vendas faturadas e ajustes manuais aparecerão aqui.'
      );
      return;
    }

    if (filtrados.length === 0) {
      elTab.innerHTML = estado.vazio(
        'Nenhuma movimentação encontrada para este filtro.',
        'Selecione outro tipo ou origem para visualizar os lançamentos.'
      );
      return;
    }

    const pag = paginar(filtrados, pagMov);
    pagMov = pag.pagina;

    elTab.innerHTML = `
      <div style="overflow-x:auto">
        <table>
          <thead>
            <tr>
              <th>Data e hora</th>
              <th>Produto</th>
              <th>Origem</th>
              <th>Tipo</th>
              <th class="num">Quantidade</th>
              ${verCusto ? '<th class="num">Custo unit.</th>' : ''}
              <th>Motivo</th>
            </tr>
          </thead>
          <tbody>
            ${pag.itens.map((m) => {
              const p = mapaProd.get(m.produto_id) || m.produtos || {};
              const qtd = Number(m.quantidade ?? 0);
              const textoQtd = qtd > 0 ? `+ ${fmt.numero(qtd)}` : `− ${fmt.numero(Math.abs(qtd))}`;
              return `
                <tr>
                  <td>${esc(formatarDataHoraBR(m.criado_em))}</td>
                  <td><strong>${esc(p.sku ? `${p.sku} — ${p.nome}` : (p.nome || m.produto_id))}</strong></td>
                  <td>${esc(rotuloOrigemMovimento(m.origem))}</td>
                  <td>${statusTipoMovimento(m.tipo, m.quantidade)}</td>
                  <td class="num"><strong>${esc(textoQtd)}</strong></td>
                  ${verCusto ? `<td class="num">${esc(fmt.brl(m.custo_unitario))}</td>` : ''}
                  <td>${esc(m.motivo || '—')}</td>
                </tr>
              `;
            }).join('')}
          </tbody>
        </table>
      </div>
      ${pag.total > TAM_PAGINA ? `
      <div class="acoes" style="justify-content:space-between;margin-top:var(--esp-4)">
        <button type="button" class="btn btn-sec" id="mov-ant"${pag.pagina <= 1 ? ' disabled' : ''}>Anterior</button>
        <span style="font-size:var(--tam-sm);color:var(--cor-texto-suave)">Página ${pag.pagina} de ${pag.totalPaginas}</span>
        <button type="button" class="btn btn-sec" id="mov-prox"${pag.pagina >= pag.totalPaginas ? ' disabled' : ''}>Próxima</button>
      </div>` : ''}
    `;

    elTab.querySelector('#mov-ant')?.addEventListener('click', () => { pagMov--; desenharMovimentos(); });
    elTab.querySelector('#mov-prox')?.addEventListener('click', () => { pagMov++; desenharMovimentos(); });
  }

  function desenharServicos() {
    const elTab = el.querySelector('#est-tabela-servicos');
    if (baixasServico.length === 0) {
      elTab.innerHTML = estado.vazio(
        'Nenhuma baixa de serviço faturada ainda.',
        'Quando um pedido de venda com itens do tipo Serviço for faturado, o registro aparecerá aqui.'
      );
      return;
    }

    elTab.innerHTML = `
      <div style="overflow-x:auto">
        <table>
          <thead>
            <tr>
              <th>Data do faturamento</th>
              <th>Pedido</th>
              <th>Serviço</th>
              <th class="num">Quantidade</th>
              <th class="num">Valor unitário</th>
              <th class="num">Subtotal</th>
              <th>Situação</th>
            </tr>
          </thead>
          <tbody>
            ${baixasServico.map((b) => `
              <tr>
                <td>${esc(formatarDataHoraBR(b.vendas?.faturada_em || b.created_at))}</td>
                <td><strong>Venda #${esc(b.vendas?.numero)}</strong></td>
                <td><code>${esc(b.produtos?.sku)}</code> — ${esc(b.produtos?.nome)}</td>
                <td class="num">${esc(fmt.numero(b.quantidade))} ${esc(b.produtos?.unidade || 'SV')}</td>
                <td class="num">${esc(fmt.brl(b.preco_unitario))}</td>
                <td class="num"><strong>${esc(fmt.brl(b.subtotal ?? (Number(b.quantidade) * Number(b.preco_unitario))))}</strong></td>
                <td>${status('ok', 'Serviço faturado')}</td>
              </tr>
            `).join('')}
          </tbody>
        </table>
      </div>
    `;
  }

  async function carregar() {
    const colMov = verCusto
      ? 'id, empresa_id, produto_id, tipo, quantidade, custo_unitario, origem, origem_id, motivo, criado_em, produtos(sku, nome, unidade)'
      : 'id, empresa_id, produto_id, tipo, quantidade, origem, origem_id, motivo, criado_em, produtos(sku, nome, unidade)';

    const [resSaldos, resMov, resServicos] = await Promise.all([
      supabase
        .from('estoque_saldo')
        .select('empresa_id, produto_id, sku, nome, unidade, estoque_minimo, preco_venda, ativo, saldo_atual, abaixo_do_minimo')
        .eq('empresa_id', sessao.empresaId)
        .order('nome', { ascending: true }),
      supabase
        .from('estoque_movimentos')
        .select(colMov)
        .eq('empresa_id', sessao.empresaId)
        .order('criado_em', { ascending: false })
        .limit(300),
      supabase
        .from('venda_itens')
        .select('id, quantidade, preco_unitario, subtotal, created_at, produtos!inner(id, sku, nome, unidade, tipo), vendas!inner(id, numero, status, faturada_em)')
        .eq('empresa_id', sessao.empresaId)
        .eq('produtos.tipo', 'servico')
        .eq('vendas.status', 'faturada')
        .order('created_at', { ascending: false })
        .limit(100),
    ]);

    if (resSaldos.error) {
      const [t, f] = mensagemErro(resSaldos.error);
      el.querySelector('#est-tabela-saldos').innerHTML = estado.erro(t, f);
      return;
    }

    saldos = resSaldos.data || [];
    movimentos = resMov.error ? [] : (resMov.data || []);
    baixasServico = resServicos.error ? [] : (resServicos.data || []);

    desenharIndicadores();
    preencherSeletoresProduto();
    atualizarDicaSaldoForm();
    desenharSaldos();

    if (resMov.error) {
      const [t, f] = mensagemErro(resMov.error);
      el.querySelector('#est-tabela-movimentos').innerHTML = estado.erro(t, f);
    } else {
      desenharMovimentos();
    }

    desenharServicos();
  }

  // Eventos de abas e filtros
  el.querySelector('#tab-saldos').addEventListener('click', () => trocarAba('saldos'));
  el.querySelector('#tab-movimentos').addEventListener('click', () => trocarAba('movimentos'));
  el.querySelector('#tab-servicos').addEventListener('click', () => trocarAba('servicos'));

  el.querySelector('#est-busca').addEventListener('input', (ev) => {
    buscaSaldos = ev.target.value;
    pagSaldos = 1;
    desenharSaldos();
  });
  el.querySelector('#est-abaixo').addEventListener('change', (ev) => {
    apenasAbaixoMinimo = ev.target.checked;
    pagSaldos = 1;
    desenharSaldos();
  });
  el.querySelector('#est-inativos').addEventListener('change', (ev) => {
    mostrarInativos = ev.target.checked;
    pagSaldos = 1;
    desenharSaldos();
  });

  el.querySelector('#mov-filtro-produto').addEventListener('change', (ev) => {
    kardexProdutoId = ev.target.value;
    el.querySelector('#btn-limpar-kardex').hidden = !kardexProdutoId;
    pagMov = 1;
    desenharMovimentos();
  });
  el.querySelector('#btn-limpar-kardex').addEventListener('click', () => {
    kardexProdutoId = '';
    el.querySelector('#mov-filtro-produto').value = '';
    el.querySelector('#btn-limpar-kardex').hidden = true;
    pagMov = 1;
    desenharMovimentos();
  });
  el.querySelector('#mov-filtro-tipo').addEventListener('change', (ev) => {
    filtroTipoMov = ev.target.value;
    pagMov = 1;
    desenharMovimentos();
  });
  el.querySelector('#mov-filtro-origem').addEventListener('change', (ev) => {
    filtroOrigemMov = ev.target.value;
    pagMov = 1;
    desenharMovimentos();
  });

  el.querySelector('#est-tabela-saldos').addEventListener('click', (ev) => {
    const btnKardex = ev.target.closest('button[data-kardex]');
    if (btnKardex) {
      kardexProdutoId = btnKardex.dataset.kardex;
      el.querySelector('#mov-filtro-produto').value = kardexProdutoId;
      el.querySelector('#btn-limpar-kardex').hidden = false;
      pagMov = 1;
      trocarAba('movimentos');
      desenharMovimentos();
      return;
    }

    const btnMov = ev.target.closest('button[data-movimentar]');
    if (btnMov && podeMovimentar) {
      const sel = el.querySelector('#mov-produto');
      sel.value = btnMov.dataset.movimentar;
      atualizarDicaSaldoForm();
      el.querySelector('#mov-qtd').focus();
    }
  });

  if (podeMovimentar) {
    el.querySelector('#mov-produto').addEventListener('change', atualizarDicaSaldoForm);
    el.querySelector('#mov-operacao').addEventListener('change', (ev) => {
      const op = ev.target.value;
      el.querySelector('#campo-mov-sentido').hidden = !(op === 'ajuste' || op === 'inventario');
    });

    el.querySelector('#mov-form').addEventListener('submit', async (ev) => {
      ev.preventDefault();
      avisar('');
      const prodId = el.querySelector('#mov-produto').value;
      const itemSaldo = saldos.find((s) => s.produto_id === prodId);
      const produto = itemSaldo
        ? { id: itemSaldo.produto_id, nome: itemSaldo.nome, tipo: 'produto' }
        : null;

      const prep = prepararMovimentoManual({
        empresaId: sessao.empresaId,
        usuarioId: sessao.usuario.id,
        produto,
        operacao: el.querySelector('#mov-operacao').value,
        sentido: el.querySelector('#mov-sentido').value,
        quantidade: el.querySelector('#mov-qtd').value,
        custo_unitario: el.querySelector('#mov-custo').value,
        motivo: el.querySelector('#mov-motivo').value,
        saldoAtual: itemSaldo ? Number(itemSaldo.saldo_atual) : null,
      });

      if (!prep.ok) {
        avisar(estado.erro(prep.erro[0], prep.erro[1]));
        return;
      }

      const btn = el.querySelector('#mov-salvar');
      btn.disabled = true;
      try {
        const { error } = await supabase.from('estoque_movimentos').insert(prep.dados);
        if (error) {
          const [t, f] = mensagemErro(error);
          avisar(estado.erro(t, f));
          return;
        }
        el.querySelector('#mov-qtd').value = '';
        el.querySelector('#mov-motivo').value = '';
        avisar(estado.sucesso('Movimentação de estoque registrada.'));
        await carregar();
      } finally {
        btn.disabled = false;
      }
    });
  }

  await carregar();
}

registrarTela('estoque', {
  titulo: 'Estoque',
  grupo: 'Operações',
  papeis: ['admin', 'estoquista', 'comprador', 'vendedor'],
  render: renderEstoque,
});
