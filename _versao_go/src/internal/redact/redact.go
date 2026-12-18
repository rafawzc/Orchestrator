// Package redact mascara dados pessoais antes de qualquer texto ser guardado.
//
// A detecção é por padrão: e-mail, CPF/CNPJ, telefone, cartão, valores em
// reais (só com formato de moeda), senhas/tokens/cookies/chaves de API, JWT,
// Basic/Bearer, chaves AWS, GitHub e sk-.
//
// NÃO é detectável por regra: nomes de pessoas, endereços, CEP, RG e valores
// sem formato de moeda (ex.: "1500"). O bot não deve imprimi-los nos logs.
package redact

import (
	"regexp"
	"strings"
)

type rule struct {
	re   *regexp.Regexp
	mask string
	// ok, quando presente, confirma o trecho encontrado olhando a vizinhança
	// (Go não tem lookaround). Trechos recusados ficam como estão.
	ok func(s string, start, end int) bool
}

func isDigit(b byte) bool { return b >= '0' && b <= '9' }

// standalone recusa trechos colados a outros dígitos (letras são aceitas,
// para pegar "CPF12345678901").
func standalone(s string, start, end int) bool {
	return (start == 0 || !isDigit(s[start-1])) && (end == len(s) || !isDigit(s[end]))
}

// standaloneAmount, além de isolar dígitos, recusa percentuais ("99,50%").
func standaloneAmount(s string, start, end int) bool {
	return standalone(s, start, end) && (end == len(s) || s[end] != '%')
}

// looksBase64 aceita "Basic <b64>" só se o trecho parece credencial (dígito,
// símbolo base64 ou maiúscula no meio), para não mascarar "Basic configuration".
func looksBase64(s string, start, end int) bool {
	tok := s[start:end]
	if i := strings.IndexAny(tok, " \t"); i >= 0 {
		tok = strings.TrimLeft(tok[i:], " \t")
	}
	for i := 0; i < len(tok); i++ {
		c := tok[i]
		if isDigit(c) || c == '=' || c == '+' || c == '/' || (i > 0 && c >= 'A' && c <= 'Z') {
			return true
		}
	}
	return false
}

const secretWords = `(?:senha|password|passwd|pwd|token|secret[_-]?key|secret|chave|api[ _-]?key|credencial|cookie|session[_-]?id)`

// A ordem importa: padrões mais específicos primeiro.
var rules = []rule{
	{re: regexp.MustCompile(`(?i)(` + secretWords + `["']?\s*[:=]\s*)"[^"]*"`), mask: `${1}"[segredo]"`},
	{re: regexp.MustCompile(`(?i)(` + secretWords + `["']?\s*[:=]\s*)'[^']*'`), mask: `${1}'[segredo]'`},
	{re: regexp.MustCompile(`(?i)(` + secretWords + `["']?\s*[:=]\s*)[^\s"']\S*`), mask: "${1}[segredo]"},
	{re: regexp.MustCompile(`(?i)\b((?:senha|password)\s+(?:é|eh|is)\s+)\S+`), mask: "${1}[segredo]"},
	{re: regexp.MustCompile(`(?i)\b(token\s+)[^\s:=]\S*`), mask: "${1}[segredo]"},
	{re: regexp.MustCompile(`(?i)(authorization\s*[:=]\s*basic\s+)\S+`), mask: "${1}[token]"},
	{re: regexp.MustCompile(`\bBasic\s+[A-Za-z0-9+/]{8,}={0,2}`), mask: "Basic [token]", ok: looksBase64},
	{re: regexp.MustCompile(`(?i)\b(bearer:?\s+)\S+`), mask: "${1}[token]"},
	{re: regexp.MustCompile(`\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*`), mask: "[token]"},
	{re: regexp.MustCompile(`\bAKIA[0-9A-Z]{16}\b`), mask: "[chave]"},
	{re: regexp.MustCompile(`\bgh[pousr]_\w+`), mask: "[chave]"},
	{re: regexp.MustCompile(`\bsk-[A-Za-z0-9_-]{10,}`), mask: "[chave]"},
	{re: regexp.MustCompile(`(?i)[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}`), mask: "[email]"},
	{re: regexp.MustCompile(`(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b`), mask: "[chave]"},
	{re: regexp.MustCompile(`\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{4}`), mask: "[numero]", ok: standalone},
	{re: regexp.MustCompile(`3[47]\d{2}[ -]\d{6}[ -]\d{5}`), mask: "[numero]", ok: standalone},
	{re: regexp.MustCompile(`3[47]\d{2}[ -]\d{8}[ -]\d{4}`), mask: "[numero]", ok: standalone},
	{re: regexp.MustCompile(`\d{2}[. ]?\d{3}[. ]?\d{3}[/. \-]?\d{4}[ \-]?\d{2}`), mask: "[cnpj]", ok: standalone},
	{re: regexp.MustCompile(`\d{3}[. /\-]?\d{3}[. /\-]?\d{3}[. /\-]?\d{2}`), mask: "[cpf]", ok: standalone},
	{re: regexp.MustCompile(`(?i)R\$\s?-?[\d.]+(,\d{1,2})?`), mask: "R$ [valor]"},
	{re: regexp.MustCompile(`\d+(?:\.\d{3})*,\d{2}`), mask: "[valor]", ok: standaloneAmount},
	{re: regexp.MustCompile(`\d{8,}`), mask: "[numero]"},
	{re: regexp.MustCompile(`(\+?55\s?)?\(?\b\d{2}\)?\s?9?\d{4}[\s-]?\d{4}\b`), mask: "[telefone]"},
}

// Text devolve uma cópia de s com segredos, e-mails, CPF/CNPJ, telefones,
// cartões, chaves PIX, valores em reais e sequências longas de dígitos mascarados.
func Text(s string) string {
	for _, r := range rules {
		s = r.apply(s)
	}
	return s
}

func (r rule) apply(s string) string {
	if r.ok == nil {
		return r.re.ReplaceAllString(s, r.mask)
	}
	var b strings.Builder
	last := 0
	for _, m := range r.re.FindAllStringSubmatchIndex(s, -1) {
		if !r.ok(s, m[0], m[1]) {
			continue
		}
		b.WriteString(s[last:m[0]])
		b.Write(r.re.ExpandString(nil, r.mask, s, m))
		last = m[1]
	}
	if last == 0 {
		return s
	}
	b.WriteString(s[last:])
	return b.String()
}
