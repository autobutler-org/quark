package gdrive

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

const (
	envRelayClientID = "QUARK_GOOGLE_DRIVE_CLIENT_ID"
	envRelayURL      = "QUARK_GOOGLE_DRIVE_RELAY_URL"
	tokensDirName    = "gdrive-tokens"
)

// EnvRelayConfig reads the optional operator-configured Google Drive OAuth
// relay client ID and relay base URL from the environment.
func EnvRelayConfig() (clientID, relayURL string) {
	return strings.TrimSpace(os.Getenv(envRelayClientID)), strings.TrimRight(strings.TrimSpace(os.Getenv(envRelayURL)), "/")
}

// TokenRecord is persisted per import job under <DataDir>/gdrive-tokens/ with
// mode 0600, outside FilesDir and excluded from backups. It is deliberately not
// encrypted with the install salt because that salt ships in backup bundles.
type TokenRecord struct {
	RefreshToken string    `json:"refreshToken"`
	AccessToken  string    `json:"accessToken,omitempty"`
	Expiry       time.Time `json:"expiry,omitempty"`
	ClientID     string    `json:"clientId"`
	ClientSecret string    `json:"clientSecret,omitempty"`
	OAuthBaseURL string    `json:"oauthBaseUrl,omitempty"`
}

// TokenStore manages per-job OAuth refresh token files on disk.
type TokenStore struct {
	dir string
}

// NewTokenStore returns a TokenStore storing files in dir, defaulting to
// <DataDir>/gdrive-tokens when dir is empty.
func NewTokenStore(dir string) *TokenStore {
	return &TokenStore{dir: dir}
}

func (s *TokenStore) baseDir() string {
	if s.dir != "" {
		return s.dir
	}
	return filepath.Join(storageutil.GetDataDir(), tokensDirName)
}

func validTokenID(tokenID string) bool {
	if tokenID == "" || len(tokenID) > 128 {
		return false
	}
	for _, r := range tokenID {
		isAlphaNum := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9')
		if !isAlphaNum && r != '-' && r != '_' {
			return false
		}
	}
	return true
}

func (s *TokenStore) pathFor(tokenID string) (string, error) {
	if !validTokenID(tokenID) {
		return "", ErrTokenMissing
	}
	return filepath.Join(s.baseDir(), tokenID+".json"), nil
}

// SaveNew allocates a new opaque token ID and atomically writes rec with 0600
// permissions before the job is enqueued, avoiding any race with job dispatch.
func (s *TokenStore) SaveNew(rec TokenRecord) (string, error) {
	buf := make([]byte, 18)
	if _, err := rand.Read(buf); err != nil {
		return "", fmt.Errorf("generate token id: %w", err)
	}
	tokenID := "tok-" + base64.RawURLEncoding.EncodeToString(buf)
	if err := s.Save(tokenID, rec); err != nil {
		return "", err
	}
	return tokenID, nil
}

// Save writes rec atomically with 0600 permissions inside a 0700 directory.
func (s *TokenStore) Save(tokenID string, rec TokenRecord) error {
	target, err := s.pathFor(tokenID)
	if err != nil {
		return err
	}
	dir := s.baseDir()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create token directory: %w", err)
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return fmt.Errorf("secure token directory: %w", err)
	}
	encoded, err := json.Marshal(rec)
	if err != nil {
		return fmt.Errorf("encode token record: %w", err)
	}
	if err := storageutil.WriteFileAtomicPerm(target, bytes.NewReader(encoded), 0o600); err != nil {
		return fmt.Errorf("write token record: %w", err)
	}
	return nil
}

// Load reads the persisted TokenRecord for tokenID, returning ErrTokenMissing
// when the file does not exist.
func (s *TokenStore) Load(tokenID string) (TokenRecord, error) {
	target, err := s.pathFor(tokenID)
	if err != nil {
		return TokenRecord{}, err
	}
	raw, err := os.ReadFile(target)
	if errors.Is(err, os.ErrNotExist) {
		return TokenRecord{}, ErrTokenMissing
	}
	if err != nil {
		return TokenRecord{}, fmt.Errorf("read token record: %w", err)
	}
	var rec TokenRecord
	if err := json.Unmarshal(raw, &rec); err != nil {
		return TokenRecord{}, fmt.Errorf("decode token record: %w", err)
	}
	return rec, nil
}

// Exists reports whether a token file exists on disk for tokenID.
func (s *TokenStore) Exists(tokenID string) bool {
	target, err := s.pathFor(tokenID)
	if err != nil {
		return false
	}
	_, err = os.Stat(target)
	return err == nil
}

// DeleteAll removes every token file, for a Quark whose database is reset:
// each is a sign-in to someone's Google account.
func (s *TokenStore) DeleteAll() error {
	if err := os.RemoveAll(s.baseDir()); err != nil {
		return fmt.Errorf("remove the token directory: %w", err)
	}
	return nil
}

// Delete removes the token file for tokenID if present.
func (s *TokenStore) Delete(tokenID string) error {
	target, err := s.pathFor(tokenID)
	if err != nil {
		return nil
	}
	err = os.Remove(target)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}
