//go:build !windows

package runner

import (
	"errors"
	"syscall"
)

func procAttr() *syscall.SysProcAttr {
	return &syscall.SysProcAttr{Setpgid: true}
}

// releaseToJob só faz algo no Windows (Job Object + processo criado suspenso); aqui o
// grupo de processos basta.
func releaseToJob(pid int) (jobErr, fatal error) { return nil, nil }

// stopTree envia SIGTERM (ou SIGKILL com force) ao grupo de processos do bot.
func stopTree(pid int, force bool) error {
	sig := syscall.SIGTERM
	if force {
		sig = syscall.SIGKILL
	}
	if err := syscall.Kill(-pid, sig); err != nil && !errors.Is(err, syscall.ESRCH) {
		return err
	}
	return nil
}
