// Command orchestrator é o orquestrador de bots: um único executável com
// servidor local (127.0.0.1) e interface web embutida.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"orchestrator/internal/bots"
	"orchestrator/internal/chains"
	"orchestrator/internal/config"
	"orchestrator/internal/handoff"
	"orchestrator/internal/runner"
	"orchestrator/internal/store"
	"orchestrator/internal/web"
)

// version é preenchida no build: -ldflags "-X main.version=2.0.0".
var version = "dev"

const (
	watchInterval    = 2 * time.Second
	pruneInterval    = 15 * time.Minute
	botsStopWait     = 10 * time.Second
	chainsStopWait   = 5 * time.Second
	httpShutdownWait = 5 * time.Second
	probeTimeout     = 2 * time.Second
	maxProbeBody     = 64 << 10
	configWarningMsg = "O arquivo config\\orchestrator.json não pôde ser lido; usando valores padrão. Detalhes em logs\\orchestrator.log."
)

func main() {
	rootFlag := flag.String("root", "", "pasta do orquestrador (padrão: pasta do executável)")
	noWindow := flag.Bool("no-window", false, "não abre a janela da interface")
	portFlag := flag.Int("port", 0, "porta local (padrão: a do config\\orchestrator.json)")
	flag.Parse()
	if err := run(*rootFlag, *noWindow, *portFlag); err != nil {
		fmt.Fprintln(os.Stderr, "orchestrator:", err)
		showError("Orquestrador", err.Error())
		os.Exit(1)
	}
}

// defaultRoot usa a pasta do executável; com `go run` (binário temporário), a pasta atual.
func defaultRoot() string {
	if exe, err := os.Executable(); err == nil && !strings.Contains(exe, "go-build") {
		return filepath.Dir(exe)
	}
	cwd, _ := os.Getwd()
	return cwd
}

func run(rootFlag string, noWindow bool, portOverride int) error {
	root := rootFlag
	if root == "" {
		root = defaultRoot()
	}
	root, err := filepath.Abs(root)
	if err != nil {
		return errors.New("pasta inválida")
	}
	logFile, err := newRotatingFile(filepath.Join(root, "logs", "orchestrator.log"), maxLogBytes)
	if err != nil {
		return errors.New("não foi possível abrir logs\\orchestrator.log (pasta sem permissão de escrita?)")
	}
	defer logFile.Close()
	logger := log.New(io.MultiWriter(logFile, os.Stderr), "", log.LstdFlags)

	cfg, err := config.Load(root)
	warning := ""
	if err != nil {
		logger.Printf("configuração ignorada, usando padrões: %v", err)
		warning = configWarningMsg
	}
	if portOverride > 0 {
		cfg.Port = portOverride
	}

	ln, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(cfg.Port))
	if err != nil {
		if joinExisting(cfg, noWindow, root, logger) {
			return nil
		}
		logger.Printf("porta %d indisponível: %v", cfg.Port, err)
		return fmt.Errorf("a porta %d está em uso por outro programa (troque 'porta' em config\\orchestrator.json)", cfg.Port)
	}
	token, err := newToken()
	if err != nil {
		ln.Close()
		return err
	}
	if err := writeSession(cfg.DataDir, token, cfg.Port); err != nil {
		ln.Close()
		logger.Printf("gravando sessão: %v", err)
		return errors.New("não foi possível gravar data\\session.token (pasta sem permissão de escrita?)")
	}
	defer removeSession(cfg.DataDir, token)
	return serve(root, cfg, ln, token, warning, noWindow, logger)
}

// joinExisting trata a segunda instância: se a porta é de um orquestrador nosso
// (confirmado pelo token em data\session.token), só abre a janela dele.
func joinExisting(cfg config.Config, noWindow bool, root string, logger *log.Logger) bool {
	token, port, err := readSession(cfg.DataDir)
	if err != nil || port != cfg.Port || !alreadyRunning(port, token) {
		return false
	}
	logger.Printf("já há um orquestrador na porta %d; abrindo a janela", port)
	if !noWindow {
		openWindow(loginURL(port, token), root, logger)
	}
	return true
}

// alreadyRunning confirma, com o token da sessão, que quem ocupa a porta é o nosso orquestrador:
// /api/system precisa responder JSON com version e started_at.
func alreadyRunning(port int, token string) bool {
	req, err := http.NewRequest(http.MethodGet, "http://127.0.0.1:"+strconv.Itoa(port)+"/api/system", nil)
	if err != nil {
		return false
	}
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := (&http.Client{Timeout: probeTimeout}).Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return false
	}
	var info struct {
		Version   string `json:"version"`
		StartedAt string `json:"started_at"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, maxProbeBody)).Decode(&info); err != nil {
		return false
	}
	return info.Version != "" && info.StartedAt != ""
}

func serve(root string, cfg config.Config, ln net.Listener, token, warning string, noWindow bool, logger *log.Logger) error {
	st, err := store.Open(store.Options{Dir: cfg.DataDir, DetailTTL: cfg.DetailRetention(), StatsDays: cfg.AggregateRetentionDays, Logf: logger.Printf})
	if err != nil {
		ln.Close()
		logger.Printf("abrindo armazenamento: %v", err)
		return errors.New("não foi possível abrir a pasta data (sem permissão ou disco cheio?)")
	}
	cat, err := bots.NewCatalog(cfg)
	if err != nil {
		ln.Close()
		st.Close()
		logger.Printf("catálogo de bots: %v", err)
		return errors.New("não foi possível ler a pasta bots")
	}
	hub := web.NewHub()
	mgr := runner.New(cfg, st, hub, cat.Lookup)
	mgr.Logf = logger.Printf
	exists := func(id string) bool { _, ok := cat.Lookup(id); return ok }
	chainSvc, err := chains.New(cfg, st, mgr, hub, chains.WithExists(exists))
	if err != nil {
		ln.Close()
		st.Close()
		logger.Printf("cadeias: %v", err)
		return errors.New("config\\chains.json inválido: corrija ou apague o arquivo")
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	handler := web.New(web.Deps{
		Config: cfg, Catalog: cat, Store: st, Runner: mgr, Chains: chainSvc, Hub: hub,
		Version: version, Logger: logger, Shutdown: stop, Done: ctx.Done(),
		Token: token, ConfigWarning: warning,
	})
	srv := &http.Server{
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       5 * time.Minute, // uploads de até 20 MB; sem WriteTimeout global por causa do SSE (que usa prazo por escrita)
		IdleTimeout:       2 * time.Minute,
		MaxHeaderBytes:    64 << 10,
		ErrorLog:          logger,
	}
	serveErr := make(chan error, 1)
	go func() { serveErr <- srv.Serve(ln) }()

	go background(ctx, cfg, cat, mgr, st)
	// Esta é a única instância (a porta era nossa): o perfil de uma janela anterior não deve sobrar.
	removeWindowProfile(root)
	defer removeWindowProfile(root)
	logger.Printf("orquestrador %s em http://127.0.0.1:%d/ (pasta %s)", version, cfg.Port, root)
	if !noWindow {
		openWindow(loginURL(cfg.Port, token), root, logger)
	}

	var runErr error
	select {
	case err := <-serveErr:
		stop()
		logger.Printf("servidor parou: %v", err)
		runErr = errors.New("o servidor local parou de forma inesperada (veja logs\\orchestrator.log)")
	case <-ctx.Done():
	}
	logger.Println("encerrando")
	shutdownAll(srv, chainSvc, mgr, st, logger)
	return runErr
}

// shutdownAll encerra na ordem: impede novos passos de cadeia, fecha os bots
// (espera até 10 s), espera as cadeias, fecha o servidor HTTP e por fim grava o store.
func shutdownAll(srv *http.Server, chainSvc *chains.Service, mgr *runner.Manager, st *store.Store, logger *log.Logger) {
	chainSvc.Close()
	mgr.StopAll()
	deadline := time.Now().Add(botsStopWait)
	for len(mgr.Running()) > 0 && time.Now().Before(deadline) {
		time.Sleep(200 * time.Millisecond)
	}
	if n := len(mgr.Running()); n > 0 {
		logger.Printf("%d bot(s) não fecharam a tempo", n)
	}
	if !chainSvc.Wait(chainsStopWait) {
		logger.Println("cadeia ainda em andamento ao encerrar")
	}
	ctx, cancel := context.WithTimeout(context.Background(), httpShutdownWait)
	defer cancel()
	if err := srv.Shutdown(ctx); err != nil && !errors.Is(err, http.ErrServerClosed) {
		logger.Printf("encerrando servidor: %v", err)
	}
	if err := st.Close(); err != nil {
		logger.Printf("gravando dados ao encerrar: %v", err)
	}
}

// prune apaga dados vencidos: detalhes do store e arquivos de troca antigos.
func prune(cfg config.Config, st *store.Store) {
	st.Prune()
	handoff.Prune(cfg.HandoffDir, cfg.DetailRetention(), cfg.InboxRetention(), time.Now())
}

// background roda a descoberta de bots, a vigilância dos bots e a limpeza periódica.
func background(ctx context.Context, cfg config.Config, cat *bots.Catalog, mgr *runner.Manager, st *store.Store) {
	prune(cfg, st)
	discover := time.NewTicker(time.Duration(cfg.DiscoveryIntervalSec) * time.Second)
	watch := time.NewTicker(watchInterval)
	pruneTick := time.NewTicker(pruneInterval)
	defer discover.Stop()
	defer watch.Stop()
	defer pruneTick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-discover.C:
			cat.Refresh()
		case <-watch.C:
			mgr.Watch()
		case <-pruneTick.C:
			prune(cfg, st)
		}
	}
}
