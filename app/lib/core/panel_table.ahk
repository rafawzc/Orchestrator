#Requires AutoHotkey v2.0
; Uma tabela do painel: upsert e remocao por chave, ordem de insercao.
class PanelTable {
    __New(id, key, maxRows, cols) {
        this.id := id
        this.key := key
        this.max := maxRows
        this.cols := cols       ; Map id -> true (vazio = sem restricao)
        this.truncated := false
        this.Clear()
    }

    Count => this.rows.Count

    Clear() {
        this.rows := Map()
        this.order := []
        this.idx := Map()
    }

    Put(k, row) {
        if !this.rows.Has(k) {
            this.order.Push(k)
            this.idx[k] := this.order.Length
        }
        this.rows[k] := row
    }

    ; Remove e devolve a linha (ou "").
    Remove(k) {
        if !this.rows.Has(k)
            return ""
        row := this.rows[k]
        this.rows.Delete(k)
        this.idx.Delete(k)
        if (this.order.Length > 2 * this.rows.Count + 64)
            this.Compact()
        return row
    }

    Compact() {
        keep := []
        for i, k in this.order {
            if (this.idx.Has(k) && this.idx[k] = i)
                keep.Push(k)
        }
        this.order := keep
        this.idx := Map()
        for i, k in keep
            this.idx[k] := i
    }

    List() {
        out := []
        for i, k in this.order {
            if (this.idx.Has(k) && this.idx[k] = i)
                out.Push(this.rows[k])
        }
        return out
    }
}
