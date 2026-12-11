// public/telas/organizacao/index.js — Administração SaaS (Fase 1)
// Telas: Empresa e Membros, Planos e Assinatura, Auditoria (grupo 'Administração', papeis: ['admin'])
import {
  registrarTela,
  PAPEIS,
  normalizarPapel,
  fmt,
  esc,
  status,
  estado,
  mensagemErro,
  validarCNPJ,
  trocarEmpresa,
} from '../../app.js';

const ROTULO_PAPEL = {
  admin: 'Administrador',
  financeiro: 'Financeiro',
  vendedor: 'Vendedor',
  estoquista: 'Estoquista',
  comprador: 'Comprador',
};

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// ---------------------------------------------------------------------------
// 1. EMPRESA E MEMBROS
// ---------------------------------------------------------------------------
registrarTela('empresa-membros', {
  titulo: 'Empresa e Membros',
  grupo: 'Administração',
  papeis: ['admin'],
  render: async (el, { sessao, supabase }) => {
    const empId = sessao.empresaId;
    if (!empId) {
      el.innerHTML = estado.vazio('Nenhuma empresa selecionada.', 'Crie ou selecione uma empresa para gerenciar.');
      return;
    }

    const [{ data: emp, error: errEmp }, { data: membros, error: errMem }] = await Promise.all([
      supabase.from('empresas').select('id, nome, cnpj, endereco, telefone, email, ativo').eq('id', empId).single(),
      supabase.from('membros').select('id, user_id, papel, ativo, created_at').eq('empresa_id', empId).order('created_at', { ascending: true }),
    ]);

    if (errEmp) { const [t, f] = mensagemErro(errEmp); el.innerHTML = estado.erro(t, f); return; }
    if (errMem) { const [t, f] = mensagemErro(errMem); el.innerHTML = estado.erro(t, f); return; }

    const idsUsuarios = [...new Set((membros || []).map((m) => m.user_id))];
    const mapaPerfis = new Map();
    if (idsUsuarios.length) {
      const { data: perfis } = await supabase.from('perfis').select('id, nome, email').in('id', idsUsuarios);
      (perfis || []).forEach((p) => mapaPerfis.set(p.id, p));
    }

    el.innerHTML = `
      <div id="aviso-emp" aria-live="polite"></div>

      <section class="card" aria-labelledby="sec-dados-emp">
        <h2 id="sec-dados-emp">Dados da empresa</h2>
        <form id="form-empresa" novalidate>
          <div class="grade-campos">
            <div class="campo">
              <label for="emp-nome">Razão social / Nome *</label>
              <input id="emp-nome" type="text" required value="${esc(emp?.nome || '')}">
            </div>
            <div class="campo">
              <label for="emp-cnpj">CNPJ</label>
              <input id="emp-cnpj" type="text" inputmode="numeric" value="${esc(emp?.cnpj ? fmt.cnpj(emp.cnpj) : '')}" placeholder="00.000.000/0000-00">
            </div>
            <div class="campo">
              <label for="emp-email">E-mail da empresa</label>
              <input id="emp-email" type="email" value="${esc(emp?.email || '')}">
            </div>
            <div class="campo">
              <label for="emp-tel">Telefone</label>
              <input id="emp-tel" type="text" value="${esc(emp?.telefone || '')}">
            </div>
          </div>
          <div class="campo">
            <label for="emp-end">Endereço</label>
            <input id="emp-end" type="text" value="${esc(emp?.endereco || '')}">
          </div>
          <div class="acoes">
            <button type="submit" class="btn" id="btn-salvar-emp">Salvar dados</button>
          </div>
        </form>
      </section>

      <section class="card" aria-labelledby="sec-add-membro">
        <h2 id="sec-add-membro">Adicionar membro ou papel</h2>
        <p>Informe o e-mail (se já visível em perfis) ou o UUID do usuário autenticado para conceder um papel nesta empresa.</p>
        <form id="form-membro" novalidate>
          <div class="grade-campos">
            <div class="campo">
              <label for="mem-ident">E-mail ou ID do usuário (UUID) *</label>
              <input id="mem-ident" type="text" required placeholder="usuario@empresa.com.br ou UUID">
            </div>
            <div class="campo">
              <label for="mem-papel">Papel *</label>
              <select id="mem-papel">
                ${PAPEIS.map((p) => `<option value="${esc(p)}">${esc(ROTULO_PAPEL[p] || p)}</option>`).join('')}
              </select>
            </div>
          </div>
          <div class="acoes">
            <button type="submit" class="btn" id="btn-add-membro">Conceder papel</button>
          </div>
        </form>
      </section>

      <section class="card" aria-labelledby="sec-lista-membros">
        <h2 id="sec-lista-membros">Membros e papéis vinculados</h2>
        ${!(membros && membros.length)
          ? estado.vazio('Nenhum membro encontrado.', 'Adicione um membro no formulário acima.')
          : `<table>
              <thead>
                <tr>
                  <th scope="col">Usuário</th>
                  <th scope="col">Papel</th>
                  <th scope="col">Situação</th>
                  <th scope="col">Desde</th>
                  <th scope="col">Ação</th>
                </tr>
              </thead>
              <tbody>
                ${membros.map((m) => {
                  const p = mapaPerfis.get(m.user_id);
                  const nomeExib = p?.nome || p?.email || m.user_id;
                  const emailSub = p?.email && p?.nome && p.nome !== p.email ? ` (${p.email})` : '';
                  const papelNorm = normalizarPapel(m.papel);
                  const rotulo = ROTULO_PAPEL[papelNorm] || m.papel;
                  const ehProprioAdmin = m.user_id === sessao.usuario?.id && papelNorm === 'admin' && m.ativo;
                  return `<tr>
                    <td>${esc(nomeExib)}${esc(emailSub)}</td>
                    <td>${esc(rotulo)}${papelNorm !== m.papel ? ` <small>(${esc(m.papel)})</small>` : ''}</td>
                    <td>${m.ativo ? status('ok', 'Ativo') : status('erro', 'Inativo')}</td>
                    <td>${esc(fmt.data(m.created_at))}</td>
                    <td>
                      <button type="button" class="btn btn-sec btn-toggle-membro"
                        data-id="${esc(m.id)}" data-ativo="${m.ativo ? '1' : '0'}"
                        ${ehProprioAdmin ? 'disabled title="Seu próprio papel de administrador permanece ativo"' : ''}>
                        ${m.ativo ? 'Desativar' : 'Reativar'}
                      </button>
                    </td>
                  </tr>`;
                }).join('')}
              </tbody>
            </table>`}
      </section>`;

    const aviso = el.querySelector('#aviso-emp');

    // Salvar dados da empresa
    el.querySelector('#form-empresa').addEventListener('submit', async (ev) => {
      ev.preventDefault();
      const nome = el.querySelector('#emp-nome').value.trim();
      const cnpjRaw = el.querySelector('#emp-cnpj').value.trim();
      const email = el.querySelector('#emp-email').value.trim();
      const telefone = el.querySelector('#emp-tel').value.trim();
      const endereco = el.querySelector('#emp-end').value.trim();
      if (!nome) {
        aviso.innerHTML = estado.erro('Informe o nome da empresa.', 'O nome não pode ficar em branco.');
        return;
      }
      const cnpjLimpo = cnpjRaw.replace(/\D/g, '');
      if (cnpjRaw && !validarCNPJ(cnpjLimpo)) {
        aviso.innerHTML = estado.erro('CNPJ inválido.', 'Confira os dígitos verificadores do CNPJ.');
        return;
      }
      const btn = el.querySelector('#btn-salvar-emp');
      btn.disabled = true;
      const { error } = await supabase.from('empresas').update({
        nome,
        cnpj: cnpjLimpo ? fmt.cnpj(cnpjLimpo) : null,
        email: email || null,
        telefone: telefone || null,
        endereco: endereco || null,
      }).eq('id', empId);
      btn.disabled = false;
      if (error) {
        const [t, f] = mensagemErro(error);
        aviso.innerHTML = estado.erro(t, f);
        return;
      }
      await trocarEmpresa(empId);
      const novoAviso = document.getElementById('aviso-emp');
      if (novoAviso) novoAviso.innerHTML = estado.sucesso('Dados da empresa salvos.');
    });

    // Adicionar membro / papel
    el.querySelector('#form-membro').addEventListener('submit', async (ev) => {
      ev.preventDefault();
      const ident = el.querySelector('#mem-ident').value.trim();
      const papel = el.querySelector('#mem-papel').value;
      if (!ident) {
        aviso.innerHTML = estado.erro('Informe o e-mail ou UUID do usuário.', 'Preencha o campo obrigatório.');
        return;
      }
      let userId = null;
      if (UUID_RE.test(ident)) {
        userId = ident;
      } else {
        const { data: perf } = await supabase.from('perfis').select('id').ilike('email', ident).maybeSingle();
        if (perf?.id) userId = perf.id;
      }
      if (!userId) {
        aviso.innerHTML = estado.erro(
          'Usuário não localizado por e-mail.',
          'Peça ao colaborador o ID de usuário exibido na tela inicial dele e informe o UUID.'
        );
        return;
      }
      const btn = el.querySelector('#btn-add-membro');
      btn.disabled = true;
      const { error } = await supabase.from('membros').upsert(
        { empresa_id: empId, user_id: userId, papel, ativo: true },
        { onConflict: 'empresa_id,user_id,papel' }
      );
      btn.disabled = false;
      if (error) {
        const [t, f] = mensagemErro(error);
        aviso.innerHTML = estado.erro(t, f);
        return;
      }
      await trocarEmpresa(empId);
      const novoAviso = document.getElementById('aviso-emp');
      if (novoAviso) novoAviso.innerHTML = estado.sucesso('Papel concedido ao membro.');
    });

    // Ativar / desativar papel existente
    el.querySelectorAll('.btn-toggle-membro').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const id = btn.dataset.id;
        const novoAtivo = btn.dataset.ativo !== '1';
        btn.disabled = true;
        const { error } = await supabase.from('membros').update({ ativo: novoAtivo }).eq('id', id).eq('empresa_id', empId);
        btn.disabled = false;
        if (error) {
          const [t, f] = mensagemErro(error);
          aviso.innerHTML = estado.erro(t, f);
          return;
        }
        await trocarEmpresa(empId);
      });
    });
  },
});

// ---------------------------------------------------------------------------
// 2. PLANOS E ASSINATURA
// ---------------------------------------------------------------------------
const STATUS_ASSINATURA = {
  ativa: ['ok', 'Ativa'],
  trial: ['info', 'Em avaliação'],
  inadimplente: ['alerta', 'Pagamento pendente'],
  cancelada: ['erro', 'Cancelada'],
};

registrarTela('planos-assinatura', {
  titulo: 'Planos e Assinatura',
  grupo: 'Administração',
  papeis: ['admin'],
  render: async (el, { sessao, supabase }) => {
    const empId = sessao.empresaId;
    if (!empId) {
      el.innerHTML = estado.vazio('Nenhuma empresa selecionada.', 'Selecione uma empresa para consultar planos.');
      return;
    }

    const [{ data: planos, error: errPlanos }, { data: assinatura, error: errAss }] = await Promise.all([
      supabase.from('planos').select('id, nome, preco_mensal, limite_usuarios, limite_ia_centavos, ativo').eq('ativo', true).order('preco_mensal', { ascending: true }),
      supabase.from('assinaturas').select('id, plano_id, status, inicio, fim_trial').eq('empresa_id', empId).maybeSingle(),
    ]);

    if (errPlanos) { const [t, f] = mensagemErro(errPlanos); el.innerHTML = estado.erro(t, f); return; }
    if (errAss) { const [t, f] = mensagemErro(errAss); el.innerHTML = estado.erro(t, f); return; }

    const planoAtual = (planos || []).find((p) => p.id === assinatura?.plano_id) || null;
    const [tipoSt, txtSt] = assinatura ? (STATUS_ASSINATURA[assinatura.status] || ['info', assinatura.status]) : [];

    el.innerHTML = `
      <div id="aviso-planos" aria-live="polite"></div>

      <section class="card" aria-labelledby="sec-ass-atual">
        <h2 id="sec-ass-atual">Assinatura atual</h2>
        ${!assinatura
          ? estado.vazio('Nenhuma assinatura ativa registrada.', 'Escolha um dos planos abaixo para iniciar a assinatura.')
          : `<p><strong>Plano:</strong> ${esc(planoAtual?.nome || assinatura.plano_id)} ${status(tipoSt, txtSt)}</p>
             <p><strong>Início:</strong> ${esc(fmt.data(assinatura.inicio))}${assinatura.fim_trial ? ` · <strong>Fim da avaliação:</strong> ${esc(fmt.data(assinatura.fim_trial))}` : ''}</p>`}
      </section>

      <section aria-labelledby="sec-cat-planos">
        <h2 id="sec-cat-planos">Planos disponíveis</h2>
        ${!(planos && planos.length)
          ? estado.vazio('Nenhum plano cadastrado no catálogo.', 'Verifique a migração 001_planos.sql.')
          : `<div class="grade-campos">
              ${planos.map((p) => {
                const ehAtual = assinatura?.plano_id === p.id;
                const tetoIA = fmt.brl(Number(p.limite_ia_centavos || 0) / 100);
                const usuariosTxt = p.limite_usuarios === null ? 'Usuários ilimitados' : `Até ${fmt.numero(p.limite_usuarios)} usuários`;
                return `<article class="card indicador" aria-labelledby="plano-${esc(p.id)}">
                  <h3 id="plano-${esc(p.id)}">${esc(p.nome)} ${ehAtual ? status('ok', 'Plano atual') : ''}</h3>
                  <p class="valor">${fmt.brl(p.preco_mensal)}<small style="font-size:var(--tam-sm);font-weight:400"> / mês</small></p>
                  <ul>
                    <li>${esc(usuariosTxt)}</li>
                    <li>Teto mensal de IA: ${esc(tetoIA)}</li>
                  </ul>
                  <div class="acoes">
                    <button type="button" class="btn ${ehAtual ? 'btn-sec' : ''} btn-assinar-plano"
                      data-plano="${esc(p.id)}" ${ehAtual ? 'disabled' : ''}>
                      ${ehAtual ? 'Plano selecionado' : 'Assinar plano'}
                    </button>
                  </div>
                </article>`;
              }).join('')}
            </div>`}
      </section>`;

    const aviso = el.querySelector('#aviso-planos');
    el.querySelectorAll('.btn-assinar-plano').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const planoId = btn.dataset.plano;
        btn.disabled = true;
        btn.classList.add('carregando');
        try {
          const { data, error } = await supabase.functions.invoke('stripe-checkout', {
            body: { empresa_id: empId, plano_id: planoId, return_url: location.href },
          });
          btn.disabled = false;
          btn.classList.remove('carregando');
          if (error || !data?.url) {
            aviso.innerHTML = estado.erro(
              'Pagamento online indisponível neste ambiente.',
              'Configure STRIPE_SECRET_KEY na função de servidor stripe-checkout antes de abrir a cobrança.'
            );
            return;
          }
          location.assign(data.url);
        } catch {
          btn.disabled = false;
          btn.classList.remove('carregando');
          aviso.innerHTML = estado.erro(
            'Pagamento online indisponível neste ambiente.',
            'Configure STRIPE_SECRET_KEY na função de servidor stripe-checkout antes de abrir a cobrança.'
          );
        }
      });
    });
  },
});

// ---------------------------------------------------------------------------
// 3. AUDITORIA
// ---------------------------------------------------------------------------
const STATUS_ACAO = {
  INSERT: ['ok', 'Inclusão'],
  UPDATE: ['info', 'Alteração'],
  DELETE: ['erro', 'Exclusão'],
};

registrarTela('auditoria', {
  titulo: 'Auditoria',
  grupo: 'Administração',
  papeis: ['admin'],
  render: async (el, { sessao, supabase }) => {
    const empId = sessao.empresaId;
    if (!empId) {
      el.innerHTML = estado.vazio('Nenhuma empresa selecionada.', 'Selecione uma empresa para consultar a trilha de auditoria.');
      return;
    }

    const { data: linhas, error } = await supabase.from('auditoria')
      .select('id, user_id, tabela, registro_id, acao, criado_em')
      .eq('empresa_id', empId)
      .order('criado_em', { ascending: false })
      .limit(100);

    if (error) { const [t, f] = mensagemErro(error); el.innerHTML = estado.erro(t, f); return; }

    if (!linhas || !linhas.length) {
      el.innerHTML = estado.vazio(
        'Nenhum evento de auditoria registrado ainda.',
        'As alterações de cadastros, membros e lançamentos aparecerão aqui automaticamente.'
      );
      return;
    }

    const idsUsuarios = [...new Set(linhas.map((r) => r.user_id).filter(Boolean))];
    const mapaPerfis = new Map();
    if (idsUsuarios.length) {
      const { data: perfis } = await supabase.from('perfis').select('id, nome, email').in('id', idsUsuarios);
      (perfis || []).forEach((p) => mapaPerfis.set(p.id, p));
    }

    el.innerHTML = `
      <section class="card" aria-labelledby="sec-trilha">
        <h2 id="sec-trilha">Últimos eventos registrados</h2>
        <table>
          <thead>
            <tr>
              <th scope="col">Data e hora</th>
              <th scope="col">Ação</th>
              <th scope="col">Tabela</th>
              <th scope="col">Registro</th>
              <th scope="col">Usuário</th>
            </tr>
          </thead>
          <tbody>
            ${linhas.map((r) => {
              const [tipo, txt] = STATUS_ACAO[r.acao] || ['info', r.acao];
              const p = r.user_id ? mapaPerfis.get(r.user_id) : null;
              const autor = p?.email || p?.nome || r.user_id || 'Sistema';
              const dt = r.criado_em ? new Date(r.criado_em).toLocaleString('pt-BR') : '—';
              return `<tr>
                <td>${esc(dt)}</td>
                <td>${status(tipo, txt)}</td>
                <td><code>${esc(r.tabela)}</code></td>
                <td><code>${esc(r.registro_id || '—')}</code></td>
                <td>${esc(autor)}</td>
              </tr>`;
            }).join('')}
          </tbody>
        </table>
      </section>`;
  },
});
