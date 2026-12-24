package vault

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/binary"
	"errors"
	"net/http"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Limits for authenticated vault manifests and atomic commits (#3617, #3703).
const (
	// MaxManifestBytes caps a stored binary manifest at 1 MiB (covering over
	// 26,000 items at 92 + 40*n bytes).
	MaxManifestBytes = 1 << 20
	// MaxCommitRequestBytes caps one POST /api/v0/vault/commit request body.
	MaxCommitRequestBytes = 16 << 20
	// MaxCommitOps caps the combined number of put and delete operations in a
	// single commit so large imports commit in bounded batches.
	MaxCommitOps = 250
	// MaxSafeItemID is 2^53 - 1 (Number.MAX_SAFE_INTEGER), so every random
	// per-account item ID stays an exact JSON number in JavaScript and Dart
	// Web without breaking the browser extension contract.
	MaxSafeItemID int64 = (1 << 53) - 1
)

// Sentinel errors for vault integrity manifest and atomic commit routes.
var (
	// ErrInvalidManifest reports a missing, oversized, or malformed manifest
	// payload or negative expectedCounter.
	ErrInvalidManifest error = serverutil.NewHttpError(http.StatusBadRequest, "vault manifest has the wrong size or shape")
	// ErrInvalidItemID reports an item ID outside [1, MaxSafeItemID].
	ErrInvalidItemID error = serverutil.NewHttpError(http.StatusBadRequest, "vault item id is out of range")
	// ErrItemIDExists reports an explicit create ID that already belongs to
	// this account.
	ErrItemIDExists error = serverutil.NewHttpError(http.StatusConflict, "vault item id already exists")
	// ErrCommitConflict reports a compare-and-swap counter mismatch on
	// POST /api/v0/vault/commit because another device committed first.
	ErrCommitConflict error = serverutil.NewHttpError(http.StatusConflict, "vault changed on another device")
	// ErrTooManyCommitOps reports a commit exceeding MaxCommitOps changes.
	ErrTooManyCommitOps error = serverutil.NewHttpError(http.StatusBadRequest, "vault commit has too many changes")
	// ErrDuplicateCommitID reports a commit naming the same item ID more than
	// once across put and delete.
	ErrDuplicateCommitID error = serverutil.NewHttpError(http.StatusBadRequest, "vault commit names the same item more than once")
)

// State is the snapshot returned by GET /api/v0/vault/state: the account's
// opaque manifest, its plaintext compare-and-swap counter, and every stored
// item read inside one repeatable-read transaction.
type State struct {
	Counter  int64  `json:"counter"`
	Manifest []byte `json:"manifest"`
	Items    []Item `json:"items"`
}

// CommitItem is one encrypted item to insert or replace inside CommitRequest.
type CommitItem struct {
	ID int64 `json:"id"`
	ItemFields
}

// CommitRequest is the body of POST /api/v0/vault/commit.
type CommitRequest struct {
	ExpectedCounter int64        `json:"expectedCounter"`
	Manifest        []byte       `json:"manifest"`
	Put             []CommitItem `json:"put,omitempty"`
	Delete          []int64      `json:"delete,omitempty"`
}

// CommitResult is returned by POST /api/v0/vault/commit on success.
type CommitResult struct {
	Counter int64 `json:"counter"`
}

// CommitConflictError wraps ErrCommitConflict and carries the server's current
// manifest counter so the client knows another write landed first.
type CommitConflictError struct {
	Counter int64
}

// Error returns the plain conflict message.
func (e CommitConflictError) Error() string {
	return ErrCommitConflict.Error()
}

// Unwrap lets errors.Is match ErrCommitConflict.
func (e CommitConflictError) Unwrap() error {
	return ErrCommitConflict
}

// ValidItemID reports whether id is a positive safe JSON integer.
func ValidItemID(id int64) bool {
	return id >= 1 && id <= MaxSafeItemID
}

// ValidateManifest checks that a submitted manifest is non-empty and within
// MaxManifestBytes. The Quark treats manifest bytes as opaque and never
// interprets or verifies their MAC.
func ValidateManifest(manifest []byte) error {
	if len(manifest) == 0 || len(manifest) > MaxManifestBytes {
		return ErrInvalidManifest
	}
	return nil
}

// RandomItemID draws a cryptographically random item ID in [1, MaxSafeItemID].
func RandomItemID() (int64, error) {
	var buf [8]byte
	for {
		if _, err := rand.Read(buf[:]); err != nil {
			return 0, err
		}
		id := int64(binary.BigEndian.Uint64(buf[:]) & uint64(MaxSafeItemID))
		if id > 0 {
			return id, nil
		}
	}
}

// GetState reads the caller's vault key manifest metadata and every stored item
// in a single REPEATABLE READ snapshot transaction, or returns ErrKeyNotFound
// when the account has no vault yet.
func GetState(ctx context.Context, database *db.DatabaseSqlc, userID int64) (State, error) {
	tx, err := database.Db.BeginTx(ctx, &sql.TxOptions{
		Isolation: sql.LevelRepeatableRead,
		ReadOnly:  true,
	})
	if err != nil {
		return State{}, err
	}
	defer func() { _ = tx.Rollback() }()

	q := db.New(tx)
	keyRow, err := q.GetVaultKey(ctx, userID)
	if err != nil {
		return State{}, notFound(err, ErrKeyNotFound)
	}
	rows, err := q.ListVaultItems(ctx, userID)
	if err != nil {
		return State{}, err
	}
	items := make([]Item, 0, len(rows))
	for _, row := range rows {
		items = append(items, itemFromRow(row))
	}
	if err := tx.Commit(); err != nil {
		return State{}, err
	}
	return State{
		Counter:  keyRow.ManifestCounter,
		Manifest: keyRow.Manifest,
		Items:    items,
	}, nil
}

// Commit validates req, checks expectedCounter against the caller's locked
// vault_keys row, applies all puts and deletes, and stores the new manifest in
// one transaction. It returns the new counter and the single affected item ID
// (or 0 when multiple or zero items changed) for EventVaultChanged.
func Commit(ctx context.Context, database *db.DatabaseSqlc, userID int64, req CommitRequest) (CommitResult, int64, error) {
	if req.ExpectedCounter < 0 {
		return CommitResult{}, 0, ErrInvalidManifest
	}
	if err := ValidateManifest(req.Manifest); err != nil {
		return CommitResult{}, 0, err
	}
	totalOps := len(req.Put) + len(req.Delete)
	if totalOps > MaxCommitOps {
		return CommitResult{}, 0, ErrTooManyCommitOps
	}

	seen := make(map[int64]struct{}, totalOps)
	var singleItemID int64
	for _, item := range req.Put {
		if !ValidItemID(item.ID) {
			return CommitResult{}, 0, ErrInvalidItemID
		}
		if err := ValidateItem(item.ItemFields); err != nil {
			return CommitResult{}, 0, err
		}
		if _, dup := seen[item.ID]; dup {
			return CommitResult{}, 0, ErrDuplicateCommitID
		}
		seen[item.ID] = struct{}{}
		singleItemID = item.ID
	}
	for _, id := range req.Delete {
		if !ValidItemID(id) {
			return CommitResult{}, 0, ErrInvalidItemID
		}
		if _, dup := seen[id]; dup {
			return CommitResult{}, 0, ErrDuplicateCommitID
		}
		seen[id] = struct{}{}
		singleItemID = id
	}
	if totalOps != 1 {
		singleItemID = 0
	}

	nextCounter := req.ExpectedCounter + 1
	err := db.InTx(ctx, database.Db, func(q db.Querier) error {
		keyRow, err := q.GetVaultKeyForUpdate(ctx, userID)
		if err != nil {
			return notFound(err, ErrKeyNotFound)
		}
		if keyRow.ManifestCounter != req.ExpectedCounter {
			return CommitConflictError{Counter: keyRow.ManifestCounter}
		}
		for _, item := range req.Put {
			if _, err := q.UpsertVaultItem(ctx, db.UpsertVaultItemParams{
				ID:            item.ID,
				UserID:        userID,
				Ciphertext:    item.Ciphertext,
				Nonce:         item.Nonce,
				FormatVersion: item.FormatVersion,
			}); err != nil {
				return err
			}
		}
		for _, id := range req.Delete {
			if _, err := q.DeleteVaultItem(ctx, db.DeleteVaultItemParams{
				ID:     id,
				UserID: userID,
			}); err != nil {
				return err
			}
		}
		updated, err := q.UpdateVaultKeyManifest(ctx, db.UpdateVaultKeyManifestParams{
			UserID:          userID,
			Manifest:        req.Manifest,
			ManifestCounter: nextCounter,
		})
		if err != nil {
			return err
		}
		if updated == 0 {
			return ErrKeyNotFound
		}
		return nil
	})
	if err != nil {
		return CommitResult{}, 0, err
	}
	return CommitResult{Counter: nextCounter}, singleItemID, nil
}

// isConflictError extracts CommitConflictError when Commit rejected a stale
// expectedCounter.
func isConflictError(err error) (CommitConflictError, bool) {
	var conflict CommitConflictError
	if errors.As(err, &conflict) {
		return conflict, true
	}
	return CommitConflictError{}, false
}
