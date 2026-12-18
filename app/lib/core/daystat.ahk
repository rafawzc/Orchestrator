#Requires AutoHotkey v2.0
; Resumo agregado de um bot em um dia (sem dado pessoal, guardado por mais tempo).

class DayStat {
    static IntKeys := ["runs", "success", "failed", "timeout", "stopped", "interrupted", "items", "items_failed", "runtime_ms"]
    static FloatKeys := ["minutes_measured", "minutes_estimated"]

    static Zero() {
        d := Map()
        for k in DayStat.IntKeys
            d[k] := 0
        for k in DayStat.FloatKeys
            d[k] := 0.0
        return d
    }

    static Add(a, b) {
        out := DayStat.Zero()
        for k in DayStat.IntKeys
            out[k] := (a.Has(k) ? a[k] : 0) + (b.Has(k) ? b[k] : 0)
        for k in DayStat.FloatKeys
            out[k] := (a.Has(k) ? a[k] : 0) + (b.Has(k) ? b[k] : 0)
        return out
    }

    ; Resumo de uma unica execucao finalizada.
    static Of(exec) {
        d := DayStat.Zero()
        d["runs"] := 1
        d["items"] := exec.Get("items", 0)
        d["items_failed"] := exec.Get("items_failed", 0)
        d["runtime_ms"] := exec.Get("duration_ms", 0)
        switch exec["status"] {
            case "success":
                d["success"] := 1
            case "timeout":
                d["timeout"] := 1
            case "stopped":
                d["stopped"] := 1
            case "interrupted":
                d["interrupted"] := 1
            default:
                d["failed"] := 1
        }
        minutes := exec.Get("minutes_saved", 0)
        if (exec.Get("gain_kind", "") = "medido")
            d["minutes_measured"] := minutes + 0.0
        else
            d["minutes_estimated"] := minutes + 0.0
        return d
    }

    ; Media por dia (divisao inteira como no Go para contadores).
    static Average(d, n) {
        out := DayStat.Zero()
        if (n <= 0)
            return out
        for k in DayStat.IntKeys
            out[k] := d[k] // n
        for k in DayStat.FloatKeys
            out[k] := d[k] / n
        return out
    }

    static GainMode(d) {
        m := d["minutes_measured"] > 0
        e := d["minutes_estimated"] > 0
        if (m && e)
            return "misto"
        if m
            return "medido"
        if e
            return "estimado"
        return ""
    }
}
