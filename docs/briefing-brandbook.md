Simples Sistemas e Gestão

# Um sistema que mostra o caixa de hoje e o de daqui a 90 dias.

ERP financeiro em nuvem para pequenas e médias empresas e indústrias: financeiro, nota fiscal, estoque, CRM e comunicação em um só lugar, com previsão feita por IA.

Fluxo de caixa projetado exemplo ilustrativo

## Decisões já tomadas

Respostas confirmadas que fecham pontos de arquitetura do projeto.

Empresa e produto

Simples Sistemas e Gestão

Modelo

SaaS web, ERP financeiro completo, multiempresa

Público-alvo

Pequenas e médias empresas e indústrias

Regime tributário

Simples Nacional, com nota fiscal de produto e de serviço

Emissor fiscal

BIPMS

Pagamentos

Stripe (assinaturas dos planos)

Estoque

Entra no escopo inicial, com baixa de produto e de serviço

Preditividade

IA já na primeira versão

Prazo e orçamento

Pendente de definição

## Visão e proposta de valor

### Problema

Finanças, comunicação e relacionamento ficam em ferramentas separadas. O gestor não vê o todo e só descobre o problema de caixa quando ele já aconteceu.

### Proposta

Um sistema em que o dado financeiro, a nota fiscal, o estoque e a conversa com o cliente alimentam uns aos outros, com previsão para decidir antes.

### Relacionamento

Com clientes e leads (CRM, e-mail, WhatsApp) e com colaboradores (comunicados, tarefas e notificações internas).

## Pilares do sistema

Financeiro

### Gestão financeira

- Contas a pagar e a receber
- Fluxo de caixa e parcelamentos
- Conciliação, DRE e relatórios

IA

### Preditividade

- Projeção de caixa
- Risco de inadimplência por cliente
- Alertas antes do vencimento

Fiscal

### Nota fiscal e estoque

- NF-e de produto e NFS-e de serviço via BIPMS
- Baixa automática de estoque e serviço
- Vínculo direto com o financeiro

Relacionamento

### CRM

- Contatos, clientes e leads
- Pipeline e histórico de interações
- Conversões e responsáveis

Comunicação

### Externa e interna

- E-mail e WhatsApp via n8n
- Modelos, status de entrega e erros
- Comunicados internos

Processos

### Kanban e Scrum

- Quadros por processo financeiro e comercial
- Backlog, sprints e tarefas
- Responsáveis e prazos

Plataforma

### Plano SaaS

- Organizações, onboarding e planos
- Assinaturas com Stripe
- Painel administrativo do SaaS

Segurança

### Dados e acesso

- Isolamento total por organização
- Perfis, permissões e auditoria
- LGPD desde o início

## Arquitetura e condutas

### Isolamento por empresa

Todas as tabelas levam `organization_id`, com RLS no Supabase e testes que provam que uma empresa nunca vê dados de outra.

### n8n como único motor

Todo envio e automação passa pelo n8n já existente, com o identificador da organização em cada webhook, controle de falhas e de duplicidade.

### Auditar antes de construir

A DEMO é analisada primeiro. Nada é apagado sem justificativa técnica e autorização.

### Dado real, sempre

Nenhum número fictício aparece como resultado. Um módulo só está pronto com banco, regras, permissões e testes.

### Segredos no servidor

Chaves do BIPMS, Stripe e WhatsApp ficam só no backend, nunca no navegador.

### IA com transparência

Toda previsão mostra faixa de confiança e os dados em que se baseou.

## Roadmap

**Fase 0** Auditoria da DEMO e documento de diagnóstico.

**Fase 1** Arquitetura, autenticação, organizações, usuários, permissões e planos.

**Fase 2** Financeiro completo: pagar, receber, fluxo de caixa, parcelamentos, conciliação e DRE.

**Fase 3** Estoque, nota fiscal com BIPMS e baixa automática.

**Fase 4** CRM, comunicação externa e interna, Kanban e Scrum.

**Fase 5** Previsão por IA, relatórios avançados, API pública e assinaturas com Stripe.

## Pontos a validar

### Prazo e orçamento

Ainda sem definição. Com a auditoria concluída será possível estimar por fase.

### Escopo da IA

A primeira versão pede definir quais previsões entram (caixa, inadimplência, recebimentos) e quanto histórico mínimo cada cliente precisa ter.

### Indústria

Atender indústrias pode exigir custo de produto, lotes ou ordens de produção. Confirmar se algo disso entra no estoque inicial.

## Essência

Direção provisória, limpa e neutra. A identidade definitiva vem depois da aprovação da arquitetura.

**Propósito** Dar clareza financeira para decidir com segurança.

**Missão** Integrar finanças, notas e relacionamento em um sistema simples.

**Visão** Ser a plataforma em que o empresário enxerga o hoje e antecipa o amanhã.

**Valores** Clareza, confiança, integração, previsibilidade, respeito aos dados.

## Cores

Toque em uma cor para copiar o código. Verde, vermelho e âmbar têm significado fixo em todo o sistema e sempre vêm com ícone ou texto.

## Tipografia

Saldo de hoje

Títulos em Schibsted Grotesk; textos e tabelas em Public Sans. Valores usam números tabulares, alinhados à direita, para somar com o olhar.

| Lançamento | Valor |
| --- | --- |
| Recebimento — Metalúrgica Alfa | + R$ 12.480,00 |
| Pagamento — Fornecedor de aço | − R$ 8.960,50 |
| Imposto — DAS Simples Nacional | − R$ 2.315,90 |

Valores acima são apenas exemplo de formatação, não dados reais.

## Componentes

### Botões e estados

Ação com verbo claro e mesmo nome em todo o fluxo.

✓ Pago ! Vence em 2 dias ✕ Vencido i Em análise

### Indicador

Saldo previsto em 30 dias

**R$ — — —**

Um indicador só mostra número quando existe dado real. Sem dado, aparece orientação.

### Kanban

#### A receber

Cobrar fatura 1042

#### Em negociação

Renegociar prazo

#### Concluído

Fatura 1038 paga

### Estado vazio e erro

**Nenhuma nota emitida ainda.** Cadastre um cliente e emita a primeira nota.

**Não foi possível emitir a nota.** O CNPJ do cliente está incompleto. Corrija o cadastro e tente de novo.

## Tom de voz

Direto, humano e sem jargão contábil. Sem gírias e sem alarmismo.

**Interface** Frases curtas e verbos de ação: “Salvar”, “Emitir nota”.

**Cobrança** Cordial e objetiva: “A fatura 1042 venceu ontem. Veja a segunda via.”

**Erro** Diz o que houve e o que fazer em seguida. Não pede desculpas.

**Sucesso** Confirma a ação sem exagero: “Nota emitida.”

## Aplicações e acessibilidade

### Onde a marca aparece

Dashboard, notas e relatórios em PDF, e-mails transacionais, mensagens de WhatsApp, tela de planos, site e apresentação comercial.

### Acessibilidade

Contraste mínimo AA, navegação por teclado, foco visível, rótulos em todos os campos e nenhum estado comunicado só por cor.

### Logotipo

A definir na etapa de identidade. Precisa funcionar em fundo claro e escuro e ter versão compacta para ícone e favicon. O símbolo acima é provisório.