// Package totputil implements RFC 6238 TOTP (Time-Based One-Time Password)
// generation, verification, otpauth URI formatting, and authenticated
// encryption of TOTP secrets at rest using only the Go standard library.
package totputil

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base32"
	"encoding/binary"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"time"
)

const (
	// SecretBytes is the raw entropy size of a generated TOTP secret (160 bits),
	// matching RFC 4226 / RFC 6238 recommendations for HMAC-SHA1.
	SecretBytes = 20
	// Digits is the number of decimal digits in a TOTP code.
	Digits = 6
	// PeriodSeconds is the duration of one TOTP time step in seconds.
	PeriodSeconds = 30
	// SkewSteps is the number of adjacent time steps accepted on either side of
	// the current step to tolerate minor clock drift.
	SkewSteps = 1
	// DefaultIssuer is the issuer name shown in authenticator apps when none is
	// explicitly supplied.
	DefaultIssuer = "Quark"

	// sealDomain domain-separates the HKDF-derived encryption key and AAD for
	// TOTP secrets stored in the database.
	sealDomain = "quark-totp-secret-v1"
)

var (
	// ErrInvalidSecret reports a secret that is empty or not valid Base32.
	ErrInvalidSecret = errors.New("invalid TOTP secret")
	// ErrInvalidMasterKey reports an empty master key supplied to SealSecret or OpenSecret.
	ErrInvalidMasterKey = errors.New("master key must not be empty")
	// ErrCiphertextInvalid reports sealed ciphertext that is truncated, corrupted,
	// or authenticated under a different key or user ID.
	ErrCiphertextInvalid = errors.New("invalid or tampered TOTP secret ciphertext")
)

var base32NoPad = base32.StdEncoding.WithPadding(base32.NoPadding)

// GenerateSecret returns a fresh 160-bit random TOTP secret encoded as
// unpadded uppercase Base32 (32 characters).
func GenerateSecret() (string, error) {
	raw := make([]byte, SecretBytes)
	if _, err := rand.Read(raw); err != nil {
		return "", fmt.Errorf("generate TOTP secret: %w", err)
	}
	return base32NoPad.EncodeToString(raw), nil
}

// NormalizeSecret strips whitespace, hyphens, and trailing padding from a
// Base32 secret and converts it to uppercase.
func NormalizeSecret(secret string) string {
	var b strings.Builder
	b.Grow(len(secret))
	for i := range len(secret) {
		c := secret[i]
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '-' {
			continue
		}
		b.WriteByte(c)
	}
	return strings.TrimRight(strings.ToUpper(b.String()), "=")
}

func decodeSecret(secret string) ([]byte, error) {
	norm := NormalizeSecret(secret)
	if norm == "" {
		return nil, ErrInvalidSecret
	}
	raw, err := base32NoPad.DecodeString(norm)
	if err != nil || len(raw) == 0 {
		return nil, ErrInvalidSecret
	}
	return raw, nil
}

// StepAt returns the RFC 6238 time-step counter for now.
func StepAt(now time.Time) int64 {
	unix := now.Unix()
	if unix < 0 {
		return (unix - PeriodSeconds + 1) / PeriodSeconds
	}
	return unix / PeriodSeconds
}

// hotp computes an RFC 4226 HOTP code of the requested digit length (6..9)
// using HMAC-SHA1.
func hotp(key []byte, counter uint64, digits int) string {
	var buf [8]byte
	binary.BigEndian.PutUint64(buf[:], counter)
	mac := hmac.New(sha1.New, key)
	mac.Write(buf[:])
	sum := mac.Sum(nil)
	offset := sum[len(sum)-1] & 0x0f
	truncated := (uint32(sum[offset]&0x7f) << 24) |
		(uint32(sum[offset+1]) << 16) |
		(uint32(sum[offset+2]) << 8) |
		uint32(sum[offset+3])
	mod := uint32(1)
	for range digits {
		mod *= 10
	}
	return fmt.Sprintf("%0*d", digits, truncated%mod)
}

// CodeAt computes the 6-digit RFC 6238 TOTP code for secret at now.
func CodeAt(secret string, now time.Time) (string, error) {
	key, err := decodeSecret(secret)
	if err != nil {
		return "", err
	}
	step := StepAt(now)
	if step < 0 {
		return "", errors.New("timestamp precedes Unix epoch")
	}
	return hotp(key, uint64(step), Digits), nil
}

// Verify checks a 6-digit TOTP code against secret at now, accepting steps
// [step-1, step, step+1] using constant-time comparison. On success it returns
// the matched step index and true so callers can record the step for replay
// prevention.
func Verify(secret, code string, now time.Time) (int64, bool) {
	code = strings.TrimSpace(code)
	if len(code) != Digits {
		return 0, false
	}
	for i := range len(code) {
		if code[i] < '0' || code[i] > '9' {
			return 0, false
		}
	}
	key, err := decodeSecret(secret)
	if err != nil {
		return 0, false
	}

	currentStep := StepAt(now)
	codeBytes := []byte(code)
	var matchedStep int64
	matched := false
	for delta := int64(-SkewSteps); delta <= SkewSteps; delta++ {
		candidate := currentStep + delta
		if candidate < 0 {
			continue
		}
		expected := hotp(key, uint64(candidate), Digits)
		if subtle.ConstantTimeCompare([]byte(expected), codeBytes) == 1 && !matched {
			matchedStep = candidate
			matched = true
		}
	}
	return matchedStep, matched
}

// FormatOtpauthURI returns a standard otpauth://totp URI suitable for QR
// enrollment in RFC 6238 authenticator apps:
//
//	otpauth://totp/<issuer>:<accountName>?secret=<secret>&issuer=<issuer>&algorithm=SHA1&digits=6&period=30
func FormatOtpauthURI(issuer, accountName, secret string) string {
	if issuer == "" {
		issuer = DefaultIssuer
	}
	normSecret := NormalizeSecret(secret)
	label := url.PathEscape(issuer) + ":" + url.PathEscape(accountName)
	return fmt.Sprintf(
		"otpauth://totp/%s?secret=%s&issuer=%s&algorithm=SHA1&digits=%d&period=%d",
		label,
		url.QueryEscape(normSecret),
		url.QueryEscape(issuer),
		Digits,
		PeriodSeconds,
	)
}

func sealAAD(userID int64) []byte {
	aad := make([]byte, len(sealDomain)+1+8)
	copy(aad, sealDomain)
	aad[len(sealDomain)] = ':'
	binary.BigEndian.PutUint64(aad[len(sealDomain)+1:], uint64(userID))
	return aad
}

func newSealAEAD(masterKey []byte) (cipher.AEAD, error) {
	if len(masterKey) == 0 {
		return nil, ErrInvalidMasterKey
	}
	derived, err := hkdf.Key(sha256.New, masterKey, nil, sealDomain, 32)
	if err != nil {
		return nil, fmt.Errorf("derive TOTP seal key: %w", err)
	}
	block, err := aes.NewCipher(derived)
	if err != nil {
		return nil, fmt.Errorf("create AES cipher: %w", err)
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, fmt.Errorf("create GCM: %w", err)
	}
	return aead, nil
}

// SealSecret encrypts a Base32 TOTP secret for at-rest storage using
// AES-256-GCM with a key derived via HKDF-SHA256 from masterKey (domain
// "quark-totp-secret-v1") and a fresh 12-byte random nonce. userID is bound as
// additional authenticated data (AAD) so ciphertext cannot be transplanted
// across accounts.
func SealSecret(masterKey []byte, userID int64, secret string) ([]byte, error) {
	norm := NormalizeSecret(secret)
	if _, err := decodeSecret(norm); err != nil {
		return nil, err
	}
	aead, err := newSealAEAD(masterKey)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return nil, fmt.Errorf("generate nonce: %w", err)
	}
	return aead.Seal(nonce, nonce, []byte(norm), sealAAD(userID)), nil
}

// OpenSecret decrypts and authenticates a TOTP secret sealed by SealSecret for
// userID under masterKey.
func OpenSecret(masterKey []byte, userID int64, ciphertext []byte) (string, error) {
	aead, err := newSealAEAD(masterKey)
	if err != nil {
		return "", err
	}
	nonceSize := aead.NonceSize()
	if len(ciphertext) < nonceSize+aead.Overhead() {
		return "", ErrCiphertextInvalid
	}
	nonce := ciphertext[:nonceSize]
	body := ciphertext[nonceSize:]
	plain, err := aead.Open(nil, nonce, body, sealAAD(userID))
	if err != nil {
		return "", ErrCiphertextInvalid
	}
	return string(plain), nil
}
