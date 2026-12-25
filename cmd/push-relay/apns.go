// cspell:words apns p8 kid iat iss

// Command push-relay is Quark's stateless, zero-knowledge APNs wake-ping relay.
// It holds no database, no accounts, and no Quark hostnames, and forwards only
// static mutable-content wake notifications to Apple Push Notification service.
package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
)

const (
	// DefaultAPNSProductionURL is Apple's production HTTP/2 APNs endpoint.
	DefaultAPNSProductionURL = "https://api.push.apple.com"
	// DefaultAPNSSandboxURL is Apple's sandbox HTTP/2 APNs endpoint.
	DefaultAPNSSandboxURL = "https://api.sandbox.push.apple.com"
	// DefaultAPNSBundleID is Quark's iOS bundle identifier.
	DefaultAPNSBundleID = "org.autobutler.quark"

	// jwtRefreshInterval refreshes the APNs provider JWT before Apple's 60-minute limit.
	jwtRefreshInterval = 45 * time.Minute

	// staticWakePayload is identical for every wake so neither the relay nor
	// Apple learns any channel, sender, count, or message content. The on-device
	// NotificationServiceExtension wakes on mutable-content: 1 and fetches
	// display metadata directly from the user's Quark.
	staticWakePayload = `{"aps":{"alert":{"title":"Quark","body":"New activity"},"mutable-content":1,"sound":"default"}}`
)

var (
	// ErrTokenUnregistered reports that APNs rejected the device token as
	// invalid, expired, or no longer registered for this bundle ID.
	ErrTokenUnregistered = errors.New("apns device token unregistered")
	// ErrRateLimited reports that the relay or APNs rate-limited the request.
	ErrRateLimited = errors.New("push wake rate limited")
)

// APNSError describes an unexpected non-200 response from APNs without ever
// including a device token.
type APNSError struct {
	StatusCode int
	Reason     string
}

func (e *APNSError) Error() string {
	if e.Reason != "" {
		return fmt.Sprintf("apns returned %d (%s)", e.StatusCode, e.Reason)
	}
	return fmt.Sprintf("apns returned %d", e.StatusCode)
}

// APNSConfig configures an APNSClient.
type APNSConfig struct {
	KeyPEM        []byte
	KeyID         string
	TeamID        string
	BundleID      string
	ProductionURL string
	SandboxURL    string
	HTTPClient    *http.Client
	Now           func() time.Time
}

// APNSClient sends static wake-ping notifications to APNs over HTTP/2 using
// ES256 provider token authentication.
type APNSClient struct {
	key           *ecdsa.PrivateKey
	keyID         string
	teamID        string
	bundleID      string
	productionURL string
	sandboxURL    string
	httpClient    *http.Client
	now           func() time.Time

	mu        sync.Mutex
	cachedJWT string
	issuedAt  time.Time
}

// NewAPNSClient validates cfg and returns an APNSClient ready to send wakes.
func NewAPNSClient(cfg APNSConfig) (*APNSClient, error) {
	if len(cfg.KeyPEM) == 0 {
		return nil, errors.New("apns signing key is required")
	}
	if strings.TrimSpace(cfg.KeyID) == "" {
		return nil, errors.New("apns key id is required")
	}
	if strings.TrimSpace(cfg.TeamID) == "" {
		return nil, errors.New("apns team id is required")
	}
	key, err := parseECPrivateKey(cfg.KeyPEM)
	if err != nil {
		return nil, err
	}
	bundleID := strings.TrimSpace(cfg.BundleID)
	if bundleID == "" {
		bundleID = DefaultAPNSBundleID
	}
	prodURL := strings.TrimRight(strings.TrimSpace(cfg.ProductionURL), "/")
	if prodURL == "" {
		prodURL = DefaultAPNSProductionURL
	}
	sandboxURL := strings.TrimRight(strings.TrimSpace(cfg.SandboxURL), "/")
	if sandboxURL == "" {
		sandboxURL = DefaultAPNSSandboxURL
	}
	httpClient := cfg.HTTPClient
	if httpClient == nil {
		transport := http.DefaultTransport.(*http.Transport).Clone()
		transport.ForceAttemptHTTP2 = true
		httpClient = &http.Client{
			Transport: transport,
			Timeout:   10 * time.Second,
		}
	}
	now := cfg.Now
	if now == nil {
		now = time.Now
	}
	return &APNSClient{
		key:           key,
		keyID:         strings.TrimSpace(cfg.KeyID),
		teamID:        strings.TrimSpace(cfg.TeamID),
		bundleID:      bundleID,
		productionURL: prodURL,
		sandboxURL:    sandboxURL,
		httpClient:    httpClient,
		now:           now,
	}, nil
}

// SendWake delivers a static mutable-content wake notification to token.
func (c *APNSClient) SendWake(ctx context.Context, token string, sandbox bool) error {
	jwt, err := c.providerToken()
	if err != nil {
		return fmt.Errorf("sign apns token: %w", err)
	}
	baseURL := c.productionURL
	if sandbox {
		baseURL = c.sandboxURL
	}
	req, err := http.NewRequestWithContext(
		ctx,
		http.MethodPost,
		baseURL+"/3/device/"+token,
		bytes.NewBufferString(staticWakePayload),
	)
	if err != nil {
		return errors.New("build apns request")
	}
	req.Header.Set("Authorization", "bearer "+jwt)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("apns-topic", c.bundleID)
	req.Header.Set("apns-push-type", "alert")
	req.Header.Set("apns-priority", "10")
	req.Header.Set("apns-collapse-id", "quark-wake")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return errors.New("apns upstream request failed")
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusOK {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil
	}

	var apnsBody struct {
		Reason string `json:"reason"`
	}
	bodyBytes, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	_ = json.Unmarshal(bodyBytes, &apnsBody)

	switch resp.StatusCode {
	case http.StatusGone:
		return ErrTokenUnregistered
	case http.StatusBadRequest:
		if apnsBody.Reason == "BadDeviceToken" ||
			apnsBody.Reason == "Unregistered" ||
			apnsBody.Reason == "DeviceTokenNotForTopic" {
			return ErrTokenUnregistered
		}
	case http.StatusTooManyRequests:
		return ErrRateLimited
	}
	return &APNSError{StatusCode: resp.StatusCode, Reason: apnsBody.Reason}
}

func (c *APNSClient) providerToken() (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	now := c.now().UTC()
	if c.cachedJWT != "" && now.Sub(c.issuedAt) < jwtRefreshInterval {
		return c.cachedJWT, nil
	}
	token, err := signProviderToken(c.key, c.keyID, c.teamID, now)
	if err != nil {
		return "", err
	}
	c.cachedJWT = token
	c.issuedAt = now
	return token, nil
}

func signProviderToken(key *ecdsa.PrivateKey, keyID, teamID string, now time.Time) (string, error) {
	headerBytes, err := json.Marshal(struct {
		Alg string `json:"alg"`
		Kid string `json:"kid"`
	}{Alg: "ES256", Kid: keyID})
	if err != nil {
		return "", err
	}
	claimsBytes, err := json.Marshal(struct {
		Iss string `json:"iss"`
		Iat int64  `json:"iat"`
	}{Iss: teamID, Iat: now.Unix()})
	if err != nil {
		return "", err
	}

	enc := base64.RawURLEncoding
	signingInput := enc.EncodeToString(headerBytes) + "." + enc.EncodeToString(claimsBytes)
	digest := sha256.Sum256([]byte(signingInput))
	r, s, err := ecdsa.Sign(rand.Reader, key, digest[:])
	if err != nil {
		return "", err
	}

	// JWS ES256 requires fixed-width 64-byte raw (R || S) in big-endian form.
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])
	return signingInput + "." + enc.EncodeToString(sig), nil
}

func parseECPrivateKey(pemBytes []byte) (*ecdsa.PrivateKey, error) {
	block, _ := pem.Decode(pemBytes)
	if block == nil {
		return nil, errors.New("invalid apns pem key")
	}
	if parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes); err == nil {
		ecKey, ok := parsed.(*ecdsa.PrivateKey)
		if !ok {
			return nil, errors.New("apns pkcs8 key is not ecdsa")
		}
		if ecKey.Curve != elliptic.P256() {
			return nil, errors.New("apns key must use P-256 curve")
		}
		return ecKey, nil
	}
	ecKey, err := x509.ParseECPrivateKey(block.Bytes)
	if err != nil {
		return nil, errors.New("parse apns ecdsa private key")
	}
	if ecKey.Curve != elliptic.P256() {
		return nil, errors.New("apns key must use P-256 curve")
	}
	return ecKey, nil
}
