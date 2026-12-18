package web

import (
	"bytes"
	"mime/multipart"
	"net/http"
	"net/textproto"
	"strings"
	"testing"
)

func TestJSONGrandeDemais413(t *testing.T) {
	x := newHarness(t)
	big := `{"x":"` + strings.Repeat("a", maxJSONBody+10) + `"}`
	rec := x.do("POST", "/api/chains", big, nil)
	if rec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestJSONLixoDepoisDoCorpo(t *testing.T) {
	x := newHarness(t)
	rec := x.do("POST", "/api/chains", `{"name":"a","steps":[]} {"b":1}`, nil)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestUploadGrandeDemais413(t *testing.T) {
	x := newHarness(t)
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	hdr := textproto.MIMEHeader{}
	hdr.Set("Content-Disposition", `form-data; name="file"; filename="grande.bin"`)
	p, _ := mw.CreatePart(hdr)
	p.Write(bytes.Repeat([]byte("a"), maxUploadBody+1))
	mw.Close()
	rec := x.do("POST", "/api/handoff/fake/upload", buf.String(), func(r *http.Request) {
		r.Header.Set("Content-Type", mw.FormDataContentType())
	})
	if rec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("status = %d body=%s", rec.Code, rec.Body)
	}
}

func TestUploadNomesPerigosos(t *testing.T) {
	x := newHarness(t)
	for _, n := range []string{"..", ".oculto", "a/b.txt", `a\b.txt`, "x y;rm.txt"} {
		if rec := upload(x, n); rec.Code != http.StatusBadRequest {
			t.Errorf("%q: status = %d", n, rec.Code)
		}
	}
}

func TestUploadSemMultipart(t *testing.T) {
	x := newHarness(t)
	rec := x.do("POST", "/api/handoff/fake/upload", "oi", nil)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestHandoffBotInvalido(t *testing.T) {
	x := newHarness(t)
	for _, id := range []string{"nao-existe", "%2e%2e", "a%2fb"} {
		rec := x.do("GET", "/api/handoff/"+id, "", nil)
		if rec.Code < 400 {
			t.Errorf("%q: status = %d", id, rec.Code)
		}
	}
}

func TestMoveTraversalRecusado(t *testing.T) {
	x := newHarness(t)
	rec := x.do("POST", "/api/handoff/fake/move", `{"from":"inbox","to":"..","name":"a.txt"}`, nil)
	if rec.Code < 400 {
		t.Fatalf("status = %d", rec.Code)
	}
	rec = x.do("POST", "/api/handoff/fake/move", `{"from":"inbox","to":"outbox","name":"../a.txt"}`, nil)
	if rec.Code < 400 {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestLimitInvalido(t *testing.T) {
	x := newHarness(t)
	for _, p := range []string{"/api/logs?limit=abc", "/api/executions?limit=-1", "/api/chain-runs?limit=x"} {
		if rec := x.do("GET", p, "", nil); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status = %d", p, rec.Code)
		}
	}
}
