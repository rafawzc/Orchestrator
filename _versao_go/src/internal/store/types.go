package store

import "time"

// Status de uma execução.
const (
	StatusRunning     = "running"
	StatusSuccess     = "success"
	StatusFailed      = "failed"
	StatusTimeout     = "timeout"
	StatusStopped     = "stopped"
	StatusInterrupted = "interrupted"
	StatusInfraError  = "infra_error"
)

// Tipo do ganho calculado para uma execução.
const (
	GainMeasured  = "medido"   // itens informados pelo bot x minutos por item
	GainEstimated = "estimado" // minutos fixos por execução com sucesso
)

type LogEntry struct {
	ID     int64     `json:"id"`
	TS     time.Time `json:"ts"`
	BotID  string    `json:"bot_id"`
	ExecID int64     `json:"execution_id"`
	Level  string    `json:"level"`
	Msg    string    `json:"message"`
	Source string    `json:"source"`
}

type Execution struct {
	ID           int64      `json:"id"`
	BotID        string     `json:"bot_id"`
	BotName      string     `json:"bot_name"`
	Trigger      string     `json:"trigger"`
	ChainRunID   string     `json:"chain_run_id,omitempty"`
	Status       string     `json:"status"`
	StartedAt    time.Time  `json:"started_at"`
	EndedAt      *time.Time `json:"ended_at,omitempty"`
	DurationMs   int64      `json:"duration_ms"`
	ExitCode     *int       `json:"exit_code,omitempty"`
	PID          int        `json:"pid"`
	Items        int64      `json:"items"`
	ItemsFailed  int64      `json:"items_failed"`
	MinutesSaved float64    `json:"minutes_saved"`
	GainKind     string     `json:"gain_kind,omitempty"`
	Note         string     `json:"note,omitempty"`
}

type Alert struct {
	ID     int64     `json:"id"`
	TS     time.Time `json:"ts"`
	BotID  string    `json:"bot_id"`
	Kind   string    `json:"kind"`
	Title  string    `json:"title"`
	Detail string    `json:"detail"`
	Acked  bool      `json:"acked"`
}

// DayStat é o resumo agregado de um bot em um dia. Não contém dado pessoal,
// por isso é guardado por mais tempo que os detalhes.
type DayStat struct {
	Runs             int64   `json:"runs"`
	Success          int64   `json:"success"`
	Failed           int64   `json:"failed"`
	Timeout          int64   `json:"timeout"`
	Stopped          int64   `json:"stopped"`
	Interrupted      int64   `json:"interrupted"`
	Items            int64   `json:"items"`
	ItemsFailed      int64   `json:"items_failed"`
	MinutesMeasured  float64 `json:"minutes_measured"`
	MinutesEstimated float64 `json:"minutes_estimated"`
	RuntimeMs        int64   `json:"runtime_ms"`
}

func (d DayStat) Add(o DayStat) DayStat {
	return DayStat{
		Runs:             d.Runs + o.Runs,
		Success:          d.Success + o.Success,
		Failed:           d.Failed + o.Failed,
		Timeout:          d.Timeout + o.Timeout,
		Stopped:          d.Stopped + o.Stopped,
		Interrupted:      d.Interrupted + o.Interrupted,
		Items:            d.Items + o.Items,
		ItemsFailed:      d.ItemsFailed + o.ItemsFailed,
		MinutesMeasured:  d.MinutesMeasured + o.MinutesMeasured,
		MinutesEstimated: d.MinutesEstimated + o.MinutesEstimated,
		RuntimeMs:        d.RuntimeMs + o.RuntimeMs,
	}
}

type StepRun struct {
	BotID      string `json:"bot_id"`
	ExecID     int64  `json:"execution_id"`
	Status     string `json:"status"`
	DurationMs int64  `json:"duration_ms"`
}

type ChainRun struct {
	ID        string     `json:"id"`
	ChainID   string     `json:"chain_id"`
	ChainName string     `json:"chain_name"`
	Status    string     `json:"status"`
	StartedAt time.Time  `json:"started_at"`
	EndedAt   *time.Time `json:"ended_at,omitempty"`
	Steps     []StepRun  `json:"steps"`
	Error     string     `json:"error,omitempty"`
}

// LogQuery filtra logs. Campos vazios não filtram.
type LogQuery struct {
	BotID   string
	ExecID  int64
	Level   string
	Text    string
	SinceID int64
	Limit   int
}
