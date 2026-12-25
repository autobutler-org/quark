// cspell:words apns healthz

package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"

	"golang.org/x/time/rate"
)

const (
	maxWakeBodyBytes = 1024
	minTokenHexLen   = 64
	maxTokenHexLen   = 256

	defaultIPRatePerSec    = 20
	defaultIPBurst         = 60
	defaultTokenRatePerSec = 1
	defaultTokenBurst      = 6
	maxRateLimiterEntries  = 16384
	rateLimiterEntryTTL    = 15 * time.Minute
)

// Sender delivers an empty wake ping to an APNs device token.
type Sender interface {
	SendWake(ctx context.Context, token string, sandbox bool) error
}

// ServerConfig configures the HTTP wake-ping relay server.
type ServerConfig struct {
	Sender            Sender
	Logger            *slog.Logger
	TrustProxyHeaders bool
	IPRate            rate.Limit
	IPBurst           int
	TokenRate         rate.Limit
	TokenBurst        int
	Now               func() time.Time
}

// Server serves GET /healthz and POST /v1/wake without storing or logging any
// device tokens, user identities, hostnames, or notification content.
type Server struct {
	sender            Sender
	logger            *slog.Logger
	trustProxyHeaders bool
	ipLimiter         *keyedLimiter
	tokenLimiter      *keyedLimiter
}

// NewServer constructs a wake-ping HTTP handler.
func NewServer(cfg ServerConfig) *Server {
	logger := cfg.Logger
	if logger == nil {
		logger = slog.Default()
	}
	ipRate := cfg.IPRate
	if ipRate <= 0 {
		ipRate = defaultIPRatePerSec
	}
	ipBurst := cfg.IPBurst
	if ipBurst <= 0 {
		ipBurst = defaultIPBurst
	}
	tokenRate := cfg.TokenRate
	if tokenRate <= 0 {
		tokenRate = defaultTokenRatePerSec
	}
	tokenBurst := cfg.TokenBurst
	if tokenBurst <= 0 {
		tokenBurst = defaultTokenBurst
	}
	now := cfg.Now
	if now == nil {
		now = time.Now
	}
	return &Server{
		sender:            cfg.Sender,
		logger:            logger,
		trustProxyHeaders: cfg.TrustProxyHeaders,
		ipLimiter:         newKeyedLimiter(ipRate, ipBurst, now),
		tokenLimiter:      newKeyedLimiter(tokenRate, tokenBurst, now),
	}
}

// Handler returns the http.Handler serving /healthz and /v1/wake.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", s.handleHealth)
	mux.HandleFunc("/v1/wake", s.handleWake)
	return mux
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

type wakeRequest struct {
	Token   string `json:"token"`
	Sandbox bool   `json:"sandbox"`
}

func (s *Server) handleWake(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
		return
	}
	if !s.ipLimiter.allow(hashKey(s.clientIP(r))) {
		writeJSON(w, http.StatusTooManyRequests, map[string]string{"error": "rate limited"})
		return
	}

	r.Body = http.MaxBytesReader(w, r.Body, maxWakeBodyBytes)
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()

	var req wakeRequest
	if err := dec.Decode(&req); err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			writeJSON(w, http.StatusRequestEntityTooLarge, map[string]string{"error": "request body too large"})
			return
		}
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid wake request"})
		return
	}
	if err := dec.Decode(&struct{}{}); err != io.EOF {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid wake request"})
		return
	}

	token, ok := normalizeHexToken(req.Token)
	if !ok {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid device token"})
		return
	}
	if !s.tokenLimiter.allow(hashKey(token)) {
		writeJSON(w, http.StatusTooManyRequests, map[string]string{"error": "rate limited"})
		return
	}
	if s.sender == nil {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "push sender unavailable"})
		return
	}

	if err := s.sender.SendWake(r.Context(), token, req.Sandbox); err != nil {
		switch {
		case errors.Is(err, ErrTokenUnregistered):
			writeJSON(w, http.StatusGone, map[string]string{"error": "token unregistered"})
		case errors.Is(err, ErrRateLimited):
			writeJSON(w, http.StatusTooManyRequests, map[string]string{"error": "rate limited"})
		default:
			var apnsErr *APNSError
			if errors.As(err, &apnsErr) {
				s.logger.Warn("apns wake delivery failed", "status", apnsErr.StatusCode, "reason", apnsErr.Reason)
			} else {
				s.logger.Warn("apns wake delivery failed", "reason", "upstream_error")
			}
			writeJSON(w, http.StatusBadGateway, map[string]string{"error": "upstream delivery failed"})
		}
		return
	}

	writeJSON(w, http.StatusOK, map[string]string{"status": "sent"})
}

func (s *Server) clientIP(r *http.Request) string {
	if s.trustProxyHeaders {
		if xff := strings.TrimSpace(r.Header.Get("X-Forwarded-For")); xff != "" {
			if first, _, _ := strings.Cut(xff, ","); strings.TrimSpace(first) != "" {
				return strings.TrimSpace(first)
			}
		}
		if realIP := strings.TrimSpace(r.Header.Get("X-Real-IP")); realIP != "" {
			return realIP
		}
	}
	host, _, err := net.SplitHostPort(strings.TrimSpace(r.RemoteAddr))
	if err == nil && host != "" {
		return host
	}
	return strings.TrimSpace(r.RemoteAddr)
}

func normalizeHexToken(raw string) (string, bool) {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) < minTokenHexLen || len(trimmed) > maxTokenHexLen || len(trimmed)%2 != 0 {
		return "", false
	}
	if _, err := hex.DecodeString(trimmed); err != nil {
		return "", false
	}
	return strings.ToLower(trimmed), true
}

func hashKey(v string) [32]byte {
	return sha256.Sum256([]byte(v))
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

type limiterEntry struct {
	limiter  *rate.Limiter
	lastSeen time.Time
}

type keyedLimiter struct {
	mu      sync.Mutex
	limit   rate.Limit
	burst   int
	now     func() time.Time
	entries map[[32]byte]*limiterEntry
}

func newKeyedLimiter(limit rate.Limit, burst int, now func() time.Time) *keyedLimiter {
	return &keyedLimiter{
		limit:   limit,
		burst:   burst,
		now:     now,
		entries: make(map[[32]byte]*limiterEntry),
	}
}

func (k *keyedLimiter) allow(key [32]byte) bool {
	now := k.now()
	k.mu.Lock()
	defer k.mu.Unlock()

	if len(k.entries) >= maxRateLimiterEntries {
		for existingKey, entry := range k.entries {
			if now.Sub(entry.lastSeen) > rateLimiterEntryTTL {
				delete(k.entries, existingKey)
			}
		}
		if len(k.entries) >= maxRateLimiterEntries {
			clear(k.entries)
		}
	}
	entry, ok := k.entries[key]
	if !ok {
		entry = &limiterEntry{limiter: rate.NewLimiter(k.limit, k.burst)}
		k.entries[key] = entry
	}
	entry.lastSeen = now
	return entry.limiter.AllowN(now, 1)
}
