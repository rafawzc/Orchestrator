#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\panel_table.ahk"
; Agrupa as operacoes do painel em eventos "panel" (BOT-PANEL.md, secao 7.1). A ponte chama Add a cada
; operacao e Flush a cada ~300 ms. Dentro do lote: "set" mesclado (o ultimo vence), "rows" mesclado por
; chave, "status" so o ultimo, "log" acumulado (ate 200) e "result" so o ultimo por id. Lote com mais de
; 500 linhas alteradas, mais de 1 MB ou lacuna no seq vira {resync:true, ops:[]}: a UI busca a foto.
;
; Os dados passam so em memoria e para a UI: nada aqui e registrado em log.

class PanelBatcher {
    static MaxRows := 500
    static MaxBytes := 1048576
    static MaxLogEntries := 200
    static MaxItems := 5000      ; operacoes cruas pendentes por painel; acima disso vira resync

    __New() {
        this.groups := Map()
        this.flushing := false
    }

    ; d: {bot_id, execution_id, seq, op}
    Add(d) {
        key := d["bot_id"] "|" d["execution_id"]
        if !this.groups.Has(key)
            this.groups[key] := Map("bot_id", d["bot_id"], "execution_id", d["execution_id"], "last", "", "items", [], "tail", 0, "overflow", false)
        g := this.groups[key]
        g["tail"] := d["seq"]
        if (g["items"].Length >= PanelBatcher.MaxItems) {
            g["overflow"] := true   ; descarta a operacao crua: o lote sai como resync
            return
        }
        g["items"].Push(d)
    }

    ; Depois de uma falha ao agrupar: o proximo lote de cada painel sai como resync (a UI busca a foto).
    MarkLost() {
        for key, g in this.groups
            g["last"] := -1
    }

    ; Devolve os eventos (dados de "panel") dos grupos com operacoes pendentes. Nao reentra: uma
    ; chamada aninhada (timer no meio de outra) devolve vazio.
    Flush() {
        if this.flushing
            return []
        this.flushing := true
        out := []
        finished := []
        try {
            keys := []
            for key in this.groups
                keys.Push(key)
            for key in keys {
                g := this.groups[key]
                items := g["items"]
                if (items.Length = 0)
                    continue
                g["items"] := []
                out.Push(this.Build(g, items))
                if PanelBatcher.HasEnded(items)
                    finished.Push(key)
            }
            for key in finished
                this.groups.Delete(key)
        } finally {
            this.flushing := false
        }
        return out
    }

    static HasEnded(items) {
        for it in items {
            if (it["op"]["op"] = "session" && it["op"]["session"] = "ended")
                return true
        }
        return false
    }

    Build(g, items) {
        first := items[1]["seq"]
        last := items[items.Length]["seq"]
        gap := g["last"] != "" && first != g["last"] + 1
        prev := first - 1
        for it in items {
            gap := gap || it["seq"] != prev + 1
            prev := it["seq"]
        }
        if g["overflow"] {
            gap := true
            last := g["tail"]
            g["overflow"] := false
        }
        g["last"] := last
        data := Map("bot_id", g["bot_id"], "execution_id", g["execution_id"], "seq_from", first, "seq_to", last)
        merged := PanelBatcher.Merge(items)
        data["ops"] := merged["ops"]
        if (gap || merged["rows"] > PanelBatcher.MaxRows || StrLen(Jsn.Dump(data)) > PanelBatcher.MaxBytes) {
            data["ops"] := []
            data["resync"] := Jsn.Bool(true)
        }
        return data
    }

    ; ---------------------------------------------------------------- mescla

    static Merge(items) {
        st := { ops: [], ptr: Map(), tables: [], rows: 0 }
        for it in items {
            op := it["op"]
            switch op["op"] {
                case "status":
                    PanelBatcher.MergeLast(st, "status", op)
                case "set":
                    PanelBatcher.MergeSet(st, op)
                case "rows":
                    PanelBatcher.MergeRows(st, op)
                case "log":
                    PanelBatcher.MergeLog(st, op)
                case "clear":
                    PanelBatcher.MergeClear(st, op)
                case "result":
                    PanelBatcher.MergeLast(st, "result:" op["result"]["id"], op)
                default:
                    st.ops.Push(op)
            }
        }
        for t in st.tables
            t.op["rows"] := t.tbl.List()
        return Map("ops", st.ops, "rows", st.rows)
    }

    ; Operacao em que so a ultima vale: copia os campos para a que ja esta na lista.
    static MergeLast(st, key, op) {
        if st.ptr.Has(key) {
            cur := st.ptr[key]
            for k, v in op
                cur[k] := v
            return
        }
        copy := Map()
        for k, v in op
            copy[k] := v
        st.ptr[key] := copy
        st.ops.Push(copy)
    }

    static MergeSet(st, op) {
        if !st.ptr.Has("set") {
            cur := Map("op", "set", "values", Map())
            st.ptr["set"] := cur
            st.ops.Push(cur)
        }
        for k, v in op["values"]
            st.ptr["set"]["values"][k] := v
    }

    static MergeLog(st, op) {
        cur := st.ptr.Has("log") ? st.ptr["log"] : ""
        if (!IsObject(cur) || cur["entries"].Length >= PanelBatcher.MaxLogEntries) {
            cur := Map("op", "log", "entries", [])
            st.ptr["log"] := cur
            st.ops.Push(cur)
        }
        cur["entries"].Push(Map("ts", op.Get("ts", ""), "level", op["level"], "message", op["message"]))
    }

    static MergeRows(st, op) {
        key := "rows:" op["table"]
        if !st.ptr.Has(key) {
            cur := Map("op", "rows", "table", op["table"], "key", op["key"], "rows", [], "remove", [])
            tbl := PanelTable(op["table"], op["key"], 1000000, Map())
            st.ptr[key] := { op: cur, tbl: tbl, removed: Map() }
            st.tables.Push(st.ptr[key])
            st.ops.Push(cur)
        }
        s := st.ptr[key]
        for k in op["remove"] {
            s.tbl.Remove(k)
            if !s.removed.Has(k) {
                s.removed[k] := true
                s.op["remove"].Push(k)
            }
        }
        for row in op["rows"] {
            k := String(row[op["key"]])
            cur := s.tbl.rows.Has(k) ? s.tbl.rows[k] : Map()
            for c, v in row
                cur[c] := v
            s.tbl.Put(k, cur)
        }
        st.rows += op["rows"].Length + op["remove"].Length
    }

    ; "clear" separa o que veio antes do que veio depois: zera os ponteiros do alvo.
    static MergeClear(st, op) {
        target := op["target"]
        key := target = "log" ? "log" : "rows:" target
        if (target = "*")
            st.ptr := Map()
        else if st.ptr.Has(key)
            st.ptr.Delete(key)
        st.ops.Push(op)
    }
}
