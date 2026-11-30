package photoutil

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"log"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// MaxKnownHashes is the most hashes one [KnownHashes] call may ask about.
const MaxKnownHashes = 1000

// ErrInvalidHashes is returned by [KnownHashes] for more than
// [MaxKnownHashes] hashes, or one that is not a SHA-256 in lowercase hex.
var ErrInvalidHashes = errors.New("invalid hashes")

// KnownHashesParams names the content hashes a caller asks about.
type KnownHashesParams struct {
	// Ctx bounds the database reads.
	Ctx context.Context
	// Queries reads the stored content hashes.
	Queries db.Querier
	// Hashes are SHA-256 content hashes, each 64 lowercase hex characters,
	// at most [MaxKnownHashes] of them.
	Hashes []string
	// Access decides which photos count: a hash stored only for a photo the
	// caller cannot read is not known to them.
	Access accessutil.Access
	// Exists reports whether a photo is still on disk. A photo that is not
	// does not count and its hashes are dropped. Nil treats every photo as
	// present.
	Exists func(serial, relPath string) bool
}

// KnownHashesResult is the subset of the hashes asked about that is known.
type KnownHashesResult struct {
	// Known lists each known hash once, in the order it was first asked.
	Known []string
}

// KnownHashes reports which of the given content hashes belong to a photo the
// caller can read (#4161). A phone asks before backing up, so it can skip the
// photos the Quark already holds.
//
// It reads the hashes [StorePhotoHashes] stored, so only a photo hashed so
// far can match: a hash left out means "not known yet", not "not on the
// Quark". A hash is never known through a photo in the trash, one no longer
// on disk, or one the caller cannot read, so the answer tells an account
// nothing about what another holds.
func KnownHashes(params KnownHashesParams) (KnownHashesResult, error) {
	if len(params.Hashes) > MaxKnownHashes {
		return KnownHashesResult{}, fmt.Errorf("%w: at most %d hashes in one request, got %d",
			ErrInvalidHashes, MaxKnownHashes, len(params.Hashes))
	}
	for _, hash := range params.Hashes {
		if !isSHA256Hex(hash) {
			return KnownHashesResult{}, fmt.Errorf("%w: each hash must be 64 lowercase hex characters", ErrInvalidHashes)
		}
	}

	known := []string{}
	asked := map[string]bool{}
	for _, hash := range params.Hashes {
		if asked[hash] {
			continue
		}
		asked[hash] = true
		// One query per hash: an IN-list over a parameter has no form both
		// engines accept (see ListPhotosByContentHash).
		rows, err := params.Queries.ListPhotosByContentHash(params.Ctx, sql.NullString{String: hash, Valid: true})
		if err != nil {
			return KnownHashesResult{}, fmt.Errorf("failed to look up content hash: %w", err)
		}
		for _, row := range rows {
			if storageutil.IsTrashPath(row.RelPath) ||
				!params.Access.Check(row.DeviceSerial, row.RelPath, accessutil.Read).Readable {
				continue
			}
			if params.Exists != nil && !params.Exists(row.DeviceSerial, row.RelPath) {
				if err := params.Queries.DeletePhotoHash(params.Ctx, db.DeletePhotoHashParams(row)); err != nil {
					log.Printf("quark: known hashes: drop hashes of missing %q (serial=%q): %v",
						row.RelPath, row.DeviceSerial, err)
				}
				continue
			}
			known = append(known, hash)
			break
		}
	}
	return KnownHashesResult{Known: known}, nil
}

// isSHA256Hex reports whether s is a SHA-256 written as 64 lowercase hex
// characters, the spelling [StorePhotoHashes] stores.
func isSHA256Hex(s string) bool {
	if len(s) != hex.EncodedLen(sha256.Size) {
		return false
	}
	for _, c := range s {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}
