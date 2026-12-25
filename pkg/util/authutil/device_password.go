package authutil

// cspell:ignore Crockford ABCDEFGHJKMNPQRSTVWXYZ

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/md5"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
)

// Scopes for per-device app passwords (#4921, #4922, #3003). Each third-party
// protocol checks only its own scope so a credential issued for one app never
// opens another.
const (
	// ScopeBooksOPDS grants read-only access to the OPDS book catalog (/opds/*).
	ScopeBooksOPDS = "books:opds"
	// ScopeBooksKOReader grants reading-progress sync access on KOReader's
	// kosync protocol (/kosync/*).
	ScopeBooksKOReader = "books:koreader"
	// ScopeBooksOPDSAndKOReader grants both OPDS catalog browsing and KOReader
	// progress sync under a single per-device credential.
	ScopeBooksOPDSAndKOReader = "books:opds,books:koreader"
	// ScopeMusicSubsonic grants read-only access and scrobbling on the
	// OpenSubsonic music API (/rest/*).
	ScopeMusicSubsonic = "music:subsonic"
	// ScopeDAVRead grants read-only access to the WebDAV network drive (/dav/*).
	ScopeDAVRead = "dav:read"
	// ScopeDAVReadWrite grants read and write access to the WebDAV network
	// drive (/dav/*).
	ScopeDAVReadWrite = "dav:read-write"
)

const (
	koreaderVerifierCount = 4
	koreaderVerifierBytes = koreaderVerifierCount * sha256.Size
)

// subsonicSealDomain separates the HKDF subkey used to seal music:subsonic
// device passwords at rest from every other key derived from AuthSaltSecret.
const subsonicSealDomain = "quark-subsonic-password-v1"

// Per-device password format and bounds (#4921).
const (
	// devicePasswordAlphabet is Crockford Base32 (omits I, L, O, U so characters
	// read unambiguously on an e-ink screen). 20 characters = 100 bits of entropy.
	devicePasswordAlphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
	devicePasswordLength   = 20
	devicePasswordGroupLen = 4
	devicePasswordSaltSize = 16

	// MaxActiveDevicePasswords bounds how many active device passwords one
	// account may hold at once.
	MaxActiveDevicePasswords = 20
	// DevicePasswordMaxLabelChars bounds a device password's friendly label.
	DevicePasswordMaxLabelChars = 64
	// DevicePasswordRevokedGrace is how long a revoked password row is retained
	// so a sleeping device retrying an old password gets 401 without tripping
	// lockout guards.
	DevicePasswordRevokedGrace = 90 * 24 * time.Hour

	devicePasswordTouchInterval = time.Minute
)

// Errors returned by device password management and verification.
var (
	// ErrInvalidDevicePassword is a device password that did not match an active
	// credential for the named user and scope, or whose account is not active.
	ErrInvalidDevicePassword = errors.New("invalid device password")
	// ErrDevicePasswordRevoked is a device password that matched a recently
	// revoked credential for the named user and scope. Callers still refuse the
	// request with 401, without counting it as a brute-force failure.
	ErrDevicePasswordRevoked = errors.New("device password revoked")
	// ErrInvalidDevicePasswordLabel is a label that is empty, too long, or holds
	// control characters.
	ErrInvalidDevicePasswordLabel = errors.New("device label must be 1 to 64 printable characters")
	// ErrInvalidDevicePasswordScope is a scope this Quark does not recognize.
	ErrInvalidDevicePasswordScope = errors.New("unsupported device password scope")
	// ErrTooManyDevicePasswords is a creation attempt past MaxActiveDevicePasswords.
	ErrTooManyDevicePasswords = fmt.Errorf("an account keeps at most %d active device passwords", MaxActiveDevicePasswords)
	// ErrDevicePasswordSealKeyRequired is returned when a scope that requires
	// sealed at-rest storage (such as music:subsonic) is created or verified
	// without a server seal key.
	ErrDevicePasswordSealKeyRequired = errors.New("device password seal key is required")
)

// ValidDevicePasswordScope reports whether scope is a supported device password scope.
func ValidDevicePasswordScope(scope string) bool {
	switch scope {
	case ScopeBooksOPDS, ScopeBooksKOReader, ScopeBooksOPDSAndKOReader, ScopeMusicSubsonic,
		ScopeDAVRead, ScopeDAVReadWrite:
		return true
	default:
		return false
	}
}

// ScopeIncludes reports whether scope grants the single protocol scope want.
func ScopeIncludes(scope, want string) bool {
	if want == "" {
		return false
	}
	for part := range strings.SplitSeq(scope, ",") {
		if part == want {
			return true
		}
	}
	return false
}

// ScopeRequiresBooksApp reports whether scope needs the Books app grant.
func ScopeRequiresBooksApp(scope string) bool {
	return ScopeIncludes(scope, ScopeBooksOPDS) || ScopeIncludes(scope, ScopeBooksKOReader)
}

// ScopeRequiresFilesApp reports whether scope needs the Files app grant.
func ScopeRequiresFilesApp(scope string) bool {
	return ScopeIncludes(scope, ScopeDAVRead) || ScopeIncludes(scope, ScopeDAVReadWrite)
}

// DevicePasswordInfo is the non-secret metadata for one device password.
type DevicePasswordInfo struct {
	ID         int64
	Label      string
	Scope      string
	Prefix     string
	CreatedAt  time.Time
	LastUsedAt *time.Time
}

// CreateDevicePasswordParams creates a scoped device password for userID.
type CreateDevicePasswordParams struct {
	Queries db.Querier
	UserID  int64
	Label   string
	Scope   string
	// SealKey is the server master key (Settings.AuthSaltSecret) used to seal
	// music:subsonic passwords at rest with AES-256-GCM so Subsonic token+salt
	// verification can recover the per-device secret. Ignored for scopes that
	// verify with salted SHA-256 alone.
	SealKey []byte
}

// CreatedDevicePassword carries the stored metadata plus the one-time
// formatted password shown to the user once at creation.
type CreatedDevicePassword struct {
	Info     DevicePasswordInfo
	Password string
}

// NormalizeDevicePassword strips hyphens and ASCII whitespace, uppercases ASCII
// letters, and verifies that the result is exactly 20 Crockford Base32 chars.
func NormalizeDevicePassword(raw string) (string, bool) {
	var b strings.Builder
	b.Grow(devicePasswordLength)
	for i := range len(raw) {
		ch := raw[i]
		if ch == '-' || ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' {
			continue
		}
		if ch >= 'a' && ch <= 'z' {
			ch -= 'a' - 'A'
		}
		if strings.IndexByte(devicePasswordAlphabet, ch) < 0 {
			return "", false
		}
		if b.Len() >= devicePasswordLength {
			return "", false
		}
		b.WriteByte(ch)
	}
	if b.Len() != devicePasswordLength {
		return "", false
	}
	return b.String(), true
}

// FormatDevicePassword formats a 20-character canonical Crockford Base32 secret
// into 5 hyphen-separated groups of 4 characters (e.g. K7M9-P2XQ-4VN8-R3WT-6BHY).
func FormatDevicePassword(canonical string) string {
	if len(canonical) != devicePasswordLength {
		return canonical
	}
	var b strings.Builder
	b.Grow(devicePasswordLength + devicePasswordLength/devicePasswordGroupLen - 1)
	for i := 0; i < devicePasswordLength; i += devicePasswordGroupLen {
		if i > 0 {
			b.WriteByte('-')
		}
		b.WriteString(canonical[i : i+devicePasswordGroupLen])
	}
	return b.String()
}

func validateDevicePasswordLabel(raw string) (string, error) {
	label := strings.TrimSpace(raw)
	if label == "" || !utf8.ValidString(label) || strings.ContainsFunc(label, unicode.IsControl) {
		return "", ErrInvalidDevicePasswordLabel
	}
	if utf8.RuneCountInString(label) > DevicePasswordMaxLabelChars {
		return "", ErrInvalidDevicePasswordLabel
	}
	return label, nil
}

func generateDevicePasswordSecret() (canonical string, salt []byte, hash []byte, err error) {
	var raw [devicePasswordLength]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", nil, nil, fmt.Errorf("generate device password: %w", err)
	}
	var buf [devicePasswordLength]byte
	for i, b := range raw {
		// 32 divides 256 evenly, so b&31 is unbiased over devicePasswordAlphabet.
		buf[i] = devicePasswordAlphabet[b&31]
	}
	salt = make([]byte, devicePasswordSaltSize)
	if _, err := rand.Read(salt); err != nil {
		return "", nil, nil, fmt.Errorf("generate device password salt: %w", err)
	}
	canonical = string(buf[:])
	hash = hashDevicePassword(salt, canonical)
	return canonical, salt, hash, nil
}

func hashDevicePassword(salt []byte, canonical string) []byte {
	h := sha256.New()
	_, _ = h.Write(salt)
	_, _ = h.Write([]byte(canonical))
	return h.Sum(nil)
}

// koreaderVerifiers computes four 32-byte salted SHA-256 verifiers over the
// lowercase hex MD5 of the four canonical spellings of a 20-char Crockford
// Base32 secret (lowercase ungrouped, uppercase grouped, uppercase ungrouped,
// lowercase grouped). Raw MD5 digests are never stored (#4922).
func koreaderVerifiers(salt []byte, canonical string) []byte {
	formatted := FormatDevicePassword(canonical)
	forms := [koreaderVerifierCount]string{
		strings.ToLower(canonical),
		formatted,
		canonical,
		strings.ToLower(formatted),
	}
	out := make([]byte, 0, koreaderVerifierBytes)
	for _, form := range forms {
		sum := md5.Sum([]byte(form))
		md5Hex := hex.EncodeToString(sum[:])
		out = append(out, hashDevicePassword(salt, md5Hex)...)
	}
	return out
}

func isLowercaseMD5Hex(s string) bool {
	if len(s) != md5.Size*2 {
		return false
	}
	for i := range len(s) {
		ch := s[i]
		if (ch < '0' || ch > '9') && (ch < 'a' || ch > 'f') {
			return false
		}
	}
	return true
}

func devicePasswordSealAAD(userID int64, scope string, salt []byte) []byte {
	aad := make([]byte, 0, len(subsonicSealDomain)+1+8+1+len(scope)+1+len(salt))
	aad = append(aad, subsonicSealDomain...)
	aad = append(aad, ':')
	aad = binary.BigEndian.AppendUint64(aad, uint64(userID))
	aad = append(aad, ':')
	aad = append(aad, scope...)
	aad = append(aad, ':')
	aad = append(aad, salt...)
	return aad
}

func newDevicePasswordAEAD(masterKey []byte) (cipher.AEAD, error) {
	if len(masterKey) == 0 {
		return nil, ErrDevicePasswordSealKeyRequired
	}
	derived, err := hkdf.Key(sha256.New, masterKey, nil, subsonicSealDomain, 32)
	if err != nil {
		return nil, fmt.Errorf("derive device password seal key: %w", err)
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

func sealDevicePasswordSecret(masterKey []byte, userID int64, scope string, salt []byte, canonical string) ([]byte, error) {
	aead, err := newDevicePasswordAEAD(masterKey)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return nil, fmt.Errorf("generate nonce: %w", err)
	}
	return aead.Seal(nonce, nonce, []byte(canonical), devicePasswordSealAAD(userID, scope, salt)), nil
}

func openDevicePasswordSecret(masterKey []byte, userID int64, scope string, salt, ciphertext []byte) (string, error) {
	aead, err := newDevicePasswordAEAD(masterKey)
	if err != nil {
		return "", err
	}
	nonceSize := aead.NonceSize()
	if len(ciphertext) < nonceSize+aead.Overhead() {
		return "", ErrInvalidDevicePassword
	}
	plain, err := aead.Open(nil, ciphertext[:nonceSize], ciphertext[nonceSize:], devicePasswordSealAAD(userID, scope, salt))
	if err != nil {
		return "", ErrInvalidDevicePassword
	}
	return string(plain), nil
}

func devicePasswordInfoFromRow(id int64, label, scope, prefix string, createdAt time.Time, lastUsedAt sql.NullTime) DevicePasswordInfo {
	info := DevicePasswordInfo{
		ID:        id,
		Label:     label,
		Scope:     scope,
		Prefix:    prefix,
		CreatedAt: createdAt.UTC(),
	}
	if lastUsedAt.Valid {
		t := lastUsedAt.Time.UTC()
		info.LastUsedAt = &t
	}
	return info
}

// CreateDevicePassword mints a 100-bit Crockford Base32 per-device password,
// stores its per-row salted SHA-256 hash, and returns the formatted secret once.
func CreateDevicePassword(ctx context.Context, params CreateDevicePasswordParams) (CreatedDevicePassword, error) {
	label, err := validateDevicePasswordLabel(params.Label)
	if err != nil {
		return CreatedDevicePassword{}, err
	}
	if !ValidDevicePasswordScope(params.Scope) {
		return CreatedDevicePassword{}, ErrInvalidDevicePasswordScope
	}
	count, err := params.Queries.CountActiveDevicePasswords(ctx, params.UserID)
	if err != nil {
		return CreatedDevicePassword{}, fmt.Errorf("count device passwords: %w", err)
	}
	if count >= MaxActiveDevicePasswords {
		return CreatedDevicePassword{}, ErrTooManyDevicePasswords
	}
	canonical, salt, secretHash, err := generateDevicePasswordSecret()
	if err != nil {
		return CreatedDevicePassword{}, err
	}
	var sealedSecret []byte
	if params.Scope == ScopeMusicSubsonic {
		sealedSecret, err = sealDevicePasswordSecret(params.SealKey, params.UserID, params.Scope, salt, canonical)
		if err != nil {
			return CreatedDevicePassword{}, err
		}
	}
	var koVerifiers []byte
	if ScopeIncludes(params.Scope, ScopeBooksKOReader) {
		koVerifiers = koreaderVerifiers(salt, canonical)
	}
	row, err := params.Queries.CreateDevicePassword(ctx, db.CreateDevicePasswordParams{
		UserID:            params.UserID,
		Label:             label,
		Scope:             params.Scope,
		Prefix:            canonical[:devicePasswordGroupLen],
		Salt:              salt,
		SecretHash:        secretHash,
		SealedSecret:      sealedSecret,
		KoreaderVerifiers: koVerifiers,
	})
	if err != nil {
		return CreatedDevicePassword{}, fmt.Errorf("store device password: %w", err)
	}
	return CreatedDevicePassword{
		Info:     devicePasswordInfoFromRow(row.ID, row.Label, row.Scope, row.Prefix, row.CreatedAt, row.LastUsedAt),
		Password: FormatDevicePassword(canonical),
	}, nil
}

// ListDevicePasswords returns active device passwords owned by userID. An empty
// scope returns all scopes.
func ListDevicePasswords(ctx context.Context, queries db.Querier, userID int64, scope string) ([]DevicePasswordInfo, error) {
	rows, err := queries.ListActiveDevicePasswords(ctx, db.ListActiveDevicePasswordsParams{
		UserID: userID,
		Scope:  scope,
	})
	if err != nil {
		return nil, fmt.Errorf("list device passwords: %w", err)
	}
	out := make([]DevicePasswordInfo, 0, len(rows))
	for _, row := range rows {
		out = append(out, devicePasswordInfoFromRow(row.ID, row.Label, row.Scope, row.Prefix, row.CreatedAt, row.LastUsedAt))
	}
	return out, nil
}

// RevokeDevicePassword revokes a single active device password owned by userID.
// Returns true if a row was revoked, false if not found or owned by someone else.
func RevokeDevicePassword(ctx context.Context, queries db.Querier, userID, id int64) (bool, error) {
	n, err := queries.RevokeDevicePassword(ctx, db.RevokeDevicePasswordParams{
		RevokedAt: sql.NullTime{Time: time.Now().UTC(), Valid: true},
		ID:        id,
		UserID:    userID,
	})
	if err != nil {
		return false, fmt.Errorf("revoke device password: %w", err)
	}
	return n > 0, nil
}

// RevokeAllDevicePasswords revokes every active device password owned by userID
// matching scope (or all scopes when scope is empty).
func RevokeAllDevicePasswords(ctx context.Context, queries db.Querier, userID int64, scope string) error {
	if _, err := queries.RevokeUserDevicePasswords(ctx, db.RevokeUserDevicePasswordsParams{
		RevokedAt: sql.NullTime{Time: time.Now().UTC(), Valid: true},
		UserID:    userID,
		Scope:     scope,
	}); err != nil {
		return fmt.Errorf("revoke device passwords: %w", err)
	}
	return nil
}

// PurgeRevokedDevicePasswords hard-deletes revoked device passwords older than
// DevicePasswordRevokedGrace.
func PurgeRevokedDevicePasswords(ctx context.Context, queries db.Querier) error {
	cutoff := sql.NullTime{Time: time.Now().UTC().Add(-DevicePasswordRevokedGrace), Valid: true}
	if err := queries.PurgeRevokedDevicePasswords(ctx, cutoff); err != nil {
		return fmt.Errorf("purge revoked device passwords: %w", err)
	}
	return nil
}

// AuthenticateDevicePasswordParams verifies a per-device password for a scoped
// third-party protocol (such as OPDS).
type AuthenticateDevicePasswordParams struct {
	Queries  db.Querier
	Username string
	Password string
	Scope    string
	// Now overrides the clock for tests; nil uses time.Now().UTC().
	Now func() time.Time
}

// DevicePasswordAuthResult identifies the account and device password that
// authenticated a request.
type DevicePasswordAuthResult struct {
	UserID     int64
	Username   string
	PasswordID int64
	Label      string
}

// AuthenticateDevicePassword checks username and password against active device
// passwords for scope in constant time across all candidate rows. It never
// accepts an account password or authKey. A recently-revoked password belonging
// to that account returns ErrDevicePasswordRevoked; any other failure returns
// ErrInvalidDevicePassword without leaking account existence or status.
func AuthenticateDevicePassword(ctx context.Context, params AuthenticateDevicePasswordParams) (DevicePasswordAuthResult, error) {
	now := time.Now().UTC()
	if params.Now != nil {
		now = params.Now().UTC()
	}
	var dummySalt [devicePasswordSaltSize]byte
	var dummyHash [sha256.Size]byte

	canonical, ok := NormalizeDevicePassword(params.Password)
	if !ok || strings.TrimSpace(params.Username) == "" || !ValidDevicePasswordScope(params.Scope) {
		got := hashDevicePassword(dummySalt[:], "00000000000000000000")
		subtle.ConstantTimeCompare(got, dummyHash[:])
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	rows, err := params.Queries.ListDevicePasswordsForAuth(ctx, db.ListDevicePasswordsForAuthParams{
		Username:     params.Username,
		Scope:        params.Scope,
		RevokedSince: sql.NullTime{Time: now.Add(-DevicePasswordRevokedGrace), Valid: true},
	})
	if err != nil {
		return DevicePasswordAuthResult{}, unavailable("device password", err)
	}
	if len(rows) == 0 {
		got := hashDevicePassword(dummySalt[:], canonical)
		subtle.ConstantTimeCompare(got, dummyHash[:])
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	var matchedActive *db.ListDevicePasswordsForAuthRow
	matchedRevoked := false
	// Evaluate every row without short-circuiting so comparison timing does not
	// depend on which row matched.
	for i := range rows {
		row := &rows[i]
		got := hashDevicePassword(row.Salt, canonical)
		if subtle.ConstantTimeCompare(got, row.SecretHash) == 1 {
			if !row.RevokedAt.Valid {
				matchedActive = row
			} else {
				matchedRevoked = true
			}
		}
	}

	if matchedActive == nil {
		if matchedRevoked {
			return DevicePasswordAuthResult{}, ErrDevicePasswordRevoked
		}
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}
	if matchedActive.Status != StatusActive {
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	touchDevicePasswordIfDue(ctx, params.Queries, matchedActive.ID, matchedActive.LastUsedAt, now)

	return DevicePasswordAuthResult{
		UserID:     matchedActive.UserID,
		Username:   matchedActive.Username,
		PasswordID: matchedActive.ID,
		Label:      matchedActive.Label,
	}, nil
}

// AuthenticateKOReaderDevicePasswordParams verifies KOReader's x-auth-user and
// x-auth-key (lowercase 32-char hex MD5 of the entered device password) against
// active device passwords granting books:koreader (#4922).
type AuthenticateKOReaderDevicePasswordParams struct {
	Queries  db.Querier
	Username string
	UserKey  string
	// Now overrides the clock for tests; nil uses time.Now().UTC().
	Now func() time.Time
}

// AuthenticateKOReaderDevicePassword verifies username and KOReader's
// client-hashed x-auth-key against salted SHA-256 verifiers across all four
// canonical spellings of each candidate device password in constant time
// without short-circuiting. Never accepts account passwords, authKey, or
// OPDS-only device passwords.
func AuthenticateKOReaderDevicePassword(ctx context.Context, params AuthenticateKOReaderDevicePasswordParams) (DevicePasswordAuthResult, error) {
	now := time.Now().UTC()
	if params.Now != nil {
		now = params.Now().UTC()
	}
	var dummySalt [devicePasswordSaltSize]byte
	var dummyHash [sha256.Size]byte

	if !isLowercaseMD5Hex(params.UserKey) || strings.TrimSpace(params.Username) == "" {
		got := hashDevicePassword(dummySalt[:], "00000000000000000000000000000000")
		subtle.ConstantTimeCompare(got, dummyHash[:])
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	rows, err := params.Queries.ListDevicePasswordsForAuth(ctx, db.ListDevicePasswordsForAuthParams{
		Username:     params.Username,
		Scope:        ScopeBooksKOReader,
		RevokedSince: sql.NullTime{Time: now.Add(-DevicePasswordRevokedGrace), Valid: true},
	})
	if err != nil {
		return DevicePasswordAuthResult{}, unavailable("device password", err)
	}
	if len(rows) == 0 {
		got := hashDevicePassword(dummySalt[:], params.UserKey)
		subtle.ConstantTimeCompare(got, dummyHash[:])
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	var matchedActive *db.ListDevicePasswordsForAuthRow
	matchedRevoked := false
	// Evaluate every candidate row and every stored verifier without
	// short-circuiting so comparison timing does not depend on which matched.
	for i := range rows {
		row := &rows[i]
		got := hashDevicePassword(row.Salt, params.UserKey)
		if len(row.KoreaderVerifiers) != koreaderVerifierBytes {
			subtle.ConstantTimeCompare(got, dummyHash[:])
			continue
		}
		matched := 0
		for k := range koreaderVerifierCount {
			want := row.KoreaderVerifiers[k*sha256.Size : (k+1)*sha256.Size]
			matched |= subtle.ConstantTimeCompare(got, want)
		}
		if matched == 1 {
			if !row.RevokedAt.Valid {
				matchedActive = row
			} else {
				matchedRevoked = true
			}
		}
	}

	if matchedActive == nil {
		if matchedRevoked {
			return DevicePasswordAuthResult{}, ErrDevicePasswordRevoked
		}
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}
	if matchedActive.Status != StatusActive {
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	touchDevicePasswordIfDue(ctx, params.Queries, matchedActive.ID, matchedActive.LastUsedAt, now)

	return DevicePasswordAuthResult{
		UserID:     matchedActive.UserID,
		Username:   matchedActive.Username,
		PasswordID: matchedActive.ID,
		Label:      matchedActive.Label,
	}, nil
}

// AuthenticateSubsonicTokenParams verifies OpenSubsonic token+salt credentials
// (u, t=hex(md5(password+s)), s) against music:subsonic device passwords.
type AuthenticateSubsonicTokenParams struct {
	Queries  db.Querier
	Username string
	Token    string
	Salt     string
	SealKey  []byte
	// Now overrides the clock for tests; nil uses time.Now().UTC().
	Now func() time.Time
}

func subsonicMD5Match(wantDigest []byte, secret, salt string) int {
	sum := md5.Sum([]byte(secret + salt))
	return subtle.ConstantTimeCompare(sum[:], wantDigest)
}

// AuthenticateSubsonicToken checks u/t/s against every active and recently
// revoked music:subsonic device password for Username in constant time without
// short-circuiting. Matches grouped (K7M9-P2XQ-...) and ungrouped forms in
// uppercase or lowercase so users can paste or type the password either way.
func AuthenticateSubsonicToken(ctx context.Context, params AuthenticateSubsonicTokenParams) (DevicePasswordAuthResult, error) {
	now := time.Now().UTC()
	if params.Now != nil {
		now = params.Now().UTC()
	}
	if len(params.SealKey) == 0 {
		return DevicePasswordAuthResult{}, ErrDevicePasswordSealKeyRequired
	}
	var dummyDigest [md5.Size]byte

	tokenBytes, hexErr := hex.DecodeString(strings.TrimSpace(params.Token))
	if hexErr != nil || len(tokenBytes) != md5.Size || strings.TrimSpace(params.Username) == "" || params.Salt == "" {
		subsonicMD5Match(dummyDigest[:], "00000000000000000000", params.Salt)
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	rows, err := params.Queries.ListDevicePasswordsForAuth(ctx, db.ListDevicePasswordsForAuthParams{
		Username:     params.Username,
		Scope:        ScopeMusicSubsonic,
		RevokedSince: sql.NullTime{Time: now.Add(-DevicePasswordRevokedGrace), Valid: true},
	})
	if err != nil {
		return DevicePasswordAuthResult{}, unavailable("device password", err)
	}
	if len(rows) == 0 {
		subsonicMD5Match(tokenBytes, "00000000000000000000", params.Salt)
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	var matchedActive *db.ListDevicePasswordsForAuthRow
	matchedRevoked := false
	// Evaluate every row and every accepted spelling without short-circuiting.
	for i := range rows {
		row := &rows[i]
		if len(row.SealedSecret) == 0 {
			continue
		}
		canonical, openErr := openDevicePasswordSecret(params.SealKey, row.UserID, ScopeMusicSubsonic, row.Salt, row.SealedSecret)
		if openErr != nil {
			continue
		}
		formatted := FormatDevicePassword(canonical)
		matched := subsonicMD5Match(tokenBytes, formatted, params.Salt) |
			subsonicMD5Match(tokenBytes, canonical, params.Salt) |
			subsonicMD5Match(tokenBytes, strings.ToLower(canonical), params.Salt) |
			subsonicMD5Match(tokenBytes, strings.ToLower(formatted), params.Salt)
		if matched == 1 {
			if !row.RevokedAt.Valid {
				matchedActive = row
			} else {
				matchedRevoked = true
			}
		}
	}

	if matchedActive == nil {
		if matchedRevoked {
			return DevicePasswordAuthResult{}, ErrDevicePasswordRevoked
		}
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}
	if matchedActive.Status != StatusActive {
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	touchDevicePasswordIfDue(ctx, params.Queries, matchedActive.ID, matchedActive.LastUsedAt, now)
	return DevicePasswordAuthResult{
		UserID:     matchedActive.UserID,
		Username:   matchedActive.Username,
		PasswordID: matchedActive.ID,
		Label:      matchedActive.Label,
	}, nil
}

// AuthenticateSubsonicAPIKeyParams verifies an OpenSubsonic apiKeyAuthentication
// credential (?apiKey=...) against music:subsonic device passwords using salted
// SHA-256 (no unsealing required).
type AuthenticateSubsonicAPIKeyParams struct {
	Queries db.Querier
	APIKey  string
	// Now overrides the clock for tests; nil uses time.Now().UTC().
	Now func() time.Time
}

// AuthenticateSubsonicAPIKey verifies apiKey against active and recently
// revoked music:subsonic device passwords matching its 4-character prefix in
// constant time across all candidate rows without short-circuiting.
func AuthenticateSubsonicAPIKey(ctx context.Context, params AuthenticateSubsonicAPIKeyParams) (DevicePasswordAuthResult, error) {
	now := time.Now().UTC()
	if params.Now != nil {
		now = params.Now().UTC()
	}
	var dummySalt [devicePasswordSaltSize]byte
	var dummyHash [sha256.Size]byte

	canonical, ok := NormalizeDevicePassword(params.APIKey)
	if !ok {
		got := hashDevicePassword(dummySalt[:], "00000000000000000000")
		subtle.ConstantTimeCompare(got, dummyHash[:])
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	rows, err := params.Queries.ListDevicePasswordsByPrefixForAuth(ctx, db.ListDevicePasswordsByPrefixForAuthParams{
		Scope:        ScopeMusicSubsonic,
		Prefix:       canonical[:devicePasswordGroupLen],
		RevokedSince: sql.NullTime{Time: now.Add(-DevicePasswordRevokedGrace), Valid: true},
	})
	if err != nil {
		return DevicePasswordAuthResult{}, unavailable("device password", err)
	}
	if len(rows) == 0 {
		got := hashDevicePassword(dummySalt[:], canonical)
		subtle.ConstantTimeCompare(got, dummyHash[:])
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	var matchedActive *db.ListDevicePasswordsByPrefixForAuthRow
	matchedRevoked := false
	for i := range rows {
		row := &rows[i]
		got := hashDevicePassword(row.Salt, canonical)
		if subtle.ConstantTimeCompare(got, row.SecretHash) == 1 {
			if !row.RevokedAt.Valid {
				matchedActive = row
			} else {
				matchedRevoked = true
			}
		}
	}

	if matchedActive == nil {
		if matchedRevoked {
			return DevicePasswordAuthResult{}, ErrDevicePasswordRevoked
		}
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}
	if matchedActive.Status != StatusActive {
		return DevicePasswordAuthResult{}, ErrInvalidDevicePassword
	}

	touchDevicePasswordIfDue(ctx, params.Queries, matchedActive.ID, matchedActive.LastUsedAt, now)
	return DevicePasswordAuthResult{
		UserID:     matchedActive.UserID,
		Username:   matchedActive.Username,
		PasswordID: matchedActive.ID,
	}, nil
}

func touchDevicePasswordIfDue(ctx context.Context, queries db.Querier, id int64, lastUsedAt sql.NullTime, now time.Time) {
	if !lastUsedAt.Valid || now.Sub(lastUsedAt.Time) >= devicePasswordTouchInterval {
		if err := queries.TouchDevicePassword(ctx, db.TouchDevicePasswordParams{
			LastUsedAt: sql.NullTime{Time: now, Valid: true},
			ID:         id,
		}); err != nil {
			slog.Warn("record device password use", "error", err)
		}
	}
}
