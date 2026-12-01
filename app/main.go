// Servico de demonstracao cliente-servidor (no espirito do jwilder/whoami):
// mostra qual pod atendeu a requisicao, expoe /healthz, /readyz e /metrics (Prometheus).
package main

import (
	"context"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

var version = "dev" // preenchido no build: -ldflags "-X main.version=..."

// ---- metricas minimas no formato texto do Prometheus (sem dependencias externas)

type metricKey struct {
	path string
	code int
}

type metrics struct {
	mu       sync.Mutex
	requests map[metricKey]uint64
	durSum   float64
	durCount uint64
}

func newMetrics() *metrics { return &metrics{requests: map[metricKey]uint64{}} }

func (m *metrics) observe(path string, code int, d time.Duration) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.requests[metricKey{path, code}]++
	m.durSum += d.Seconds()
	m.durCount++
}

func (m *metrics) write(w http.ResponseWriter) {
	m.mu.Lock()
	defer m.mu.Unlock()
	w.Header().Set("Content-Type", "text/plain; version=0.0.4")
	fmt.Fprintln(w, "# HELP demo_http_requests_total Requisicoes HTTP atendidas.")
	fmt.Fprintln(w, "# TYPE demo_http_requests_total counter")
	keys := make([]metricKey, 0, len(m.requests))
	for k := range m.requests {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(i, j int) bool {
		if keys[i].path != keys[j].path {
			return keys[i].path < keys[j].path
		}
		return keys[i].code < keys[j].code
	})
	for _, k := range keys {
		fmt.Fprintf(w, "demo_http_requests_total{path=%q,code=\"%d\"} %d\n", k.path, k.code, m.requests[k])
	}
	fmt.Fprintln(w, "# HELP demo_http_request_duration_seconds Soma e contagem das duracoes.")
	fmt.Fprintln(w, "# TYPE demo_http_request_duration_seconds summary")
	fmt.Fprintf(w, "demo_http_request_duration_seconds_sum %g\n", m.durSum)
	fmt.Fprintf(w, "demo_http_request_duration_seconds_count %d\n", m.durCount)
	fmt.Fprintln(w, "# HELP demo_build_info Versao em execucao.")
	fmt.Fprintln(w, "# TYPE demo_build_info gauge")
	fmt.Fprintf(w, "demo_build_info{version=%q} 1\n", version)
}

type statusRecorder struct {
	http.ResponseWriter
	code int
}

func (r *statusRecorder) WriteHeader(c int) { r.code = c; r.ResponseWriter.WriteHeader(c) }

func (m *metrics) middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, code: http.StatusOK}
		next.ServeHTTP(rec, r)
		// cardinalidade controlada: so caminhos conhecidos entram como rotulo
		path := r.URL.Path
		if !strings.HasPrefix(path, "/status/") && path != "/" && path != "/healthz" && path != "/readyz" && path != "/metrics" && path != "/burn" {
			path = "other"
		}
		if strings.HasPrefix(path, "/status/") {
			path = "/status"
		}
		if path != "/metrics" { // nao conta as proprias coletas
			m.observe(path, rec.code, time.Since(start))
		}
	})
}

// ---- handlers

func clientIP(r *http.Request) string {
	if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
		return strings.TrimSpace(strings.Split(xff, ",")[0])
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

func newMux(m *metrics, debug bool) http.Handler {
	mux := http.NewServeMux()
	host, _ := os.Hostname()

	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) { fmt.Fprintln(w, "ok") })
	mux.HandleFunc("/readyz", func(w http.ResponseWriter, _ *http.Request) { fmt.Fprintln(w, "ready") })
	mux.HandleFunc("/metrics", func(w http.ResponseWriter, _ *http.Request) { m.write(w) })

	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		fmt.Fprintf(w, "Hostname: %s\n", host)
		fmt.Fprintf(w, "Pod: %s\n", os.Getenv("POD_NAME"))
		fmt.Fprintf(w, "Node: %s\n", os.Getenv("NODE_NAME"))
		fmt.Fprintf(w, "Version: %s\n", version)
		fmt.Fprintf(w, "ClientIP: %s\n", clientIP(r))
		fmt.Fprintf(w, "Host: %s\n", r.Host)
		fmt.Fprintf(w, "%s %s %s\n", r.Method, r.URL.RequestURI(), r.Proto)
		names := make([]string, 0, len(r.Header))
		for k := range r.Header {
			names = append(names, k)
		}
		sort.Strings(names)
		for _, k := range names {
			if k == "Authorization" || k == "Cookie" { // nunca ecoar credenciais
				continue
			}
			fmt.Fprintf(w, "%s: %s\n", k, strings.Join(r.Header[k], ","))
		}
	})

	if debug { // so para demonstracoes (alerta de erro e HPA); desligado por padrao
		mux.HandleFunc("/status/", func(w http.ResponseWriter, r *http.Request) {
			code, err := strconv.Atoi(strings.TrimPrefix(r.URL.Path, "/status/"))
			if err != nil || code < 200 || code > 599 {
				http.Error(w, "codigo invalido", http.StatusBadRequest)
				return
			}
			w.WriteHeader(code)
			fmt.Fprintf(w, "status %d\n", code)
		})
		mux.HandleFunc("/burn", func(w http.ResponseWriter, r *http.Request) {
			ms, _ := strconv.Atoi(r.URL.Query().Get("ms"))
			if ms <= 0 || ms > 200 {
				ms = 100
			}
			end := time.Now().Add(time.Duration(ms) * time.Millisecond)
			for x := 0; time.Now().Before(end); x++ {
				_ = x * x
			}
			fmt.Fprintf(w, "burned %dms\n", ms)
		})
	}
	return m.middleware(mux)
}

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}
	srv := &http.Server{
		Addr:              ":" + port,
		Handler:           newMux(newMetrics(), os.Getenv("ENABLE_DEBUG") == "true"),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()
	go func() {
		log.Info("servidor iniciado", "port", port, "version", version)
		if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Error("falha no servidor", "err", err)
			os.Exit(1)
		}
	}()

	<-ctx.Done()
	log.Info("encerrando com graca")
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	_ = srv.Shutdown(shutdownCtx)
}
