// cspell:words apns kid iat iss

package main

import (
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
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func generateTestAPNSKey(t *testing.T) (*ecdsa.PrivateKey, []byte) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatalf("generate P-256 key: %v", err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatalf("marshal pkcs8: %v", err)
	}
	pemBytes := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})
	return key, pemBytes
}

func TestAPNSClientSendWakeAndJWTSignature(t *testing.T) {
	key, pemBytes := generateTestAPNSKey(t)

	var (
		gotProto      string
		gotPath       string
		gotAuth       string
		gotTopic      string
		gotPushType   string
		gotPriority   string
		gotCollapseID string
		gotBody       string
	)
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotProto = r.Proto
		gotPath = r.URL.Path
		gotAuth = r.Header.Get("Authorization")
		gotTopic = r.Header.Get("apns-topic")
		gotPushType = r.Header.Get("apns-push-type")
		gotPriority = r.Header.Get("apns-priority")
		gotCollapseID = r.Header.Get("apns-collapse-id")
		b, _ := io.ReadAll(r.Body)
		gotBody = string(b)
		w.WriteHeader(http.StatusOK)
	}))
	srv.EnableHTTP2 = true
	srv.StartTLS()
	defer srv.Close()

	now := time.Unix(1750000000, 0).UTC()
	client, err := NewAPNSClient(APNSConfig{
		KeyPEM:        pemBytes,
		KeyID:         "KEY1234567",
		TeamID:        "TEAM123456",
		BundleID:      "org.autobutler.quark",
		ProductionURL: srv.URL,
		SandboxURL:    srv.URL,
		HTTPClient:    srv.Client(),
		Now:           func() time.Time { return now },
	})
	if err != nil {
		t.Fatalf("NewAPNSClient: %v", err)
	}

	token := strings.Repeat("ab", 32)
	if err := client.SendWake(context.Background(), token, false); err != nil {
		t.Fatalf("SendWake: %v", err)
	}

	if gotProto != "HTTP/2.0" {
		t.Errorf("protocol = %q, want HTTP/2.0", gotProto)
	}
	if gotPath != "/3/device/"+token {
		t.Errorf("path = %q, want %q", gotPath, "/3/device/"+token)
	}
	if gotTopic != "org.autobutler.quark" {
		t.Errorf("apns-topic = %q", gotTopic)
	}
	if gotPushType != "alert" || gotPriority != "10" || gotCollapseID != "quark-wake" {
		t.Errorf("unexpected apns headers: push-type=%q priority=%q collapse=%q", gotPushType, gotPriority, gotCollapseID)
	}
	if gotBody != staticWakePayload {
		t.Errorf("payload = %q, want static payload %q", gotBody, staticWakePayload)
	}

	jwtToken, ok := strings.CutPrefix(gotAuth, "bearer ")
	if !ok {
		t.Fatalf("Authorization = %q, want bearer prefix", gotAuth)
	}
	parts := strings.Split(jwtToken, ".")
	if len(parts) != 3 {
		t.Fatalf("jwt parts = %d, want 3", len(parts))
	}
	hdrJSON, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		t.Fatalf("decode header: %v", err)
	}
	var hdr struct {
		Alg string `json:"alg"`
		Kid string `json:"kid"`
	}
	if err := json.Unmarshal(hdrJSON, &hdr); err != nil {
		t.Fatalf("unmarshal header: %v", err)
	}
	if hdr.Alg != "ES256" || hdr.Kid != "KEY1234567" {
		t.Errorf("header = %+v", hdr)
	}
	claimsJSON, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		t.Fatalf("decode claims: %v", err)
	}
	var claims struct {
		Iss string `json:"iss"`
		Iat int64  `json:"iat"`
	}
	if err := json.Unmarshal(claimsJSON, &claims); err != nil {
		t.Fatalf("unmarshal claims: %v", err)
	}
	if claims.Iss != "TEAM123456" || claims.Iat != now.Unix() {
		t.Errorf("claims = %+v", claims)
	}
	sig, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		t.Fatalf("decode sig: %v", err)
	}
	if len(sig) != 64 {
		t.Fatalf("sig len = %d, want 64", len(sig))
	}
	rInt := new(big.Int).SetBytes(sig[:32])
	sInt := new(big.Int).SetBytes(sig[32:])
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if !ecdsa.Verify(&key.PublicKey, digest[:], rInt, sInt) {
		t.Fatal("ES256 JWT signature failed verification")
	}
}

func TestAPNSClientTokenCachingAndRotation(t *testing.T) {
	_, pemBytes := generateTestAPNSKey(t)
	now := time.Unix(1750000000, 0).UTC()
	client, err := NewAPNSClient(APNSConfig{
		KeyPEM: pemBytes,
		KeyID:  "KEY1234567",
		TeamID: "TEAM123456",
		Now:    func() time.Time { return now },
	})
	if err != nil {
		t.Fatalf("NewAPNSClient: %v", err)
	}

	first, err := client.providerToken()
	if err != nil {
		t.Fatalf("first providerToken: %v", err)
	}
	now = now.Add(30 * time.Minute)
	second, err := client.providerToken()
	if err != nil {
		t.Fatalf("second providerToken: %v", err)
	}
	if first != second {
		t.Error("expected cached JWT within refresh interval")
	}

	now = now.Add(20 * time.Minute)
	third, err := client.providerToken()
	if err != nil {
		t.Fatalf("third providerToken: %v", err)
	}
	if third == first {
		t.Error("expected fresh JWT after refresh interval")
	}
}

func TestAPNSClientMapsErrorsAndSandboxURL(t *testing.T) {
	_, pemBytes := generateTestAPNSKey(t)
	var sandboxHit bool

	prodSrv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusGone)
		_, _ = w.Write([]byte(`{"reason":"Unregistered"}`))
	}))
	defer prodSrv.Close()

	sandboxSrv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		sandboxHit = true
		w.WriteHeader(http.StatusBadRequest)
		_, _ = w.Write([]byte(`{"reason":"BadDeviceToken"}`))
	}))
	defer sandboxSrv.Close()

	httpClient := prodSrv.Client()
	// Both test servers share the default httptest self-signed CA; create a client for each test.
	client, err := NewAPNSClient(APNSConfig{
		KeyPEM:        pemBytes,
		KeyID:         "KEY1234567",
		TeamID:        "TEAM123456",
		ProductionURL: prodSrv.URL,
		SandboxURL:    sandboxSrv.URL,
		HTTPClient:    httpClient,
	})
	if err != nil {
		t.Fatalf("NewAPNSClient: %v", err)
	}

	if err := client.SendWake(context.Background(), strings.Repeat("cd", 32), false); !errors.Is(err, ErrTokenUnregistered) {
		t.Fatalf("prod 410 err = %v, want ErrTokenUnregistered", err)
	}

	client.httpClient = sandboxSrv.Client()
	if err := client.SendWake(context.Background(), strings.Repeat("ef", 32), true); !errors.Is(err, ErrTokenUnregistered) {
		t.Fatalf("sandbox BadDeviceToken err = %v, want ErrTokenUnregistered", err)
	}
	if !sandboxHit {
		t.Error("expected sandbox URL to be called when sandbox=true")
	}
}
