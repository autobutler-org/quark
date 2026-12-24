package backup

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// offsiteCredsKeyBytes is the size of the machine key the bucket's access
// keys are sealed under.
const offsiteCredsKeyBytes = 32

// offsiteCredsKeyInfo separates the sealing key from anything else ever
// derived from the machine key.
const offsiteCredsKeyInfo = "quark offsite credentials v1"

// offsiteCredsAAD binds a sealed value to the row it was sealed for.
var offsiteCredsAAD = []byte(offsiteTargetKey)

// ErrOffsiteCredentialsUnreadable reports access keys this Quark cannot open:
// the settings row came back from a backup onto a Quark whose machine key is
// not the one that sealed them, or the row was damaged. The admin enters the
// keys again.
var ErrOffsiteCredentialsUnreadable = errors.New("the off-site copy's access keys cannot be opened on this Quark")

// offsiteCredentials is the access key pair that signs in to the bucket.
type offsiteCredentials struct {
	AccessKeyID     string `json:"accessKeyId"`
	SecretAccessKey string `json:"secretAccessKey"`
}

// OffsiteCredsKeyPath is where the machine key sealing the bucket's access
// keys lives: beside the Quark's other machine secrets, outside every drive's
// files folder, so no snapshot holds it. The database dump inside a snapshot
// holds the sealed keys, and without this file they open nothing: an off-site
// copy never carries working credentials to itself (#4448).
func OffsiteCredsKeyPath(dataDir string) string {
	return filepath.Join(dataDir, "secrets", "offsite-creds.key")
}

// offsiteCredsKey reads the machine key from dataDir, making it (0600) the
// first time. A key of the wrong size is an error rather than replaced: a new
// one would orphan the credentials already sealed.
func offsiteCredsKey(dataDir string) ([]byte, error) {
	if dataDir == "" {
		return nil, errors.New("no data directory to keep the off-site credentials key in")
	}
	path := OffsiteCredsKeyPath(dataDir)
	key, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		key = make([]byte, offsiteCredsKeyBytes)
		if _, err := rand.Read(key); err != nil {
			return nil, fmt.Errorf("generate the off-site credentials key: %w", err)
		}
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			return nil, fmt.Errorf("make the off-site credentials key's directory: %w", err)
		}
		err = storageutil.WriteFileAtomicExclusivePerm(path, bytes.NewReader(key), 0o600)
		if errors.Is(err, fs.ErrExist) {
			// Another request made it first; theirs is the key.
			key, err = os.ReadFile(path)
		}
	}
	if err != nil {
		return nil, fmt.Errorf("read the off-site credentials key: %w", err)
	}
	if len(key) != offsiteCredsKeyBytes {
		return nil, fmt.Errorf("the off-site credentials key at %s is %d bytes, want %d", path, len(key), offsiteCredsKeyBytes)
	}
	return key, nil
}

// offsiteCredsAEAD is AES-256-GCM under a key derived from the machine key.
func offsiteCredsAEAD(dataDir string) (cipher.AEAD, error) {
	machineKey, err := offsiteCredsKey(dataDir)
	if err != nil {
		return nil, err
	}
	key, err := hkdf.Key(sha256.New, machineKey, nil, offsiteCredsKeyInfo, 32)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

// sealOffsiteCredentials encrypts the access key pair for the settings row,
// as base64 of a random nonce and the ciphertext.
func sealOffsiteCredentials(dataDir string, creds offsiteCredentials) (string, error) {
	aead, err := offsiteCredsAEAD(dataDir)
	if err != nil {
		return "", err
	}
	plain, err := json.Marshal(creds)
	if err != nil {
		return "", err
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(aead.Seal(nonce, nonce, plain, offsiteCredsAAD)), nil
}

// openOffsiteCredentials decrypts what [sealOffsiteCredentials] made. A value
// sealed under another Quark's machine key, or changed since, is
// [ErrOffsiteCredentialsUnreadable].
func openOffsiteCredentials(dataDir, sealed string) (offsiteCredentials, error) {
	raw, err := base64.StdEncoding.DecodeString(sealed)
	if err != nil || sealed == "" {
		return offsiteCredentials{}, ErrOffsiteCredentialsUnreadable
	}
	aead, err := offsiteCredsAEAD(dataDir)
	if err != nil {
		return offsiteCredentials{}, err
	}
	if len(raw) < aead.NonceSize() {
		return offsiteCredentials{}, ErrOffsiteCredentialsUnreadable
	}
	plain, err := aead.Open(nil, raw[:aead.NonceSize()], raw[aead.NonceSize():], offsiteCredsAAD)
	if err != nil {
		return offsiteCredentials{}, ErrOffsiteCredentialsUnreadable
	}
	var creds offsiteCredentials
	if err := json.Unmarshal(plain, &creds); err != nil {
		return offsiteCredentials{}, ErrOffsiteCredentialsUnreadable
	}
	return creds, nil
}
