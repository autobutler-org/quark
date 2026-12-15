// cspell:ignore identityutil EFGH IJKL MNOP

// Package identityutil holds the Quark's server identity (#3217): an Ed25519
// key made once and kept in the data directory, its short fingerprint for
// people to compare, and the signature that proves a server holds it.
//
// The fingerprint alone proves nothing, since anyone can repeat it. A client
// that pinned a Quark's public key sends a fresh random challenge, and only the
// server holding the private key can answer it with a signature that verifies.
// The private key never leaves this package; nothing returns or logs it.
package identityutil

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base32"
	"encoding/pem"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// KeyFileName is the identity key's file in the data directory.
const KeyFileName = "server-identity.pem"

// SignatureContext is prepended to every challenge before it is signed, so a
// signature made here can never be replayed as one over some other message.
// A client builds the same bytes to verify it.
const SignatureContext = "quark-server-identity-v1\n"

// MinChallengeBytes and MaxChallengeBytes bound a client's challenge: long
// enough that it never repeats, short enough that signing costs nothing.
const (
	MinChallengeBytes = 16
	MaxChallengeBytes = 64
)

// fingerprintBytes is how much of the public key's SHA-256 the fingerprint
// shows: 80 bits, as 16 base32 characters in four groups.
const fingerprintBytes = 10

// ErrChallengeLength is a challenge outside MinChallengeBytes to
// MaxChallengeBytes.
var ErrChallengeLength = fmt.Errorf("the challenge must be %d to %d bytes", MinChallengeBytes, MaxChallengeBytes)

// Identity is a Quark's server identity key.
type Identity struct {
	private ed25519.PrivateKey
}

// LoadOrCreate reads the identity key from dataDir, making and saving one the
// first time. A key file that exists but cannot be read is an error rather
// than a reason to make a new one: a new key would read to every paired
// client as an impersonator. Two servers starting at once both end up with the
// key the first one wrote.
func LoadOrCreate(dataDir string) (*Identity, error) {
	path := filepath.Join(dataDir, KeyFileName)
	if identity, err := load(path); !errors.Is(err, fs.ErrNotExist) {
		return identity, err
	}
	_, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("identityutil: generate key: %w", err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(private)
	if err != nil {
		return nil, fmt.Errorf("identityutil: marshal key: %w", err)
	}
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})
	err = storageutil.WriteFileAtomicExclusivePerm(path, bytes.NewReader(keyPEM), 0o600)
	if errors.Is(err, fs.ErrExist) {
		return load(path)
	}
	if err != nil {
		return nil, fmt.Errorf("identityutil: write key: %w", err)
	}
	return &Identity{private: private}, nil
}

// load reads the key at path. A missing file is an error matching
// fs.ErrNotExist.
func load(path string) (*Identity, error) {
	// A key file is a few hundred bytes the Quark wrote itself.
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	block, _ := pem.Decode(data)
	if block == nil || block.Type != "PRIVATE KEY" {
		return nil, fmt.Errorf("identityutil: %s holds no private key", path)
	}
	key, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("identityutil: parse %s: %w", path, err)
	}
	private, ok := key.(ed25519.PrivateKey)
	if !ok {
		return nil, fmt.Errorf("identityutil: %s is not an Ed25519 key", path)
	}
	return &Identity{private: private}, nil
}

// PublicKey is the identity's 32-byte Ed25519 public key, the value a client
// pins.
func (i *Identity) PublicKey() ed25519.PublicKey {
	return i.private.Public().(ed25519.PublicKey)
}

// Fingerprint is the short code people compare: see FingerprintOf.
func (i *Identity) Fingerprint() string {
	return FingerprintOf(i.PublicKey())
}

// Sign signs challenge, prefixed with SignatureContext. It refuses a
// challenge outside MinChallengeBytes to MaxChallengeBytes.
func (i *Identity) Sign(challenge []byte) ([]byte, error) {
	if len(challenge) < MinChallengeBytes || len(challenge) > MaxChallengeBytes {
		return nil, ErrChallengeLength
	}
	return ed25519.Sign(i.private, signedMessage(challenge)), nil
}

// FingerprintOf is the first 80 bits of public's SHA-256 as 16 base32
// characters in groups of four, such as ABCD-EFGH-IJKL-MNOP. It is short
// enough to read aloud and compare by eye; a client pins the whole key.
func FingerprintOf(public ed25519.PublicKey) string {
	sum := sha256.Sum256(public)
	code := base32.StdEncoding.EncodeToString(sum[:fingerprintBytes])
	groups := make([]string, 0, len(code)/4)
	for start := 0; start < len(code); start += 4 {
		groups = append(groups, code[start:start+4])
	}
	return strings.Join(groups, "-")
}

// Verify reports whether signature is public's signature over challenge, as
// Sign makes it. Clients do the same in their own language.
func Verify(public ed25519.PublicKey, challenge, signature []byte) bool {
	return len(public) == ed25519.PublicKeySize && ed25519.Verify(public, signedMessage(challenge), signature)
}

func signedMessage(challenge []byte) []byte {
	return append([]byte(SignatureContext), challenge...)
}
