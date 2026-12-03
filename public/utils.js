// utils.js - Funções de utilidades e validações de formatos brasileiros

export function limparDocumento(doc) {
  return (doc || '').replace(/\D/g, '');
}

export function validarCPF(cpf) {
  const limpo = limparDocumento(cpf);
  if (limpo.length !== 11 || /^(\d)\1{10}$/.test(limpo)) return false;

  let soma = 0;
  for (let i = 0; i < 9; i++) soma += parseInt(limpo.charAt(i)) * (10 - i);
  let resto = (soma * 10) % 11;
  if (resto === 10 || resto === 11) resto = 0;
  if (resto !== parseInt(limpo.charAt(9))) return false;

  soma = 0;
  for (let i = 0; i < 10; i++) soma += parseInt(limpo.charAt(i)) * (11 - i);
  resto = (soma * 10) % 11;
  if (resto === 10 || resto === 11) resto = 0;
  return resto === parseInt(limpo.charAt(10));
}

export function validarCNPJ(cnpj) {
  const limpo = limparDocumento(cnpj);
  if (limpo.length !== 14 || /^(\d)\1{13}$/.test(limpo)) return false;

  const calcularDigito = (tamanho) => {
    let soma = 0;
    let pos = tamanho - 7;
    for (let i = tamanho; i >= 1; i--) {
      soma += parseInt(limpo.charAt(tamanho - i)) * pos--;
      if (pos < 2) pos = 9;
    }
    const resultado = soma % 11;
    return resultado < 2 ? 0 : 11 - resultado;
  };

  const d1 = calcularDigito(12);
  const d2 = calcularDigito(13);
  return d1 === parseInt(limpo.charAt(12)) && d2 === parseInt(limpo.charAt(13));
}

export function validarDocumentoBR(doc) {
  const limpo = limparDocumento(doc);
  if (limpo.length === 11) return validarCPF(limpo);
  if (limpo.length === 14) return validarCNPJ(limpo);
  return false;
}

export function formatarMoedaBRL(valor) {
  return Number(valor || 0).toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' });
}

