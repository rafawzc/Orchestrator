package runner

import (
	"encoding/json"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Mensagens que o bot pode imprimir no stdout (ver bots/_sdk/orchestrator_sdk.ahk).
// Limites contra bots que imprimem números absurdos.
const (
	maxItemsPerLine = 1_000_000
	maxItemsPerRun  = 10_000_000
)

const (
	cmdHeartbeat   = "ORCH_HEARTBEAT"
	cmdLog         = "ORCH_LOG"
	cmdState       = "ORCH_STATE_SET"
	cmdItems       = "ORCH_ITEMS"
	cmdItemsFailed = "ORCH_ITEMS_FAILED"
	cmdDone        = "ORCH_DONE"
)

type msgKind int

const (
	kindText msgKind = iota
	kindHeartbeat
	kindLog
	kindState
	kindItems
	kindItemsFailed
	kindDone
)

type message struct {
	kind   msgKind
	level  string
	text   string
	count  int64
	key    string
	value  json.RawMessage
	doneOK bool
}

// parse interpreta uma linha do stdout do bot. Linhas sem prefixo viram log INFO.
func parse(line string) message {
	trimmed := strings.TrimSpace(line)
	word, rest, _ := strings.Cut(trimmed, " ")
	rest = strings.TrimSpace(rest)
	switch word {
	case cmdHeartbeat:
		return message{kind: kindHeartbeat}
	case cmdLog:
		return parseLog(rest)
	case cmdState:
		var obj struct {
			Key   string          `json:"key"`
			Value json.RawMessage `json:"value"`
		}
		if json.Unmarshal([]byte(rest), &obj) == nil && obj.Key != "" {
			return message{kind: kindState, key: obj.Key, value: obj.Value}
		}
		return message{kind: kindText, level: "WARN", text: "ORCH_STATE_SET inválido"}
	case cmdItems, cmdItemsFailed:
		return parseCount(word, rest)
	case cmdDone:
		return parseDone(rest)
	}
	return message{kind: kindText, level: guessLevel(trimmed), text: trimmed}
}

// parseCount lê "ORCH_ITEMS [n]" / "ORCH_ITEMS_FAILED [n]" (n omitido vale 1).
// Valores negativos, não numéricos ou acima de maxItemsPerLine viram aviso.
func parseCount(word, rest string) message {
	n, err := strconv.ParseInt(strings.Fields(rest + " 1")[0], 10, 64)
	if err != nil || n < 0 || n > maxItemsPerLine {
		return message{kind: kindText, level: "WARN", text: word + " com número inválido"}
	}
	if word == cmdItems {
		return message{kind: kindItems, count: n}
	}
	return message{kind: kindItemsFailed, count: n}
}

// parseDone lê o que vem depois de ORCH_DONE: "[success|ok|failed|falha|erro] [mensagem]".
// Sem status, ou com status desconhecido (a linha inteira vira mensagem), vale sucesso.
// O sinal ORCH_DONE tem precedência sobre o código de saída do processo.
func parseDone(rest string) message {
	rest = strings.TrimSpace(rest)
	status, msg, _ := strings.Cut(rest, " ")
	switch strings.ToLower(status) {
	case "failed", "falha", "erro":
		return message{kind: kindDone, doneOK: false, text: strings.TrimSpace(msg)}
	case "", "success", "ok":
		return message{kind: kindDone, doneOK: true, text: strings.TrimSpace(msg)}
	}
	return message{kind: kindDone, doneOK: true, text: rest}
}

func parseLog(rest string) message {
	if strings.HasPrefix(rest, "{") {
		var obj struct {
			Level   string `json:"level"`
			Message string `json:"message"`
		}
		if json.Unmarshal([]byte(rest), &obj) == nil {
			return message{kind: kindLog, level: obj.Level, text: obj.Message}
		}
	}
	lvl, msg, _ := strings.Cut(rest, " ")
	switch strings.ToUpper(lvl) {
	case "DEBUG", "INFO", "WARN", "WARNING", "ERROR":
		return message{kind: kindLog, level: lvl, text: strings.TrimSpace(msg)}
	}
	return message{kind: kindLog, level: "INFO", text: rest}
}

func guessLevel(s string) string {
	l := strings.ToLower(s)
	switch {
	case strings.Contains(l, "error") || strings.Contains(l, "erro") || strings.Contains(l, "falha") || strings.Contains(l, "exception"):
		return "ERROR"
	case strings.Contains(l, "warn") || strings.Contains(l, "aviso"):
		return "WARN"
	}
	return "INFO"
}

// cp1252 cobre os caracteres 0x80–0x9F; o resto do ANSI é igual ao Latin-1.
var cp1252 = [32]rune{'€', '\u0081', '‚', 'ƒ', '„', '…', '†', '‡', 'ˆ', '‰', 'Š', '‹', 'Œ', '\u008d', 'Ž', '\u008f',
	'\u0090', '‘', '’', '“', '”', '•', '–', '—', '˜', '™', 'š', '›', 'œ', '\u009d', 'ž', 'Ÿ'}

// decode aceita UTF-8 ou ANSI do Windows (padrão do FileAppend no AHK).
func decode(b []byte) string {
	b = []byte(strings.TrimPrefix(string(b), "\ufeff"))
	if utf8.Valid(b) {
		return string(b)
	}
	var sb strings.Builder
	for _, c := range b {
		switch {
		case c < 0x80:
			sb.WriteByte(c)
		case c < 0xA0:
			sb.WriteRune(cp1252[c-0x80])
		default:
			sb.WriteRune(rune(c))
		}
	}
	return sb.String()
}
