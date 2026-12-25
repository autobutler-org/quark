// cspell:words apns healthz

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"golang.org/x/time/rate"
)

type fakeSender struct {
	err     error
	calls   int
	token   string
	sandbox bool
}

func (f *fakeSender) SendWake(_ context.Context, token string, sandbox bool) error {
	f.calls++
	f.token = token
	f.sandbox = sandbox
	return f.err
}

func TestServerHealthz(t *testing.T) {
	srv := NewServer(ServerConfig{Sender: &fakeSender{}})
	req := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}
	if !strings.Contains(rec.Body.String(), `"status":"ok"`) {
		t.Errorf("body = %q", rec.Body.String())
	}
}

func TestServerWakeSuccessAndNormalization(t *testing.T) {
	sender := &fakeSender{}
	srv := NewServer(ServerConfig{Sender: sender})

	rawToken := strings.Repeat("AB", 32)
	body := `{"token":"` + rawToken + `","sandbox":true}`
	req := httptest.NewRequest(http.MethodPost, "/v1/wake", strings.NewReader(body))
	req.RemoteAddr = "192.0.2.10:12345"
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200, body=%s", rec.Code, rec.Body.String())
	}
	if sender.calls != 1 {
		t.Fatalf("calls = %d, want 1", sender.calls)
	}
	if sender.token != strings.ToLower(rawToken) {
		t.Errorf("token = %q, want lowercase", sender.token)
	}
	if !sender.sandbox {
		t.Error("expected sandbox=true")
	}
}

func TestServerRejectsUnknownFieldsAndBadTokens(t *testing.T) {
	sender := &fakeSender{}
	srv := NewServer(ServerConfig{Sender: sender})

	validToken := strings.Repeat("01", 32)
	cases := []struct {
		name   string
		body   string
		status int
	}{
		{
			name:   "rejects message payload field",
			body:   `{"token":"` + validToken + `","message":"secret"}`,
			status: http.StatusBadRequest,
		},
		{
			name:   "rejects channel field",
			body:   `{"token":"` + validToken + `","channel":"general"}`,
			status: http.StatusBadRequest,
		},
		{
			name:   "rejects userId field",
			body:   `{"token":"` + validToken + `","userId":42}`,
			status: http.StatusBadRequest,
		},
		{
			name:   "rejects non-hex token",
			body:   `{"token":"` + strings.Repeat("zz", 32) + `"}`,
			status: http.StatusBadRequest,
		},
		{
			name:   "rejects short token",
			body:   `{"token":"deadbeef"}`,
			status: http.StatusBadRequest,
		},
		{
			name:   "rejects trailing json",
			body:   `{"token":"` + validToken + `"}{"token":"` + validToken + `"}`,
			status: http.StatusBadRequest,
		},
		{
			name:   "rejects oversized body",
			body:   `{"token":"` + strings.Repeat("a", 2048) + `"}`,
			status: http.StatusRequestEntityTooLarge,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodPost, "/v1/wake", bytes.NewBufferString(tc.body))
			req.RemoteAddr = "192.0.2.11:12345"
			rec := httptest.NewRecorder()
			srv.Handler().ServeHTTP(rec, req)
			if rec.Code != tc.status {
				t.Fatalf("status = %d, want %d, body=%s", rec.Code, tc.status, rec.Body.String())
			}
		})
	}
	if sender.calls != 0 {
		t.Errorf("sender.calls = %d, want 0", sender.calls)
	}
}

func TestServerMapsSenderErrorsAndRateLimits(t *testing.T) {
	validToken := strings.Repeat("12", 32)
	body, _ := json.Marshal(map[string]any{"token": validToken})

	t.Run("unregistered token returns 410", func(t *testing.T) {
		srv := NewServer(ServerConfig{Sender: &fakeSender{err: ErrTokenUnregistered}})
		req := httptest.NewRequest(http.MethodPost, "/v1/wake", bytes.NewReader(body))
		rec := httptest.NewRecorder()
		srv.Handler().ServeHTTP(rec, req)
		if rec.Code != http.StatusGone {
			t.Fatalf("status = %d, want 410", rec.Code)
		}
	})

	t.Run("upstream error returns 502 without leaking token", func(t *testing.T) {
		srv := NewServer(ServerConfig{Sender: &fakeSender{err: errors.New("boom")}})
		req := httptest.NewRequest(http.MethodPost, "/v1/wake", bytes.NewReader(body))
		rec := httptest.NewRecorder()
		srv.Handler().ServeHTTP(rec, req)
		if rec.Code != http.StatusBadGateway {
			t.Fatalf("status = %d, want 502", rec.Code)
		}
		if strings.Contains(rec.Body.String(), validToken) {
			t.Error("response leaked device token")
		}
	})

	t.Run("per-token rate limit returns 429", func(t *testing.T) {
		srv := NewServer(ServerConfig{
			Sender:     &fakeSender{},
			TokenRate:  rate.Limit(0.001),
			TokenBurst: 1,
		})
		for i := range 2 {
			req := httptest.NewRequest(http.MethodPost, "/v1/wake", bytes.NewReader(body))
			req.RemoteAddr = "192.0.2.20:1000"
			rec := httptest.NewRecorder()
			srv.Handler().ServeHTTP(rec, req)
			want := http.StatusOK
			if i == 1 {
				want = http.StatusTooManyRequests
			}
			if rec.Code != want {
				t.Fatalf("attempt %d: status = %d, want %d", i, rec.Code, want)
			}
		}
	})
}
