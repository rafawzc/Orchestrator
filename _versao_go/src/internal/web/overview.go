package web

import (
	"fmt"
	"sort"
	"time"

	"orchestrator/internal/bots"
	"orchestrator/internal/store"
)

type DayPoint struct {
	Day string `json:"day"`
	store.DayStat
}

type BotGain struct {
	ID             string        `json:"id"`
	Name           string        `json:"name"`
	Week           store.DayStat `json:"week"`
	Today          store.DayStat `json:"today"`
	SuccessRate    float64       `json:"success_rate"`
	AvgRuntimeMs   int64         `json:"avg_runtime_ms"`
	MinutesPerItem float64       `json:"minutes_per_item"`
	MinutesSaved   float64       `json:"minutes_saved"`
	Trend          []float64     `json:"trend"`
	GainMode       string        `json:"gain_mode"` // "medido" | "estimado" | "misto" | "" (sem ganho)
}

type Overview struct {
	Days        []DayPoint    `json:"days"`
	Today       store.DayStat `json:"today"`
	PreviousAvg store.DayStat `json:"previous_avg"`
	Week        store.DayStat `json:"week"`
	GainMode    string        `json:"gain_mode"`
	HourlyCost  float64       `json:"hourly_cost"`
	Bots        []BotGain     `json:"bots"`
	Insights    []string      `json:"insights"`
}

// BuildOverview monta o painel de ganho a partir dos resumos diários.
func BuildOverview(stats map[string]map[string]store.DayStat, list []bots.Bot, days int, hourlyCost float64, now time.Time) Overview {
	if days <= 0 {
		days = 7
	}
	keys := make([]string, days)
	for i := 0; i < days; i++ {
		keys[i] = now.In(time.Local).AddDate(0, 0, i-days+1).Format("2006-01-02")
	}
	todayKey := keys[days-1]
	ov := Overview{HourlyCost: hourlyCost}

	names := map[string]string{}
	known := map[string]bots.Bot{}
	for _, b := range list {
		names[b.ID] = b.Name
		known[b.ID] = b
	}
	perBot := map[string]*BotGain{}
	get := func(id string) *BotGain {
		if g, ok := perBot[id]; ok {
			return g
		}
		name := names[id]
		if name == "" {
			name = id
		}
		g := &BotGain{ID: id, Name: name, Trend: make([]float64, days)}
		if b, ok := known[id]; ok {
			g.MinutesPerItem, g.MinutesSaved = b.MinutesPerItem, b.MinutesSaved
		}
		perBot[id] = g
		return g
	}
	for _, b := range list {
		get(b.ID)
	}
	var previous store.DayStat
	for i, day := range keys {
		var total store.DayStat
		for id, st := range stats[day] {
			total = total.Add(st)
			g := get(id)
			g.Week = g.Week.Add(st)
			g.Trend[i] = st.MinutesMeasured + st.MinutesEstimated
			if day == todayKey {
				g.Today = st
			}
		}
		ov.Days = append(ov.Days, DayPoint{Day: day, DayStat: total})
		ov.Week = ov.Week.Add(total)
		if day == todayKey {
			ov.Today = total
		} else {
			previous = previous.Add(total)
		}
	}
	ov.GainMode = gainMode(ov.Week)
	ov.PreviousAvg = average(previous, int64(days-1))

	for _, g := range perBot {
		if g.Week.Runs > 0 {
			g.SuccessRate = float64(g.Week.Success) / float64(g.Week.Runs)
			g.AvgRuntimeMs = g.Week.RuntimeMs / g.Week.Runs
		}
		g.GainMode = gainMode(g.Week)
		ov.Bots = append(ov.Bots, *g)
	}
	sort.Slice(ov.Bots, func(i, j int) bool {
		a, b := ov.Bots[i].Week, ov.Bots[j].Week
		ga, gb := a.MinutesMeasured+a.MinutesEstimated, b.MinutesMeasured+b.MinutesEstimated
		if ga != gb {
			return ga > gb
		}
		return ov.Bots[i].Name < ov.Bots[j].Name
	})
	ov.Insights = insights(ov, list)
	return ov
}

// gainMode diz de onde vem o ganho: itens informados (medido), minutos fixos por
// execução (estimado), os dois (misto) ou nenhum ("").
func gainMode(d store.DayStat) string {
	switch {
	case d.MinutesMeasured > 0 && d.MinutesEstimated > 0:
		return "misto"
	case d.MinutesMeasured > 0:
		return "medido"
	case d.MinutesEstimated > 0:
		return "estimado"
	}
	return ""
}

func average(d store.DayStat, n int64) store.DayStat {
	if n <= 0 {
		return store.DayStat{}
	}
	return store.DayStat{
		Runs: d.Runs / n, Success: d.Success / n, Failed: d.Failed / n, Timeout: d.Timeout / n,
		Stopped: d.Stopped / n, Interrupted: d.Interrupted / n, Items: d.Items / n, ItemsFailed: d.ItemsFailed / n,
		MinutesMeasured: d.MinutesMeasured / float64(n), MinutesEstimated: d.MinutesEstimated / float64(n),
		RuntimeMs: d.RuntimeMs / n,
	}
}

// insights gera avisos curtos e acionáveis para o topo do painel.
func insights(ov Overview, list []bots.Bot) []string {
	var out []string
	for _, g := range ov.Bots {
		if g.Today.Failed+g.Today.Timeout >= 2 {
			out = append(out, fmt.Sprintf("%s falhou %d vezes hoje.", g.Name, g.Today.Failed+g.Today.Timeout))
		}
		if g.Week.Runs >= 3 && g.SuccessRate < 0.7 {
			out = append(out, fmt.Sprintf("%s teve só %.0f%% de sucesso nos últimos 7 dias.", g.Name, g.SuccessRate*100))
		}
	}
	noGain, estimated := 0, 0
	for _, b := range list {
		if b.MinutesSaved == 0 && b.MinutesPerItem == 0 {
			noGain++
		} else if b.MinutesPerItem == 0 {
			estimated++
		}
	}
	if noGain > 0 {
		out = append(out, fmt.Sprintf("%d bot(s) sem ganho configurado: ajuste em Bots → Ganho.", noGain))
	}
	if estimated > 0 {
		out = append(out, fmt.Sprintf("%d bot(s) usam ganho estimado por execução. Para ganho real, configure minutos por item e use OrchItems() no bot.", estimated))
	}
	return out
}
