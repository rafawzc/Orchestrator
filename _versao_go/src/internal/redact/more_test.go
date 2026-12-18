package redact

import "testing"

func TestTextPositives(t *testing.T) {
	cases := map[string]string{
		"cpf 123 456 789 10":         "cpf [cpf]",
		"cpf 123/456/789-10":         "cpf [cpf]",
		"cpf 123.456.789 10":         "cpf [cpf]",
		"CPF12345678901":             "CPF[cpf]",
		"cnpj 12 345 678 0001 95":    "cnpj [cnpj]",
		"CNPJ12345678000195":         "CNPJ[cnpj]",
		"cartao 4111 1111 1111 1111": "cartao [numero]",
		"cartao 4111-1111-1111-1111": "cartao [numero]",
		"pagou 1.234,56 hoje":        "pagou [valor] hoje",
		"saldo 150,00":               "saldo [valor]",
		"R$ 10,00":                   "R$ [valor]",
		"senha: abc123":              "senha: [segredo]",
		"Senha=abc 123":              "Senha=[segredo] 123",
		"password = hunter2":         "password = [segredo]",
		"api_key=XYZ":                "api_key=[segredo]",
		"x-api-key: ABC":             "x-api-key: [segredo]",
		"my_token=abc":               "my_token=[segredo]",
		"secret:foo":                 "secret:[segredo]",
		"chave: 123e4567-e89b-12d3-a456-426614174000": "chave: [segredo]",
		"Authorization: Bearer abc.def-123":           "Authorization: Bearer [token]",
		"conta0012345678":                             "conta[numero]",
	}
	for in, want := range cases {
		if got := Text(in); got != want {
			t.Errorf("Text(%q) = %q, quer %q", in, got, want)
		}
	}
}

func TestTextNegatives(t *testing.T) {
	for _, in := range []string{
		"linha 12 de 340",
		"data 2026-12-18",
		"Iniciado em 2026-12-18 10:30",
		"hora 10:30",
		"hora 10:30:45",
		"versão 1.2.3",
		"v10.0.19045",
		"PID 4321",
		"concluído 45%",
		"concluído 99,5%",
		"pi 3,14159",
		"ip 192.168.100.123",
		"tokens: 5",
		"item 3 de 10 ok",
		"duração 1500 ms",
	} {
		if got := Text(in); got != in {
			t.Errorf("Text(%q) mascarou indevidamente: %q", in, got)
		}
	}
}
