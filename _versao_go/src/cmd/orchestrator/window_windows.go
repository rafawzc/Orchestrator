//go:build windows

package main

import (
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"unsafe"
)

const (
	mbOK        = 0x00000000
	mbIconError = 0x00000010
)

// showError mostra a falha numa caixa de diálogo: o executável não tem console,
// então sem isso o usuário não veria nada.
func showError(title, msg string) {
	t, err1 := syscall.UTF16PtrFromString(title)
	m, err2 := syscall.UTF16PtrFromString(msg)
	if err1 != nil || err2 != nil {
		return
	}
	proc := syscall.NewLazyDLL("user32.dll").NewProc("MessageBoxW")
	_, _, _ = proc.Call(0, uintptr(unsafe.Pointer(m)), uintptr(unsafe.Pointer(t)), mbOK|mbIconError)
}

// edgePath procura o Microsoft Edge nos locais padrão de instalação.
func edgePath() string {
	var bases []string
	for _, env := range []string{"ProgramFiles(x86)", "ProgramFiles", "LOCALAPPDATA"} {
		if v := os.Getenv(env); v != "" {
			bases = append(bases, v)
		}
	}
	for _, base := range bases {
		p := filepath.Join(base, "Microsoft", "Edge", "Application", "msedge.exe")
		if info, err := os.Stat(p); err == nil && !info.IsDir() {
			return p
		}
	}
	return ""
}

// openWindow abre a interface como app do Edge (sem barra de endereço); sem
// Edge, usa o navegador padrão do Windows.
func openWindow(url, root string, logger *log.Logger) {
	var cmd *exec.Cmd
	if edge := edgePath(); edge != "" {
		profile := filepath.Join(root, "data", "janela")
		cmd = exec.Command(edge, "--app="+url, "--user-data-dir="+profile, "--no-first-run")
	} else {
		cmd = exec.Command("rundll32", "url.dll,FileProtocolHandler", url)
	}
	if err := cmd.Start(); err != nil {
		logger.Printf("não foi possível abrir a janela: %v", err)
		return
	}
	go func() { _ = cmd.Wait() }()
}
