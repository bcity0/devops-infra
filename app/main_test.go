package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func get(t *testing.T, h http.Handler, path string, hdr map[string]string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(http.MethodGet, path, nil)
	for k, v := range hdr {
		req.Header.Set(k, v)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func TestRootShowsPodAndHidesCredentials(t *testing.T) {
	t.Setenv("POD_NAME", "demo-abc")
	h := newMux(newMetrics(), false)
	rec := get(t, h, "/", map[string]string{"Authorization": "Bearer segredo", "X-Forwarded-For": "203.0.113.9, 10.0.0.1"})
	body := rec.Body.String()
	if rec.Code != 200 || !strings.Contains(body, "Pod: demo-abc") {
		t.Fatalf("resposta inesperada: %d %q", rec.Code, body)
	}
	if !strings.Contains(body, "ClientIP: 203.0.113.9") {
		t.Errorf("IP do cliente errado: %q", body)
	}
	if strings.Contains(body, "segredo") {
		t.Errorf("vazou credencial: %q", body)
	}
}

func TestHealth(t *testing.T) {
	h := newMux(newMetrics(), false)
	for _, p := range []string{"/healthz", "/readyz"} {
		if rec := get(t, h, p, nil); rec.Code != 200 {
			t.Errorf("%s: %d", p, rec.Code)
		}
	}
}

func TestDebugEndpointsOffByDefault(t *testing.T) {
	if rec := get(t, newMux(newMetrics(), false), "/status/500", nil); rec.Code != 404 {
		t.Errorf("/status deveria estar desligado, veio %d", rec.Code)
	}
	if rec := get(t, newMux(newMetrics(), true), "/status/503", nil); rec.Code != 503 {
		t.Errorf("/status/503 com debug ligado: %d", rec.Code)
	}
}

func TestMetricsCountRequests(t *testing.T) {
	h := newMux(newMetrics(), true)
	get(t, h, "/", nil)
	get(t, h, "/status/500", nil)
	get(t, h, "/nao-existe", nil)
	body := get(t, h, "/metrics", nil).Body.String()
	for _, want := range []string{
		`demo_http_requests_total{path="/",code="200"} 1`,
		`demo_http_requests_total{path="/status",code="500"} 1`,
		`demo_http_requests_total{path="other",code="404"} 1`,
		`demo_build_info{version="dev"} 1`,
	} {
		if !strings.Contains(body, want) {
			t.Errorf("faltou %q em:\n%s", want, body)
		}
	}
}
