package main

import (
	"os"
	"path/filepath"
	"time"
)

const (
	windowProfileDir    = "janela" // dentro de data\: perfil do Edge usado pela janela
	profileRemoveTries  = 5
	profileRemoveWaitMs = 300
)

// removeWindowProfile apaga o perfil do navegador da janela (cookies, cache, histórico):
// nada da navegação fica no disco. É best-effort: o Edge pode estar segurando arquivos,
// então tenta algumas vezes e ignora o que não conseguir apagar.
func removeWindowProfile(root string) {
	dir := filepath.Join(root, "data", windowProfileDir)
	for i := 0; i < profileRemoveTries; i++ {
		if err := os.RemoveAll(dir); err == nil {
			return
		}
		time.Sleep(profileRemoveWaitMs * time.Millisecond)
	}
}
