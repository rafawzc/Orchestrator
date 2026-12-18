package store

import "orchestrator/internal/redact"

// cleanText mascara dados pessoais e limita o tamanho antes de guardar.
func cleanText(text string, n int) string {
	return truncate(redact.Text(text), n)
}

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n]) + "…"
}
