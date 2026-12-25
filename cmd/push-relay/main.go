// cspell:words apns

package main

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
	if err := run(context.Background(), logger); err != nil {
		logger.Error("push-relay exited", "error", err.Error())
		os.Exit(1)
	}
}

func run(ctx context.Context, logger *slog.Logger) error {
	keyPEM, err := loadAPNSKeyFromEnv()
	if err != nil {
		return err
	}
	apnsClient, err := NewAPNSClient(APNSConfig{
		KeyPEM:        keyPEM,
		KeyID:         os.Getenv("APNS_KEY_ID"),
		TeamID:        os.Getenv("APNS_TEAM_ID"),
		BundleID:      os.Getenv("APNS_BUNDLE_ID"),
		ProductionURL: os.Getenv("APNS_PRODUCTION_URL"),
		SandboxURL:    os.Getenv("APNS_SANDBOX_URL"),
	})
	if err != nil {
		return err
	}

	trustProxy, _ := strconv.ParseBool(strings.TrimSpace(os.Getenv("TRUST_PROXY_HEADERS")))
	srv := NewServer(ServerConfig{
		Sender:            apnsClient,
		Logger:            logger,
		TrustProxyHeaders: trustProxy,
	})

	port := strings.TrimSpace(os.Getenv("PORT"))
	if port == "" {
		port = "8080"
	}
	httpServer := &http.Server{
		Addr:              ":" + port,
		Handler:           srv.Handler(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	ctx, stop := signal.NotifyContext(ctx, syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	errCh := make(chan error, 1)
	go func() {
		logger.Info("push-relay listening", "addr", httpServer.Addr, "bundleId", apnsClient.bundleID)
		if err := httpServer.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			errCh <- err
		}
		close(errCh)
	}()

	select {
	case err := <-errCh:
		return err
	case <-ctx.Done():
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		return httpServer.Shutdown(shutdownCtx)
	}
}

func loadAPNSKeyFromEnv() ([]byte, error) {
	keyPath := strings.TrimSpace(os.Getenv("APNS_KEY_PATH"))
	keyB64 := strings.TrimSpace(os.Getenv("APNS_KEY_B64"))
	if keyPath != "" && keyB64 != "" {
		return nil, errors.New("set only one of APNS_KEY_PATH or APNS_KEY_B64")
	}
	if keyPath != "" {
		data, err := os.ReadFile(keyPath)
		if err != nil {
			return nil, fmt.Errorf("read APNS_KEY_PATH: %w", err)
		}
		return data, nil
	}
	if keyB64 != "" {
		data, err := base64.StdEncoding.DecodeString(keyB64)
		if err != nil {
			return nil, fmt.Errorf("decode APNS_KEY_B64: %w", err)
		}
		return data, nil
	}
	return nil, errors.New("set APNS_KEY_PATH or APNS_KEY_B64")
}
