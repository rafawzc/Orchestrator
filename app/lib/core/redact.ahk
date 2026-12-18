#Requires AutoHotkey v2.0
; Mascara dados pessoais antes de qualquer texto ser guardado ou enviado a interface.
;
; Detecta por padrao: e-mail, CPF/CNPJ, telefone, cartao, valores em reais (so com
; formato de moeda), senhas/tokens/cookies/chaves de API, JWT, Basic/Bearer, chaves
; AWS, GitHub e sk-.
;
; NAO e detectavel por regra: nomes de pessoas, enderecos, CEP, RG e valores sem
; formato de moeda (ex.: "1500"). O bot nao deve imprimi-los nos logs.
;
; Porte direto de internal/redact (versao Go). A regex do AHK e PCRE, entao os
; "ok" de vizinhanca poderiam virar lookarounds, mas mantemos a mesma estrutura.

class Redact {
    static Rules := ""

    static Text(s) {
        if (s = "")
            return s
        if !IsObject(Redact.Rules)
            Redact.Rules := Redact.Build()
        for rule in Redact.Rules
            s := Redact.Apply(rule, s)
        return s
    }

    static Apply(rule, s) {
        if !rule.ok
            return RegExReplace(s, rule.re, rule.mask)
        out := ""
        last := 1
        pos := 1
        while (pos <= StrLen(s) && RegExMatch(s, rule.re, &m, pos)) {
            st := m.Pos[0]
            mlen := m.Len[0]
            if (mlen > 0 && rule.ok(s, st, mlen)) {
                out .= SubStr(s, last, st - last) rule.mask
                last := st + mlen
            }
            pos := st + Max(mlen, 1)
        }
        if (last = 1)
            return s
        return out SubStr(s, last)
    }

    static IsDigit(ch) => ch != "" && RegExMatch(ch, "^[0-9]$")

    ; Recusa trechos colados a outros digitos (letras sao aceitas: "CPF12345678901").
    static Standalone(s, st, mlen) {
        before := st > 1 ? SubStr(s, st - 1, 1) : ""
        after := SubStr(s, st + mlen, 1)
        return !Redact.IsDigit(before) && !Redact.IsDigit(after)
    }

    ; Alem de isolar digitos, recusa percentuais ("99,50%").
    static StandaloneAmount(s, st, mlen) => Redact.Standalone(s, st, mlen) && SubStr(s, st + mlen, 1) != "%"

    ; Aceita "Basic <b64>" so se o trecho parece credencial (digito, simbolo base64 ou
    ; maiuscula no meio), para nao mascarar "Basic configuration".
    static LooksBase64(s, st, mlen) {
        tok := SubStr(s, st, mlen)
        sp := RegExMatch(tok, "[ `t]")
        if sp
            tok := LTrim(SubStr(tok, sp), " `t")
        return RegExMatch(tok, "[0-9=+/]|(?<=.)[A-Z]")
    }

    static Build() {
        sw := "(?:senha|password|passwd|pwd|token|secret[_-]?key|secret|chave|api[ _-]?key|credencial|cookie|session[_-]?id)"
        dq := '"'
        sq := "'"
        pre := "i)(" sw "[" dq sq "]?\s*[:=]\s*)"
        rules := []
        ; A ordem importa: padroes mais especificos primeiro.
        Add(rules, pre dq "[^" dq "]*" dq, "${1}" dq "[segredo]" dq)
        Add(rules, pre sq "[^" sq "]*" sq, "${1}" sq "[segredo]" sq)
        Add(rules, pre "[^\s" dq sq "]\S*", "${1}[segredo]")
        Add(rules, "i)\b((?:senha|password)\s+(?:é|eh|is)\s+)\S+", "${1}[segredo]")
        Add(rules, "i)\b(token\s+)[^\s:=]\S*", "${1}[segredo]")
        Add(rules, "i)(authorization\s*[:=]\s*basic\s+)\S+", "${1}[token]")
        Add(rules, "\bBasic\s+[A-Za-z0-9+/]{8,}={0,2}", "Basic [token]", Redact.LooksBase64)
        Add(rules, "i)\b(bearer:?\s+)\S+", "${1}[token]")
        Add(rules, "\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*", "[token]")
        Add(rules, "\bAKIA[0-9A-Z]{16}\b", "[chave]")
        Add(rules, "\bgh[pousr]_\w+", "[chave]")
        Add(rules, "\bsk-[A-Za-z0-9_-]{10,}", "[chave]")
        Add(rules, "i)[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}", "[email]")
        Add(rules, "i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b", "[chave]")
        Add(rules, "\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{4}", "[numero]", Redact.Standalone)
        Add(rules, "3[47]\d{2}[ -]\d{6}[ -]\d{5}", "[numero]", Redact.Standalone)
        Add(rules, "3[47]\d{2}[ -]\d{8}[ -]\d{4}", "[numero]", Redact.Standalone)
        Add(rules, "\d{2}[. ]?\d{3}[. ]?\d{3}[/. \-]?\d{4}[ \-]?\d{2}", "[cnpj]", Redact.Standalone)
        Add(rules, "\d{3}[. /\-]?\d{3}[. /\-]?\d{3}[. /\-]?\d{2}", "[cpf]", Redact.Standalone)
        Add(rules, "i)R\$\s?-?[\d.]+(,\d{1,2})?", "R$ [valor]")
        Add(rules, "\d+(?:\.\d{3})*,\d{2}", "[valor]", Redact.StandaloneAmount)
        Add(rules, "\d{8,}", "[numero]")
        Add(rules, "(\+?55\s?)?\(?\b\d{2}\)?\s?9?\d{4}[\s-]?\d{4}\b", "[telefone]")
        return rules

        Add(list, re, mask, ok := 0) {
            list.Push({ re: re, mask: mask, ok: ok })
        }
    }
}
