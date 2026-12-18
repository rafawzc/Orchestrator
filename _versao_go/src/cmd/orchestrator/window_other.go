//go:build !windows

package main

import (
	"log"
	"strings"
)

// openWindow só existe de verdade no Windows; aqui apenas informa o endereço
// (sem o token, que não deve ir para o log).
func openWindow(url, root string, logger *log.Logger) {
	base, _, _ := strings.Cut(url, "?")
	logger.Printf("abra %s no navegador (o token está em data/session.token)", base)
}

// showError só mostra caixa de diálogo no Windows; aqui a mensagem já foi para o stderr.
func showError(title, msg string) {}
