package web

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestApiExigeAutenticacao(t *testing.T) {
	x := newHarness(t)
	noAuth := func(r *http.Request) { r.Header.Del("Authorization") }
	rec := x.do("GET", "/api/system", "", noAuth)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("sem credencial = %d", rec.Code)
	}
	if !strings.Contains(rec.Header().Get("Content-Type"), "application/json") || !strings.Contains(rec.Body.String(), `"error"`) {
		t.Fatalf("401 deveria ser JSON: %q", rec.Body)
	}
	for name, mut := range map[string]func(*http.Request){
		"bearer errado":   func(r *http.Request) { r.Header.Set("Authorization", "Bearer outro") },
		"esquema errado":  func(r *http.Request) { r.Header.Set("Authorization", "Basic "+testToken) },
		"cookie errado":   func(r *http.Request) { noAuth(r); r.AddCookie(&http.Cookie{Name: sessionCookie, Value: "x"}) },
		"bearer vazio":    func(r *http.Request) { r.Header.Set("Authorization", "Bearer ") },
		"token na query":  func(r *http.Request) { noAuth(r); r.URL.RawQuery = "t=" + testToken },
		"token como path": func(r *http.Request) { noAuth(r); r.Header.Set("X-Token", testToken) },
	} {
		if rec := x.do("GET", "/api/system", "", mut); rec.Code != http.StatusUnauthorized {
			t.Errorf("%s = %d", name, rec.Code)
		}
	}
	if rec := x.do("GET", "/api/system", "", nil); rec.Code != http.StatusOK {
		t.Fatalf("bearer válido = %d", rec.Code)
	}
	login := x.do("GET", "/login?t="+testToken, "", func(r *http.Request) { r.Header.Del("Authorization") })
	var sid string
	for _, k := range login.Result().Cookies() {
		if k.Name == sessionCookie {
			sid = k.Value
		}
	}
	cookie := func(r *http.Request) { noAuth(r); r.AddCookie(&http.Cookie{Name: sessionCookie, Value: sid}) }
	if rec := x.do("GET", "/api/system", "", cookie); rec.Code != http.StatusOK {
		t.Fatalf("cookie válido = %d", rec.Code)
	}
	oldStyle := func(r *http.Request) { noAuth(r); r.AddCookie(&http.Cookie{Name: sessionCookie, Value: testToken}) }
	if rec := x.do("GET", "/api/system", "", oldStyle); rec.Code != http.StatusUnauthorized {
		t.Fatalf("o token não pode valer como cookie = %d", rec.Code)
	}
}

func TestApiDesconhecidaTambemExigeAutenticacao(t *testing.T) {
	x := newHarness(t)
	rec := x.do("GET", "/api/nao-existe", "", func(r *http.Request) { r.Header.Del("Authorization") })
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestPostComBearerAindaExigeXOrch(t *testing.T) {
	x := newHarness(t)
	rec := x.do("POST", "/api/bots/refresh", "", func(r *http.Request) { r.Header.Del("X-Orch") })
	if rec.Code != http.StatusForbidden {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestEstaticosSaoPublicos(t *testing.T) {
	x := newHarness(t)
	rec := x.do("GET", "/", "", func(r *http.Request) { r.Header.Del("Authorization") })
	if rec.Code != http.StatusOK {
		t.Fatalf("index sem credencial = %d", rec.Code)
	}
}

func TestLoginDefineCookieERedireciona(t *testing.T) {
	x := newHarness(t)
	rec := x.do("GET", "/login?t="+testToken, "", func(r *http.Request) { r.Header.Del("Authorization") })
	if rec.Code != http.StatusSeeOther || rec.Header().Get("Location") != "/" {
		t.Fatalf("login = %d -> %q", rec.Code, rec.Header().Get("Location"))
	}
	var c *http.Cookie
	for _, k := range rec.Result().Cookies() {
		if k.Name == sessionCookie {
			c = k
		}
	}
	if c == nil || c.Value == testToken || len(c.Value) < 32 || !c.HttpOnly || c.SameSite != http.SameSiteStrictMode || c.Path != "/" {
		t.Fatalf("cookie inesperado: %+v", c)
	}
	if rec.Header().Get("Cache-Control") != "no-store" {
		t.Error("login não deve ser cacheado")
	}
}

func TestLoginRecusaTokenInvalido(t *testing.T) {
	x := newHarness(t)
	for _, q := range []string{"", "?t=", "?t=errado", "?t=" + testToken + "x", "?x=" + testToken} {
		rec := x.do("GET", "/login"+q, "", func(r *http.Request) { r.Header.Del("Authorization") })
		if rec.Code != http.StatusUnauthorized || len(rec.Result().Cookies()) != 0 {
			t.Errorf("%q: status=%d cookies=%d", q, rec.Code, len(rec.Result().Cookies()))
		}
	}
}

func TestSemTokenConfiguradoNadaPassa(t *testing.T) {
	x := newHarness(t)
	srv := New(Deps{Config: x.cfg, Version: "t"}) // Token vazio: falha fechada
	for _, hdr := range []string{"Bearer ", "Bearer"} {
		req := newReq("GET", "/api/system", x.port)
		req.Header.Set("Authorization", hdr)
		rec := serve(srv, req)
		if rec.Code != http.StatusUnauthorized {
			t.Errorf("%q = %d", hdr, rec.Code)
		}
	}
}

func newReq(method, path string, port int) *http.Request {
	req := httptest.NewRequest(method, path, nil)
	req.Host = "127.0.0.1:" + itoa(port)
	return req
}

func serve(h http.Handler, req *http.Request) *httptest.ResponseRecorder {
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func TestLoginGeraSessoesDistintas(t *testing.T) {
	x := newHarness(t)
	get := func() string {
		rec := x.do("GET", "/login?t="+testToken, "", func(r *http.Request) { r.Header.Del("Authorization") })
		for _, k := range rec.Result().Cookies() {
			if k.Name == sessionCookie {
				return k.Value
			}
		}
		return ""
	}
	a, b := get(), get()
	if a == "" || a == b {
		t.Fatalf("cada login deveria gerar um id novo: %q %q", a, b)
	}
}
