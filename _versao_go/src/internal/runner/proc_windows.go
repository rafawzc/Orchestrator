//go:build windows

package runner

import (
	"fmt"
	"os/exec"
	"strconv"
	"sync"
	"syscall"
	"unsafe"
)

const (
	createNoWindow  = 0x08000000
	createSuspended = 0x00000004

	processSetQuota      = 0x0100
	processTerminate     = 0x0001
	processSuspendResume = 0x0800

	jobObjectLimitKillOnJobClose    = 0x2000
	jobObjectExtendedLimitInfoClass = 9
)

var (
	kernel32               = syscall.NewLazyDLL("kernel32.dll")
	procCreateJobObject    = kernel32.NewProc("CreateJobObjectW")
	procSetInformationJob  = kernel32.NewProc("SetInformationJobObject")
	procAssignProcessToJob = kernel32.NewProc("AssignProcessToJobObject")
	procOpenProcess        = kernel32.NewProc("OpenProcess")
	ntdll                  = syscall.NewLazyDLL("ntdll.dll")
	procNtResumeProcess    = ntdll.NewProc("NtResumeProcess")
	jobOnce                sync.Once
	jobHandle              syscall.Handle
	jobErr                 error
)

type ioCounters struct {
	ReadOperationCount, WriteOperationCount, OtherOperationCount uint64
	ReadTransferCount, WriteTransferCount, OtherTransferCount    uint64
}

type jobBasicLimitInformation struct {
	PerProcessUserTimeLimit int64
	PerJobUserTimeLimit     int64
	LimitFlags              uint32
	MinimumWorkingSetSize   uintptr
	MaximumWorkingSetSize   uintptr
	ActiveProcessLimit      uint32
	Affinity                uintptr
	PriorityClass           uint32
	SchedulingClass         uint32
}

type jobExtendedLimitInformation struct {
	BasicLimitInformation jobBasicLimitInformation
	IoInfo                ioCounters
	ProcessMemoryLimit    uintptr
	JobMemoryLimit        uintptr
	PeakProcessMemoryUsed uintptr
	PeakJobMemoryUsed     uintptr
}

// procAttr cria o bot suspenso: ele só roda depois de preso ao Job Object, para que
// nenhum filho escape do job. Quem usa procAttr para iniciar um bot deve chamar releaseToJob.
func procAttr() *syscall.SysProcAttr {
	return &syscall.SysProcAttr{CreationFlags: createNoWindow | createSuspended}
}

// stopAttr é para processos auxiliares (taskkill), que não precisam ficar suspensos.
func stopAttr() *syscall.SysProcAttr {
	return &syscall.SysProcAttr{CreationFlags: createNoWindow}
}

// ensureJob cria (uma vez) o Job Object que mata todos os bots quando o último
// handle dele fecha, isto é, quando o orquestrador termina ou cai.
func ensureJob() (syscall.Handle, error) {
	jobOnce.Do(func() {
		h, _, err := procCreateJobObject.Call(0, 0)
		if h == 0 {
			jobErr = fmt.Errorf("CreateJobObject: %w", err)
			return
		}
		info := jobExtendedLimitInformation{}
		info.BasicLimitInformation.LimitFlags = jobObjectLimitKillOnJobClose
		r, _, err := procSetInformationJob.Call(h, jobObjectExtendedLimitInfoClass, uintptr(unsafe.Pointer(&info)), unsafe.Sizeof(info))
		if r == 0 {
			_ = syscall.CloseHandle(syscall.Handle(h))
			jobErr = fmt.Errorf("SetInformationJobObject: %w", err)
			return
		}
		jobHandle = syscall.Handle(h)
	})
	return jobHandle, jobErr
}

// releaseToJob prende o bot (criado suspenso) ao Job Object e o retoma. Mesmo que o job
// falhe, o bot é retomado: jobErr só avisa que ele não ficou preso ao orquestrador.
// fatal != nil significa que o processo não pôde ser retomado e deve ser encerrado.
func releaseToJob(pid int) (jobErr, fatal error) {
	ph, _, err := procOpenProcess.Call(processSetQuota|processTerminate|processSuspendResume, 0, uintptr(pid))
	if ph == 0 {
		return fmt.Errorf("OpenProcess: %w", err), fmt.Errorf("não foi possível retomar o processo: %w", err)
	}
	defer syscall.CloseHandle(syscall.Handle(ph))
	jobErr = assignToJob(ph)
	if status, _, _ := procNtResumeProcess.Call(ph); status != 0 {
		fatal = fmt.Errorf("NtResumeProcess: status 0x%x", status)
	}
	return jobErr, fatal
}

func assignToJob(ph uintptr) error {
	job, err := ensureJob()
	if err != nil {
		return err
	}
	if r, _, err := procAssignProcessToJob.Call(uintptr(job), ph); r == 0 {
		return fmt.Errorf("AssignProcessToJobObject: %w", err)
	}
	return nil
}

// stopTree pede para o bot e seus filhos fecharem; force=true mata na hora.
func stopTree(pid int, force bool) error {
	args := []string{"/T", "/PID", strconv.Itoa(pid)}
	if force {
		args = append([]string{"/F"}, args...)
	}
	cmd := exec.Command("taskkill", args...)
	cmd.SysProcAttr = stopAttr()
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("taskkill: %w (%s)", err, firstLine(out))
	}
	return nil
}

func firstLine(b []byte) string {
	for i, c := range b {
		if c == '\n' || c == '\r' {
			return string(b[:i])
		}
	}
	return string(b)
}
