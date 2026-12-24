package vault

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"net/http"
	"strings"
	"time"
)

// Sizes a stored vault key and item must keep to. The salts are libsodium's
// crypto_pwhash_SALTBYTES, as chat's are. A wrapped key, a nonce and a
// ciphertext are opaque here, so they are only bounded.
const (
	SaltBytes          = 16
	MaxWrappedKeyBytes = 512
	MaxKdfParamsBytes  = 512
	MaxNonceBytes      = 64
	// MaxKeyRequestBytes bounds a request body carrying a vault key.
	MaxKeyRequestBytes = 8 << 10
	// MaxItemRequestBytes bounds a request body carrying an item. The
	// ciphertext travels as base64, so an item holds about three quarters of
	// it.
	MaxItemRequestBytes = 1 << 20
)

// The Argon2id cost a stored vault key's kdfParams may record (#3648). The
// floor is the app's KdfParams.standard, which every wrap it has made uses,
// so a weaker cost is never stored for the next password change to copy. The
// ceiling keeps an unlock from asking for more than a phone can give.
const (
	minKdfOpsLimit = 3
	maxKdfOpsLimit = 10
	minKdfMemLimit = 64 << 20
	maxKdfMemLimit = 1 << 30
)

// kdfAlgorithms are the app's KdfParams schemes; anything else is refused.
var kdfAlgorithms = map[string]bool{
	"argon2id13":                      true,
	"argon2id13+hkdf-sha256":          true,
	"argon2id13+hkdf-sha256+recovery": true,
}

// Sentinel errors the caller maps onto a status code. Their text is written
// for the app to show.
var (
	// ErrKeyNotFound reports an account with no vault key, which is an
	// account with no vault.
	ErrKeyNotFound error = serverutil.NewHttpError(http.StatusNotFound, "this account has no vault yet")
	// ErrKeyExists reports a second vault key for an account. The key its
	// items are encrypted under is never replaced, only re-wrapped.
	ErrKeyExists error = serverutil.NewHttpError(http.StatusConflict, "this account already has a vault")
	// ErrInvalidKey reports a vault key of the wrong size or shape.
	ErrInvalidKey error = serverutil.NewHttpError(http.StatusBadRequest, "vault key has the wrong size or shape")
	// ErrItemNotFound reports an item id the account has no item behind,
	// another account's included.
	ErrItemNotFound error = serverutil.NewHttpError(http.StatusNotFound, "vault item not found")
	// ErrInvalidItem reports an item of the wrong size or shape.
	ErrInvalidItem error = serverutil.NewHttpError(http.StatusBadRequest, "vault item has the wrong size or shape")
	// ErrPreconditionFailed reports an If-Match header whose entity-tag no
	// longer matches the stored item because another write landed first (#3206).
	ErrPreconditionFailed error = serverutil.NewHttpError(http.StatusPreconditionFailed, "vault item changed since it was last read")
)

// Key is an account's vault key as the Quark stores it: wrapped on the client
// under the login password and, optionally, the recovery phrase, as chat's
// identity is. Byte fields travel as base64.
type Key struct {
	WrappedByPassword []byte `json:"wrappedByPassword"`
	SaltPw            []byte `json:"saltPw"`
	// WrappedByPhrase and SaltRp are both present or both absent.
	WrappedByPhrase []byte `json:"wrappedByPhrase,omitempty"`
	SaltRp          []byte `json:"saltRp,omitempty"`
	// KdfParams is the client's JSON object recording the Argon2id cost.
	KdfParams json.RawMessage `json:"kdfParams"`
	CreatedAt time.Time       `json:"createdAt"`
	UpdatedAt time.Time       `json:"updatedAt"`
}

// ItemFields is what a client sends for an item. Byte fields travel as base64.
type ItemFields struct {
	Ciphertext []byte `json:"ciphertext"`
	Nonce      []byte `json:"nonce"`
	// FormatVersion is the client's version of the plaintext layout, at
	// least 1.
	FormatVersion int64 `json:"formatVersion"`
}

// Item is one of an account's stored items.
type Item struct {
	ID            int64     `json:"id"`
	Ciphertext    []byte    `json:"ciphertext"`
	Nonce         []byte    `json:"nonce"`
	FormatVersion int64     `json:"formatVersion"`
	CreatedAt     time.Time `json:"createdAt"`
	UpdatedAt     time.Time `json:"updatedAt"`
}

// ItemETag returns the strong HTTP entity-tag for an item's stored revision
// (#3206). It hashes only server-stored fields (id, updated_at,
// format_version, nonce, and ciphertext) and changes on every committed write.
func ItemETag(item Item) string {
	h := sha256.New()
	var buf [8]byte
	binary.BigEndian.PutUint64(buf[:], uint64(item.ID))
	h.Write(buf[:])
	binary.BigEndian.PutUint64(buf[:], uint64(item.UpdatedAt.UTC().UnixNano()))
	h.Write(buf[:])
	binary.BigEndian.PutUint64(buf[:], uint64(item.FormatVersion))
	h.Write(buf[:])
	binary.BigEndian.PutUint64(buf[:], uint64(len(item.Nonce)))
	h.Write(buf[:])
	h.Write(item.Nonce)
	binary.BigEndian.PutUint64(buf[:], uint64(len(item.Ciphertext)))
	h.Write(buf[:])
	h.Write(item.Ciphertext)
	return fmt.Sprintf(`"%x"`, h.Sum(nil))
}

// ETagMatches evaluates an RFC 9110 If-Match header against current using
// strong comparison: "*" matches any existing item, weak tags (W/"...")
// never match, and any strong quoted tag equal to current matches (#3206).
func ETagMatches(ifMatch, current string) bool {
	s := strings.TrimSpace(ifMatch)
	if s == "" || current == "" {
		return false
	}
	if s == "*" {
		return true
	}
	for len(s) > 0 {
		s = strings.TrimLeft(s, " \t,")
		if s == "" {
			break
		}
		if strings.HasPrefix(s, "W/") {
			s = skipQuotedToken(s[2:])
			continue
		}
		if s[0] != '"' {
			return false
		}
		end := strings.IndexByte(s[1:], '"')
		if end < 0 {
			return false
		}
		tag := s[:end+2]
		s = strings.TrimLeft(s[end+2:], " \t")
		if len(s) > 0 && s[0] != ',' {
			return false
		}
		if tag == current {
			return true
		}
	}
	return false
}

func skipQuotedToken(s string) string {
	if len(s) == 0 || s[0] != '"' {
		return ""
	}
	end := strings.IndexByte(s[1:], '"')
	if end < 0 {
		return ""
	}
	return s[end+2:]
}

// ValidateKey checks the sizes and shape of a vault key a client sent, so a
// malformed one is refused before anything is stored. Its kdfParams must name
// one of the app's schemes at a cost between the bounds above.
func ValidateKey(key Key) error {
	wrapped := func(b []byte) bool { return len(b) > 0 && len(b) <= MaxWrappedKeyBytes }
	within := func(n *int64, low, high int64) bool { return n != nil && *n >= low && *n <= high }
	// The pointers tell a missing cost from a zero one.
	var params struct {
		Alg      string `json:"alg"`
		OpsLimit *int64 `json:"opsLimit"`
		MemLimit *int64 `json:"memLimit"`
	}
	switch {
	case !wrapped(key.WrappedByPassword), len(key.SaltPw) != SaltBytes,
		(key.WrappedByPhrase == nil) != (key.SaltRp == nil),
		key.WrappedByPhrase != nil && (!wrapped(key.WrappedByPhrase) || len(key.SaltRp) != SaltBytes),
		len(key.KdfParams) > MaxKdfParamsBytes, json.Unmarshal(key.KdfParams, &params) != nil,
		!kdfAlgorithms[params.Alg],
		!within(params.OpsLimit, minKdfOpsLimit, maxKdfOpsLimit),
		!within(params.MemLimit, minKdfMemLimit, maxKdfMemLimit):
		return ErrInvalidKey
	}
	return nil
}

// ValidateItem checks the shape of an item a client sent. The ciphertext's
// size is bounded by the request body, not here.
func ValidateItem(fields ItemFields) error {
	if len(fields.Ciphertext) == 0 || len(fields.Nonce) == 0 || len(fields.Nonce) > MaxNonceBytes || fields.FormatVersion < 1 {
		return ErrInvalidItem
	}
	return nil
}

// GetKeyParams asks for an account's vault key.
type GetKeyParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
}

// GetKeyResult is the account's stored vault key.

// GetKey returns an account's vault key, or ErrKeyNotFound. Serve it only to
// that account, or to a recovery that proved the account's recovery key.
func GetKey(params GetKeyParams) (Key,

	error) {
	row, err := params.Queries.GetVaultKey(params.Ctx, params.UserID)
	if err != nil {
		return Key{},

			notFound(err, ErrKeyNotFound)
	}
	return keyFromRow(row), nil
}

// CreateKeyParams sets an account's vault up with its first key.
type CreateKeyParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	Key     Key
}

// CreateKeyResult is the key as stored.

// CreateKey validates and stores an account's first vault key, or returns
// ErrKeyExists: a client setting the vault up again must not be able to
// replace the key its items are encrypted under.
func CreateKey(params CreateKeyParams) (Key,

	error) {
	if err := ValidateKey(params.Key); err != nil {
		return Key{},

			err
	}
	row, err := params.Queries.CreateVaultKey(params.Ctx, db.CreateVaultKeyParams{
		UserID:            params.UserID,
		WrappedByPassword: params.Key.WrappedByPassword,
		SaltPw:            params.Key.SaltPw,
		WrappedByPhrase:   params.Key.WrappedByPhrase,
		SaltRp:            params.Key.SaltRp,
		KdfParams:         string(params.Key.KdfParams),
	})
	if err != nil {
		return Key{},

			keyExists(err)
	}
	return keyFromRow(row), nil
}

// PutKeyParams stores an account's vault key re-wrapped by a credential
// change. Queries may be a transaction's, so the key moves with the password
// or recovery key that wraps it.
type PutKeyParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	Key     Key
}

// PutKeyResult is empty: the caller already holds what it stored.

// PutKey validates and stores an account's vault key, replacing the wraps of
// the one it has, or storing it as the first when it has none, as chat keys
// are stored at a credential change.
func PutKey(params PutKeyParams) error {
	if err := ValidateKey(params.Key); err != nil {
		return err
	}
	k := params.Key
	updated, err := params.Queries.UpdateVaultKey(params.Ctx, db.UpdateVaultKeyParams{
		UserID:            params.UserID,
		WrappedByPassword: k.WrappedByPassword,
		SaltPw:            k.SaltPw,
		WrappedByPhrase:   k.WrappedByPhrase,
		SaltRp:            k.SaltRp,
		KdfParams:         string(k.KdfParams),
	})
	if err != nil || updated > 0 {
		return err
	}
	_, err = CreateKey(CreateKeyParams{Ctx: params.Ctx, Queries: params.Queries, UserID: params.UserID, Key: k})
	return err
}

// DeleteVaultParams names the account whose vault goes.
type DeleteVaultParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	UserID   int64
}

// DeleteVaultResult is empty.

// DeleteVault removes an account's items and vault key together, so an
// account locked out of its vault can start over. An account with no vault
// is already in that state, which is not an error.
func DeleteVault(params DeleteVaultParams) error {
	err := db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		if err := q.DeleteVaultItems(params.Ctx, params.UserID); err != nil {
			return err
		}
		return q.DeleteVaultKey(params.Ctx, params.UserID)
	})
	return err
}

// ListItemsParams asks for every item of an account.
type ListItemsParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
}

// ListItemsResult is the account's items, oldest first, never nil.
type ListItemsResult struct {
	Items []Item
}

// ListItems returns every item of an account.
func ListItems(params ListItemsParams) (ListItemsResult, error) {
	rows, err := params.Queries.ListVaultItems(params.Ctx, params.UserID)
	if err != nil {
		return ListItemsResult{}, err
	}
	items := make([]Item, 0, len(rows))
	for _, row := range rows {
		items = append(items, itemFromRow(row))
	}
	return ListItemsResult{Items: items}, nil
}

// GetItemParams names one of an account's items.
type GetItemParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	ID      int64
}

// GetItemResult is the item.

// GetItem returns one of an account's items, or ErrItemNotFound.
func GetItem(params GetItemParams) (Item,

	error) {
	row, err := params.Queries.GetVaultItem(params.Ctx, db.GetVaultItemParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return Item{},

			notFound(err, ErrItemNotFound)
	}
	return itemFromRow(row), nil
}

// CreateItemParams adds an item to an account's vault. When ID is nil, a
// cryptographically random safe-integer ID in [1, MaxSafeItemID] is generated
// for this account (#3617, #3703).
type CreateItemParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	UserID   int64
	ID       *int64
	Fields   ItemFields
}

// CreateItemResult is the item as stored.

// CreateItem validates and stores a new item, or returns ErrKeyNotFound when
// the account has no vault: nothing it stored could ever be opened.
func CreateItem(params CreateItemParams) (Item,

	error) {
	if err := ValidateItem(params.Fields); err != nil {
		return Item{},

			err
	}
	if params.ID != nil && !ValidItemID(*params.ID) {
		return Item{}, ErrInvalidItemID
	}

	const maxAttempts = 5
	attempts := 1
	if params.ID == nil {
		attempts = maxAttempts
	}

	var row db.VaultItem
	for range attempts {
		var id int64
		if params.ID != nil {
			id = *params.ID
		} else {
			var err error
			id, err = RandomItemID()
			if err != nil {
				return Item{}, err
			}
		}
		err := db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
			if _, err := q.GetVaultKeyForUpdate(params.Ctx, params.UserID); err != nil {
				return notFound(err, ErrKeyNotFound)
			}
			var err error
			row, err = q.CreateVaultItemWithID(params.Ctx, db.CreateVaultItemWithIDParams{
				ID:            id,
				UserID:        params.UserID,
				Ciphertext:    params.Fields.Ciphertext,
				Nonce:         params.Fields.Nonce,
				FormatVersion: params.Fields.FormatVersion,
			})
			if err != nil {
				return err
			}
			return q.ClearVaultKeyManifest(params.Ctx, params.UserID)
		})
		if err == nil {
			return itemFromRow(row), nil
		}
		if sqlutil.IsUniqueConstraintErr(err) {
			if params.ID != nil {
				return Item{}, ErrItemIDExists
			}
			continue
		}
		return Item{}, err
	}
	return Item{}, ErrItemIDExists
}

// UpdateItemParams replaces one of an account's items. When IfMatch is
// non-empty, UpdateItem locks the row and applies the update only if the
// stored item's current ETag satisfies IfMatch, returning
// ErrPreconditionFailed otherwise (#3206).
type UpdateItemParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	UserID   int64
	ID       int64
	Fields   ItemFields
	IfMatch  string
}

// UpdateItem validates and replaces one of an account's items, or returns
// ErrItemNotFound. When params.IfMatch is non-empty, the check and update run
// atomically under a row lock and return ErrPreconditionFailed if another
// write changed the item first.
func UpdateItem(params UpdateItemParams) (Item, error) {
	if err := ValidateItem(params.Fields); err != nil {
		return Item{}, err
	}
	ifMatch := strings.TrimSpace(params.IfMatch)
	var updated db.VaultItem
	err := db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		if ifMatch != "" {
			current, err := q.GetVaultItemForUpdate(params.Ctx, db.GetVaultItemForUpdateParams{
				ID:     params.ID,
				UserID: params.UserID,
			})
			if err != nil {
				return notFound(err, ErrItemNotFound)
			}
			if !ETagMatches(ifMatch, ItemETag(itemFromRow(current))) {
				return ErrPreconditionFailed
			}
		}
		var err error
		updated, err = q.UpdateVaultItem(params.Ctx, db.UpdateVaultItemParams{
			ID:            params.ID,
			UserID:        params.UserID,
			Ciphertext:    params.Fields.Ciphertext,
			Nonce:         params.Fields.Nonce,
			FormatVersion: params.Fields.FormatVersion,
		})
		if err != nil {
			return notFound(err, ErrItemNotFound)
		}
		return q.ClearVaultKeyManifest(params.Ctx, params.UserID)
	})
	if err != nil {
		return Item{}, err
	}
	return itemFromRow(updated), nil
}

// DeleteItemParams names one of an account's items.
type DeleteItemParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	ID      int64
}

// DeleteItemResult is empty.

// DeleteItem removes one of an account's items, or returns ErrItemNotFound.
func DeleteItem(params DeleteItemParams) error {
	deleted, err := params.Queries.DeleteVaultItem(params.Ctx, db.DeleteVaultItemParams{ID: params.ID, UserID: params.UserID})
	if err != nil {
		return err
	}
	if deleted == 0 {
		return ErrItemNotFound
	}
	return params.Queries.ClearVaultKeyManifest(params.Ctx, params.UserID)
}

// PublishChangedParams names whose vault changed, and which item.
type PublishChangedParams struct {
	EventBus *eventbus.Bus
	UserID   int64
	// ItemID is the item changed, or 0 for the key or the whole vault.
	ItemID int64
}

// PublishChanged tells the account's other sessions that its vault changed.
// Call it once the change has committed. A nil bus publishes nothing.
func PublishChanged(params PublishChangedParams) {
	if params.EventBus == nil {
		return
	}
	params.EventBus.Publish(eventbus.Event{
		Kind: eventbus.EventVaultChanged,
		Data: eventbus.VaultChanged{ItemID: params.ItemID, UserID: params.UserID},
	})
}

// keyFromRow maps a vault_keys row to the Key the API serves.
func keyFromRow(row db.VaultKey) Key {
	return Key{
		WrappedByPassword: row.WrappedByPassword,
		SaltPw:            row.SaltPw,
		WrappedByPhrase:   row.WrappedByPhrase,
		SaltRp:            row.SaltRp,
		KdfParams:         json.RawMessage(row.KdfParams),
		CreatedAt:         row.CreatedAt,
		UpdatedAt:         row.UpdatedAt,
	}
}

// itemFromRow maps a vault_items row to the Item the API serves.
func itemFromRow(row db.VaultItem) Item {
	return Item{
		ID:            row.ID,
		Ciphertext:    row.Ciphertext,
		Nonce:         row.Nonce,
		FormatVersion: row.FormatVersion,
		CreatedAt:     row.CreatedAt,
		UpdatedAt:     row.UpdatedAt,
	}
}

// notFound turns a query's sql.ErrNoRows into sentinel and passes any other
// error through.
func notFound(err, sentinel error) error {
	if errors.Is(err, sql.ErrNoRows) {
		return sentinel
	}
	return err
}

// keyExists turns a unique violation on vault_keys into ErrKeyExists and
// passes any other error through.
func keyExists(err error) error {
	if sqlutil.IsUniqueConstraintErr(err) {
		return ErrKeyExists
	}
	return err
}
