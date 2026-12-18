package redact

import "testing"

func TestTextAuditPositives(t *testing.T) {
	cases := map[string]string{
		`{"senha":"abc"}`:     `{"senha":"[segredo]"}`,
		`"token": "abc"`:      `"token": "[segredo]"`,
		`password="hunter 2"`: `password="[segredo]"`,
		`passwd=abc`:          `passwd=[segredo]`,
		`secret_key=abc`:      `secret_key=[segredo]`,
		`api key: abc`:        `api key: [segredo]`,
		`credencial: abc`:     `credencial: [segredo]`,
		`cookie: abc`:         `cookie: [segredo]`,
		`sessionid=abc`:       `sessionid=[segredo]`,
		`senha é abc`:         `senha é [segredo]`,
		`token abc`:           `token [segredo]`,
		`Bearer: abc`:         `Bearer: [token]`,
		`jwt eyJhbGciOi.eyJzdWIiOiIx.SflKxwRJSMeKKF2QT4`: `jwt [token]`,
		`Authorization: Basic dXNlcjpwYXNz`:              `Authorization: Basic [token]`,
		`aws AKIAIOSFODNN7EXAMPLE x`:                     `aws [chave] x`,
		`gh ghp_abcDEF123456 x`:                          `gh [chave] x`,
		`key sk-abc123DEF456ghi789 x`:                    `key [chave] x`,
		`amex 3782 822463 10005`:                         `amex [numero]`,
		`amex 3782 82246310 0005`:                        `amex [numero]`,
		`amex 378282246310005`:                           `amex [numero]`,
	}
	for in, want := range cases {
		if got := Text(in); got != want {
			t.Errorf("Text(%q) = %q, quer %q", in, got, want)
		}
	}
}

func TestTextAuditNegatives(t *testing.T) {
	for _, in := range []string{"tokens: 5", "a senha expirou", "cookies são bons", "sk-"} {
		if got := Text(in); got != in {
			t.Errorf("Text(%q) mascarou indevidamente: %q", in, got)
		}
	}
}
