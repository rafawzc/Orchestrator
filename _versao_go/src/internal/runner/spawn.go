package runner

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"orchestrator/internal/bots"
	"orchestrator/internal/handoff"
	"orchestrator/internal/store"
)

func (m *Manager) spawn(r *run, opt StartOptions) (store.Execution, error) {
	bot := r.bot
	r.mu.Lock()
	e := r.exec
	r.mu.Unlock()
	argv, err := m.command(bot)
	if err != nil {
		return m.failToStart(e, err), err
	}
	dirs, err := handoff.For(m.cfg.HandoffDir, bot.ID)
	if err != nil {
		m.logf("pastas de troca do bot %s: %v", bot.ID, err)
		ie := infraf("não foi possível preparar as pastas de troca do bot")
		return m.failToStart(e, ie), ie
	}
	out := dirs.Outbox
	if opt.OutputDir != "" {
		out = opt.OutputDir
	}
	pr, pw := io.Pipe()
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Dir = bot.Path
	cmd.Stdout, cmd.Stderr = pw, pw
	cmd.SysProcAttr = procAttr()
	cmd.WaitDelay = 5 * time.Second
	cmd.Env = append(os.Environ(),
		"ORCHESTRATOR_BOT_ID="+bot.ID,
		"ORCHESTRATOR_EXECUTION_ID="+strconv.FormatInt(e.ID, 10),
		"ORCHESTRATOR_CHAIN_RUN_ID="+opt.ChainRunID,
		fmt.Sprintf("ORCHESTRATOR_API=http://127.0.0.1:%d", m.cfg.Port),
		"ORCHESTRATOR_ROOT="+m.cfg.Root,
		"ORCHESTRATOR_INPUT_DIR="+dirs.Inbox,
		"ORCHESTRATOR_OUTPUT_DIR="+out,
		"ORCHESTRATOR_DONE_DIR="+dirs.Done,
		"ORCHESTRATOR_ERROR_DIR="+dirs.Error,
		"PYTHONUNBUFFERED=1",
	)
	if err := cmd.Start(); err != nil {
		pw.Close()
		m.logf("abrindo o processo do bot %s: %v", bot.ID, err)
		ie := infraf("não foi possível abrir o processo (%s)", safeStartError(err))
		return m.failToStart(e, ie), ie
	}
	pid := cmd.Process.Pid
	jobErr, fatal := releaseToJob(pid)
	if fatal != nil { // não foi possível retomar o processo suspenso: não deixa ele pendurado
		_ = cmd.Process.Kill()
		go func() { _ = pr.Close(); _ = cmd.Wait(); pw.Close() }()
		m.logf("retomando o processo do bot %s: %v", bot.ID, fatal)
		ie := infraf("não foi possível iniciar o processo do bot")
		return m.failToStart(e, ie), ie
	}
	if updated, ok := m.st.UpdateExecution(e.ID, func(x store.Execution) store.Execution { x.PID = pid; return x }); ok {
		e = updated
	} else {
		e.PID = pid
	}
	r.mu.Lock()
	r.exec, r.cmd, r.started = e, cmd, m.now()
	stopNow := r.stopReq
	r.mu.Unlock()
	m.log(e, "INFO", fmt.Sprintf("Iniciado (PID %d, origem: %s)", pid, e.Trigger))
	if jobErr != nil {
		m.logf("job object do bot %s: %v", bot.ID, jobErr)
		m.log(e, "WARN", "O bot não ficou preso ao orquestrador: se o orquestrador cair, ele pode continuar rodando")
	}
	m.publishStatus(e)
	if stopNow { // o operador pediu parada enquanto o processo subia
		go m.terminate(r)
	}

	readDone := make(chan struct{})
	go m.readOutput(r, pr, readDone)
	go func() {
		waitErr := cmd.Wait()
		pw.Close()
		<-readDone
		m.finish(r, waitErr)
	}()
	return e, nil
}

// safeStartError descreve a falha de cmd.Start sem caminhos absolutos.
func safeStartError(err error) string {
	var pe *fs.PathError
	if errors.As(err, &pe) {
		return fmt.Sprintf("%s %s: %v", pe.Op, filepath.Base(pe.Path), pe.Err)
	}
	var ee *exec.Error
	if errors.As(err, &ee) {
		return fmt.Sprintf("%s: %v", filepath.Base(ee.Name), ee.Err)
	}
	return "erro do sistema"
}

func (m *Manager) failToStart(e store.Execution, err error) store.Execution {
	var ie *InfraError
	msg := "erro ao iniciar o bot"
	if errors.As(err, &ie) {
		msg = ie.Msg
	}
	ended := m.now()
	e.Status = store.StatusInfraError
	e.Note = msg
	e.EndedAt = &ended
	e.DurationMs = ended.Sub(e.StartedAt).Milliseconds()
	m.log(e, "ERROR", "Não iniciou: "+msg)
	m.st.FinishExecution(e)
	if saved, ok := m.st.Execution(e.ID); ok {
		e = saved
	}
	a := m.st.RaiseAlert(store.Alert{BotID: e.BotID, Kind: "infra", Title: e.BotName + " não iniciou", Detail: msg})
	m.pub.Publish("alert", a)
	m.publishStatus(e)
	return e
}

// batUnsafeChars são metacaracteres do cmd.exe que permitiriam injetar comandos pelo nome do arquivo.
const batUnsafeChars = "&|<>^%!"

// resolveRelative mantém o programa do bot dentro da pasta dele: caminho relativo
// (com separador) é resolvido na pasta e não pode sair dela; nome simples vai para o
// PATH; caminho absoluto é respeitado como foi declarado.
func resolveRelative(folder string, argv []string) error {
	prog := argv[0]
	if filepath.IsAbs(prog) {
		return nil
	}
	p := filepath.Join(folder, filepath.FromSlash(strings.ReplaceAll(prog, "\\", "/")))
	if !insideFolder(folder, p) {
		return infraf("o programa do bot precisa ficar dentro da pasta do bot")
	}
	if strings.ContainsAny(prog, "/\\") || fileExists(p) {
		argv[0] = p
	}
	return nil
}

func insideFolder(folder, p string) bool {
	rel, err := filepath.Rel(folder, p)
	return err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

// command monta a linha de comando conforme o tipo do bot.
func (m *Manager) command(b bots.Bot) ([]string, error) {
	if len(b.Command) > 0 {
		argv := append([]string(nil), b.Command...)
		if err := resolveRelative(b.Path, argv); err != nil {
			return nil, err
		}
		return argv, nil
	}
	if !fileExists(b.Entry) {
		return nil, infraf("arquivo do bot não encontrado: %s", filepath.Base(b.Entry))
	}
	switch b.Type {
	case "ahk":
		ahk := m.findAHK()
		if ahk == "" {
			return nil, infraf("AutoHotkey não encontrado (coloque o AutoHotkey64.exe em tools\\ahk)")
		}
		return []string{ahk, "/ErrorStdOut", b.Entry}, nil
	case "python":
		for _, name := range []string{"python", "py", "pythonw"} {
			if p, err := exec.LookPath(name); err == nil {
				return []string{p, "-u", b.Entry}, nil
			}
		}
		return nil, infraf("Python não está instalado nesta máquina")
	case "bat":
		if strings.ContainsAny(b.Entry, batUnsafeChars) {
			return nil, infraf("o caminho do .bat tem caracteres que o cmd interpreta (%s); renomeie o arquivo ou a pasta", batUnsafeChars)
		}
		return []string{"cmd.exe", "/c", b.Entry}, nil
	case "powershell":
		return []string{"powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", b.Entry}, nil
	case "exe":
		return []string{b.Entry}, nil
	}
	return nil, infraf("tipo de bot desconhecido: %s", b.Type)
}

// findAHK procura o AutoHotkey: executáveis portáteis em tools\ahk, depois as
// instalações (v2 primeiro), depois o launcher AutoHotkeyUX.exe e por fim o PATH.
func (m *Manager) findAHK() string {
	dir := filepath.Join(m.cfg.ToolsDir, "ahk")
	for _, n := range []string{"AutoHotkey64.exe", "AutoHotkey.exe", "AutoHotkey32.exe"} {
		if p := filepath.Join(dir, n); fileExists(p) {
			return p
		}
	}
	for _, p := range m.cfg.AHKPaths {
		if fileExists(p) {
			return p
		}
	}
	if p := filepath.Join(dir, "AutoHotkeyUX.exe"); fileExists(p) {
		return p
	}
	for _, n := range []string{"AutoHotkey64.exe", "AutoHotkey.exe"} {
		if p, err := exec.LookPath(n); err == nil {
			return p
		}
	}
	return ""
}

// AHKPath expõe o AutoHotkey encontrado (para a tela de Saúde).
func (m *Manager) AHKPath() string { return m.findAHK() }

// terminate pede para o processo fechar e força depois do prazo.
func (m *Manager) terminate(r *run) {
	select {
	case <-r.done:
		return
	default:
	}
	r.mu.Lock()
	pid := 0
	if r.cmd != nil && r.cmd.Process != nil {
		pid = r.cmd.Process.Pid
	}
	e := r.exec
	r.mu.Unlock()
	if pid == 0 {
		return
	}
	if err := stopTree(pid, false); err != nil {
		m.log(e, "DEBUG", "Encerramento gracioso não confirmado: "+err.Error())
	}
	select {
	case <-r.done:
	case <-time.After(stopGrace):
		if err := stopTree(pid, true); err != nil {
			m.log(e, "WARN", "Não foi possível forçar o encerramento: "+err.Error())
		}
	}
}

func fileExists(p string) bool {
	info, err := os.Stat(p)
	return err == nil && !info.IsDir()
}
