#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\..\lib\core\redact.ahk"

Test("redact: casos positivos de redact_test.go", RedactPositives)
Test("redact: auditoria (segredos, tokens, chaves)", RedactAuditPositives)
Test("redact: tabela e e-mail/CPF/CNPJ/telefone", RedactTable)
Test("redact: casos negativos nao sao mascarados", RedactNegatives)

RedactCheck(cases) {
    for input, want in cases {
        AssertEq(Redact.Text(input), want, "Text(" input ")")
    }
}

RedactPositives() {
    RedactCheck(Map(
        "cpf 123 456 789 10", "cpf [cpf]",
        "cpf 123/456/789-10", "cpf [cpf]",
        "cpf 123.456.789 10", "cpf [cpf]",
        "CPF12345678901", "CPF[cpf]",
        "cnpj 12 345 678 0001 95", "cnpj [cnpj]",
        "CNPJ12345678000195", "CNPJ[cnpj]",
        "cartao 4111 1111 1111 1111", "cartao [numero]",
        "cartao 4111-1111-1111-1111", "cartao [numero]",
        "pagou 1.234,56 hoje", "pagou [valor] hoje",
        "saldo 150,00", "saldo [valor]",
        "R$ 10,00", "R$ [valor]",
        "senha: abc123", "senha: [segredo]",
        "Senha=abc 123", "Senha=[segredo] 123",
        "password = hunter2", "password = [segredo]",
        "api_key=XYZ", "api_key=[segredo]",
        "x-api-key: ABC", "x-api-key: [segredo]",
        "my_token=abc", "my_token=[segredo]",
        "secret:foo", "secret:[segredo]",
        "chave: 123e4567-e89b-12d3-a456-426614174000", "chave: [segredo]",
        "Authorization: Bearer abc.def-123", "Authorization: Bearer [token]",
        "conta0012345678", "conta[numero]"
    ))
}

RedactAuditPositives() {
    RedactCheck(Map(
        '{"senha":"abc"}', '{"senha":"[segredo]"}',
        '"token": "abc"', '"token": "[segredo]"',
        'password="hunter 2"', 'password="[segredo]"',
        "passwd=abc", "passwd=[segredo]",
        "secret_key=abc", "secret_key=[segredo]",
        "api key: abc", "api key: [segredo]",
        "credencial: abc", "credencial: [segredo]",
        "cookie: abc", "cookie: [segredo]",
        "sessionid=abc", "sessionid=[segredo]",
        "senha é abc", "senha é [segredo]",
        "token abc", "token [segredo]",
        "Bearer: abc", "Bearer: [token]",
        "jwt eyJhbGciOi.eyJzdWIiOiIx.SflKxwRJSMeKKF2QT4", "jwt [token]",
        "Authorization: Basic dXNlcjpwYXNz", "Authorization: Basic [token]",
        "aws AKIAIOSFODNN7EXAMPLE x", "aws [chave] x",
        "gh ghp_abcDEF123456 x", "gh [chave] x",
        "key sk-abc123DEF456ghi789 x", "key [chave] x",
        "amex 3782 822463 10005", "amex [numero]",
        "amex 3782 82246310 0005", "amex [numero]",
        "amex 378282246310005", "amex [numero]"
    ))
}

RedactTable() {
    RedactCheck(Map(
        "", "",
        "sem dados", "sem dados",
        "ANA@EXEMPLO.COM.BR", "[email]",
        "enviado para joao.silva@empresa.com.br ok", "enviado para [email] ok",
        "cpf 123.456.789-09", "cpf [cpf]",
        "cpf 12345678909", "cpf [cpf]",
        "cnpj 12.345.678/0001-95", "cnpj [cnpj]",
        "pix 123e4567-e89b-12d3-a456-426614174000", "pix [chave]",
        "total R$ 1.234,56", "total R$ [valor]",
        "cartao 4111111111111111", "cartao [numero]",
        "tel (11) 91234-5678", "tel [telefone]",
        "tel (11) 98765-4321", "tel [telefone]",
        "conta 0012345678", "conta [numero]",
        "ção ünï ✓ 日本", "ção ünï ✓ 日本",
        "Processando linha 12 de 340", "Processando linha 12 de 340"
    ))
}

RedactNegatives() {
    for input in ["linha 12 de 340", "data 2026-12-18", "Iniciado em 2026-12-18 10:30", "hora 10:30",
        "hora 10:30:45", "versão 1.2.3", "v10.0.19045", "PID 4321", "concluído 45%", "concluído 99,5%",
        "pi 3,14159", "ip 192.168.100.123", "tokens: 5", "item 3 de 10 ok", "duração 1500 ms",
        "a senha expirou", "cookies são bons", "sk-", "Basic configuration"] {
        AssertEq(Redact.Text(input), input, "nao devia mascarar: " input)
    }
}
