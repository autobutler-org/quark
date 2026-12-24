// Package webdav serves RFC 4918 WebDAV (Class 1 and 2) over pkg/vfs at
// /dav/, using golang.org/x/net/webdav for XML, PROPFIND, PROPPATCH, OPTIONS,
// LOCK, and UNLOCK while Quark owns every streaming read and write handler
// (GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY) so file bodies never buffer in
// memory, deletes move to trash through vfs.Trasher, mutations publish
// eventbus events, and accessutil plus visibilityutil enforce per-account
// isolation (#3700).
package webdav

// cspell:ignore opds opensubsonic

import (
	"context"
	"strings"
	"unicode"
)

// Device credential scopes accepted by /dav/, aligned with the shared
// per-device credential design across WebDAV, OPDS, and OpenSubsonic.
const (
	ScopeRead      = "dav:read"
	ScopeReadWrite = "dav:read-write"
)

// AuthStatus classifies the outcome of verifying a per-device credential.
type AuthStatus int

const (
	// AuthInvalid means no matching credential was found for the account.
	// Callers record a failure against LoginGuard.
	AuthInvalid AuthStatus = iota
	// AuthValid means an active WebDAV-scoped credential matched.
	AuthValid
	// AuthRevoked means the secret matched a credential revoked within the
	// 90-day grace window. Callers return 401 without penalizing LoginGuard
	// so a stale laptop or phone mount cannot lock its owner out of the app.
	AuthRevoked
)

// VerifiedCredential is the result of CredentialVerifier.Verify.
type VerifiedCredential struct {
	UserID   int64
	Username string
	Scope    string
	Status   AuthStatus
}

// CredentialVerifier verifies a per-device password presented over HTTP Basic
// on /dav/. It matches the shared device credential store interface described
// in docs/design/webdav.md, docs/design/opds-catalog.md, and
// docs/design/opensubsonic.md.
//
// Implementations must never accept raw account passwords, Argon2id auth keys,
// session tokens, or credentials scoped only to other protocols (such as
// books:opds or music:subsonic).
type CredentialVerifier interface {
	Verify(ctx context.Context, username, secret string) (VerifiedCredential, error)
}

// NormalizeDeviceSecret strips hyphens and whitespace from a grouped
// per-device password and lowercases ASCII letters so callers and tests
// compare user-entered secrets consistently.
func NormalizeDeviceSecret(raw string) string {
	var b strings.Builder
	b.Grow(len(raw))
	for _, r := range raw {
		if r == '-' || unicode.IsSpace(r) {
			continue
		}
		if r >= 'A' && r <= 'Z' {
			r += 'a' - 'A'
		}
		b.WriteRune(r)
	}
	return b.String()
}

func isValidDAVScope(scope string) bool {
	return scope == ScopeRead || scope == ScopeReadWrite || scope == "read" || scope == "read-write"
}

func isWriteDAVScope(scope string) bool {
	return scope == ScopeReadWrite || scope == "read-write"
}
