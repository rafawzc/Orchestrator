package main

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"orchestrator/internal/config"
)

const (
	tokenFile = "session.token"
	portFile  = "session.port"
	tokenSize = 32
)

// newToken gera o segredo da sessão: 32 bytes aleatórios em hexadecimal.
func newToken() (string, error) {
	b := make([]byte, tokenSize)
	if _, err := rand.Read(b); err != nil {
		return "", fmt.Errorf("gerando token da sessão: %w", err)
	}
	return hex.EncodeToString(b), nil
}

// writeSession grava token e porta (0600) para a janela e para a segunda instância.
func writeSession(dataDir, token string, port int) error {
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return err
	}
	if err := config.WriteFileAtomic(filepath.Join(dataDir, tokenFile), []byte(token)); err != nil {
		return err
	}
	return config.WriteFileAtomic(filepath.Join(dataDir, portFile), []byte(strconv.Itoa(port)))
}

// readSession lê a sessão de uma instância já em execução.
func readSession(dataDir string) (string, int, error) {
	rawTok, err := os.ReadFile(filepath.Join(dataDir, tokenFile))
	if err != nil {
		return "", 0, err
	}
	rawPort, err := os.ReadFile(filepath.Join(dataDir, portFile))
	if err != nil {
		return "", 0, err
	}
	token := strings.TrimSpace(string(rawTok))
	port, err := strconv.Atoi(strings.TrimSpace(string(rawPort)))
	if err != nil || port <= 0 || port > 65535 {
		return "", 0, errors.New("session.port inválido")
	}
	if token == "" {
		return "", 0, errors.New("session.token vazio")
	}
	return token, port, nil
}

// removeSession apaga os arquivos, mas só se ainda forem os deste processo.
func removeSession(dataDir, token string) {
	if cur, _, err := readSession(dataDir); err != nil || cur != token {
		return
	}
	_ = os.Remove(filepath.Join(dataDir, tokenFile))
	_ = os.Remove(filepath.Join(dataDir, portFile))
}

// loginURL é o endereço que a janela abre: troca o token por um cookie de sessão.
func loginURL(port int, token string) string {
	return "http://127.0.0.1:" + strconv.Itoa(port) + "/login?t=" + token
}
