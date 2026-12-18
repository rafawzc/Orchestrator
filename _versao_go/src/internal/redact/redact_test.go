package redact

import "testing"

func TestText(t *testing.T) {
	cases := []struct{ in, want string }{
		{"enviado para joao.silva@empresa.com.br ok", "enviado para [email] ok"},
		{"CPF 123.456.789-09", "CPF [cpf]"},
		{"cpf 12345678909", "cpf [cpf]"},
		{"CNPJ 12.345.678/0001-95", "CNPJ [cnpj]"},
		{"tel (11) 98765-4321", "tel [telefone]"},
		{"pago R$ 1.234,56 hoje", "pago R$ [valor] hoje"},
		{"chave 123e4567-e89b-12d3-a456-426614174000", "chave [chave]"},
		{"conta 0012345678", "conta [numero]"},
		{"Processando linha 12 de 340", "Processando linha 12 de 340"},
		{"Iniciado em 2026-12-18 10:30", "Iniciado em 2026-12-18 10:30"},
	}
	for _, c := range cases {
		if got := Text(c.in); got != c.want {
			t.Errorf("Text(%q) = %q, quero %q", c.in, got, c.want)
		}
	}
}
