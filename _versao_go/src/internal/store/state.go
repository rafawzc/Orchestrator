package store

import (
	"bytes"
	"encoding/json"
	"errors"
	"regexp"
	"time"

	"orchestrator/internal/redact"
)

// Limites do estado que os bots guardam via ORCH_STATE_SET.
const (
	maxStateValueBytes = 4 * 1024
	maxStateKeys       = 50
	maxStateKeyLen     = 100
)

var (
	ErrStateInvalid  = errors.New("estado: JSON inválido")
	ErrStateTooLarge = errors.New("estado: valor acima de 4 KB")
	ErrStateFull     = errors.New("estado: limite de 50 chaves por bot")
)

// stateValue é um valor de estado com a hora da última escrita (para expirar).
type stateValue struct {
	Value     json.RawMessage `json:"value"`
	UpdatedAt time.Time       `json:"updated_at"`
}

// SetBotState guarda um valor JSON do bot depois de mascarar todas as strings
// (valores e nomes de campos). JSON inválido, valor grande demais ou excesso de
// chaves são recusados.
func (s *Store) SetBotState(botID, key string, value json.RawMessage) error {
	clean, err := sanitizeState(value)
	if err != nil {
		return err
	}
	key = truncate(redact.Text(key), maxStateKeyLen)
	s.mu.Lock()
	defer s.mu.Unlock()
	cur := make(map[string]stateValue, len(s.botState[botID])+1)
	for k, v := range s.botState[botID] {
		cur[k] = v
	}
	if _, exists := cur[key]; !exists && len(cur) >= maxStateKeys {
		return ErrStateFull
	}
	cur[key] = stateValue{Value: clean, UpdatedAt: s.now()}
	s.botState[botID] = cur
	s.markDirty("bot_state.json")
	return nil
}

func sanitizeState(raw json.RawMessage) (json.RawMessage, error) {
	if len(raw) > maxStateValueBytes {
		return nil, ErrStateTooLarge
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var v any
	if err := dec.Decode(&v); err != nil {
		return nil, ErrStateInvalid
	}
	if dec.More() {
		return nil, ErrStateInvalid
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(maskJSON(v)); err != nil {
		return nil, ErrStateInvalid
	}
	out := bytes.TrimRight(buf.Bytes(), "\n")
	if len(out) > maxStateValueBytes {
		return nil, ErrStateTooLarge
	}
	return json.RawMessage(out), nil
}

// sensitiveKey reconhece nomes de campo cujo valor nunca deve ser guardado.
var sensitiveKey = regexp.MustCompile(`(?i)senha|password|passwd|pwd|token|secret|chave|api.?key|cpf|cnpj|cartao|card|credencial|cookie`)

const maskedSecret = "[segredo]"

// maskJSON mascara recursivamente strings, números e nomes de campos. O valor
// sob chave sensível é trocado por inteiro.
func maskJSON(v any) any {
	switch t := v.(type) {
	case string:
		return redact.Text(t)
	case json.Number:
		if m := redact.Text(t.String()); m != t.String() {
			return m
		}
		return t
	case []any:
		out := make([]any, len(t))
		for i, e := range t {
			out[i] = maskJSON(e)
		}
		return out
	case map[string]any:
		out := make(map[string]any, len(t))
		for k, e := range t {
			if sensitiveKey.MatchString(k) {
				out[redact.Text(k)] = maskedSecret
				continue
			}
			out[redact.Text(k)] = maskJSON(e)
		}
		return out
	}
	return v
}

func (s *Store) BotState(botID string) map[string]json.RawMessage {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make(map[string]json.RawMessage, len(s.botState[botID]))
	for k, v := range s.botState[botID] {
		out[k] = v.Value
	}
	return out
}

func (s *Store) pruneStateLocked(cutoff time.Time) {
	for bot, vals := range s.botState {
		for k, v := range vals {
			if !v.UpdatedAt.After(cutoff) {
				delete(vals, k)
			}
		}
		if len(vals) == 0 {
			delete(s.botState, bot)
		}
	}
}
