package redact

import "testing"

func TestTextTable(t *testing.T) {
	cases := map[string]string{
		"":                        "",
		"sem dados":               "sem dados",
		"ANA@EXEMPLO.COM.BR":      "[email]",
		"cpf 123.456.789-09":      "cpf [cpf]",
		"cpf 12345678909":         "cpf [cpf]",
		"cnpj 12.345.678/0001-95": "cnpj [cnpj]",
		"pix 123e4567-e89b-12d3-a456-426614174000": "pix [chave]",
		"total R$ 1.234,56":                        "total R$ [valor]",
		"cartao 4111111111111111":                  "cartao [numero]",
		"tel (11) 91234-5678":                      "tel [telefone]",
		"ção ünï ✓ 日本":                             "ção ünï ✓ 日本",
	}
	for in, want := range cases {
		if got := Text(in); got != want {
			t.Errorf("Text(%q) = %q, quer %q", in, got, want)
		}
	}
}
