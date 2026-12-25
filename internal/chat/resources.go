package chat

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"database/sql"
	"encoding/binary"
	"errors"
	"net/http"
	"slices"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"golang.org/x/crypto/blake2b"
)

// Channel resources (#5537) keep a channel's standing links to the household's
// own files — docs, sheets, folders, files, and shared photo albums — one tap
// away at the top of the channel. Each resource's reference and display label
// stay sealed on the client under a channel key version, so the Quark stores
// zero plaintext paths or titles, and Files/Photos access is enforced
// independently when a reader opens the item.

const (
	// MaxResourcesPerChannel caps how many standing resources one channel may
	// hold at once (#5537).
	MaxResourcesPerChannel = 25

	// MaxResourceCiphertextBytes caps one resource's XChaCha20-Poly1305
	// ciphertext (encrypted payload + 16-byte tag, excluding the 24-byte nonce).
	MaxResourceCiphertextBytes = 8 << 10

	// MinResourceCiphertextBytes is XChaCha20-Poly1305's 16-byte authentication
	// tag plus at least one byte of encrypted payload.
	MinResourceCiphertextBytes = 16 + 1

	// MaxResourceRequestBytes caps an add-resource request's JSON body.
	MaxResourceRequestBytes = 16 << 10
)

var (
	// ErrResourceLimitReached reports attaching a 26th resource in a channel.
	ErrResourceLimitReached error = serverutil.NewHttpError(
		http.StatusConflict,
		"This channel already has 25 resources. Remove one to add another.",
	)
	// ErrResourceTooLarge reports a resource ciphertext over
	// MaxResourceCiphertextBytes.
	ErrResourceTooLarge error = serverutil.NewHttpError(
		http.StatusRequestEntityTooLarge,
		"a channel resource can be at most 8 KiB once encrypted",
	)
	// ErrInvalidResource reports a resource with a bad nonce, ciphertext size,
	// or unknown key version.
	ErrInvalidResource error = serverutil.NewHttpError(
		http.StatusBadRequest,
		"a channel resource needs a 24-byte nonce and ciphertext under one of the channel's key versions",
	)
	// ErrInvalidResourceSignature reports an Ed25519 signature or signing key
	// that does not match the caller's published signing key for the channel.
	ErrInvalidResourceSignature error = serverutil.NewHttpError(
		http.StatusBadRequest,
		"a channel resource signature must verify against your published signing key for this channel",
	)
	// ErrDuplicateResource reports reusing a nonce under the same channel and
	// key version.
	ErrDuplicateResource error = serverutil.NewHttpError(
		http.StatusConflict,
		"this channel already has a resource with that nonce; encrypt it again to attach it",
	)
	// ErrResourceNotFound reports a resource ID that does not exist in the
	// channel.
	ErrResourceNotFound error = serverutil.NewHttpError(
		http.StatusNotFound,
		"no resource has that id in this channel",
	)
)

// ChannelResource is one sealed standing resource attached to a channel
// (#5537). Byte fields travel as base64.
type ChannelResource struct {
	ID        int64 `json:"id"`
	ChannelID int64 `json:"channelId"`
	// AddedBy is the account that attached the resource (or its pseudonym in
	// an anonymous channel); absent once that account is deleted.
	AddedBy int64 `json:"addedBy,omitempty"`
	// AddedByName is the attacher's username (or alias in an anonymous
	// channel); absent once that account is deleted.
	AddedByName   string    `json:"addedByName,omitempty"`
	KeyVersion    int64     `json:"keyVersion"`
	Ciphertext    []byte    `json:"ciphertext"`
	Nonce         []byte    `json:"nonce"`
	Signature     []byte    `json:"signature,omitempty"`
	SigningPubKey []byte    `json:"signingPubKey,omitempty"`
	CreatedAt     time.Time `json:"createdAt"`
}

// ResourceSignMessage is the canonical byte sequence a channel resource's
// Ed25519 signature covers (#5537):
//
//	"quark-chat-resource-v1" 0x00 || be64(channelId) || be64(keyVersion) ||
//	nonce || BLAKE2b-256(ciphertext)
//
// It matches ChatCrypto.resourceSignMessage in the Flutter client byte for
// byte.
func ResourceSignMessage(channelID, keyVersion int64, nonce, ciphertext []byte) []byte {
	msg := append([]byte("quark-chat-resource-v1"), 0)
	for _, n := range []int64{channelID, keyVersion} {
		msg = binary.BigEndian.AppendUint64(msg, uint64(n))
	}
	msg = append(msg, nonce...)
	sum := blake2b.Sum256(ciphertext)
	return append(msg, sum[:]...)
}

// ListResourcesParams lists a channel's standing resources.
type ListResourcesParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Principal accessutil.Principal
	ChannelID int64
}

// ListResourcesResult is a channel's standing resources, most recently
// attached first, capped at MaxResourcesPerChannel.
type ListResourcesResult struct {
	Resources    []ChannelResource `json:"resources"`
	MaxResources int64             `json:"maxResources"`
}

// ListResources returns a channel's standing resources, most recently attached
// first, for any holder of read_messages (#5537). Anyone without read_messages
// gets ErrChannelNotFound, delegated managers and non-member admins included.
func ListResources(params ListResourcesParams) (ListResourcesResult, error) {
	if params.Database == nil {
		return ListResourcesResult{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if _, err := memberPerms(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return ListResourcesResult{}, err
	}
	rows, err := queries.ListChatChannelResources(params.Ctx, params.ChannelID)
	if err != nil {
		return ListResourcesResult{}, err
	}
	p, err := loadPseudonyms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return ListResourcesResult{}, err
	}
	result := ListResourcesResult{
		Resources:    make([]ChannelResource, 0, len(rows)),
		MaxResources: MaxResourcesPerChannel,
	}
	for _, row := range rows {
		result.Resources = append(result.Resources, resourceFromRow(
			row.ID, row.ChannelID, row.AddedBy, row.AddedByName,
			row.KeyVersion, row.Ciphertext, row.Nonce, row.Signature, row.SigningPubKey,
			row.CreatedAt, p,
		))
	}
	return result, p.done()
}

// AddResourceParams attaches a sealed standing resource to a channel.
type AddResourceParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_resources_changed. Nil skips it.
	EventBus      *eventbus.Bus
	Principal     accessutil.Principal
	ChannelID     int64
	KeyVersion    int64
	Ciphertext    []byte
	Nonce         []byte
	Signature     []byte
	SigningPubKey []byte
}

// AddResource attaches a sealed standing resource to a channel (#5537). Needs
// read_messages alongside manage_channel (or an admin who reads a non-DM
// channel): readers without manage_channel get ErrForbidden (403), and anyone
// without read_messages gets ErrChannelNotFound (404), non-member admins and
// delegated managers included. At MaxResourcesPerChannel resources, adding
// another fails with ErrResourceLimitReached (409).
func AddResource(params AddResourceParams) (ChannelResource, error) {
	if len(params.Ciphertext) > MaxResourceCiphertextBytes {
		return ChannelResource{}, ErrResourceTooLarge
	}
	if len(params.Nonce) != NonceBytes || len(params.Ciphertext) < MinResourceCiphertextBytes || params.KeyVersion < 1 {
		return ChannelResource{}, ErrInvalidResource
	}
	if params.Database == nil {
		return ChannelResource{}, accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	channel, err := requireResourceManager(params.Ctx, queries, params.Principal, params.ChannelID)
	if err != nil {
		return ChannelResource{}, err
	}
	versions, err := queries.ListChatChannelKeys(params.Ctx, params.ChannelID)
	if err != nil {
		return ChannelResource{}, err
	}
	if !slices.ContainsFunc(versions, func(k db.ChatChannelKey) bool { return k.Version == params.KeyVersion }) {
		return ChannelResource{}, ErrInvalidResource
	}
	p, err := loadPseudonyms(params.Ctx, queries, channel.ID)
	if err != nil {
		return ChannelResource{}, err
	}
	sig, signPubKey, err := validateResourceSignature(
		params.Ctx, queries, params.Principal, p,
		params.ChannelID, params.KeyVersion, params.Nonce, params.Ciphertext,
		params.Signature, params.SigningPubKey,
	)
	if err != nil {
		return ChannelResource{}, err
	}

	var row db.GetChatChannelResourceRow
	err = db.InTx(params.Ctx, params.Database.Db, func(tx db.Querier) error {
		if _, err := tx.LockChatChannelForPins(params.Ctx, params.ChannelID); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrChannelNotFound
			}
			return err
		}
		count, err := tx.CountChatChannelResources(params.Ctx, params.ChannelID)
		if err != nil {
			return err
		}
		if count >= MaxResourcesPerChannel {
			return ErrResourceLimitReached
		}
		id, err := tx.CreateChatChannelResource(params.Ctx, db.CreateChatChannelResourceParams{
			ChannelID:     params.ChannelID,
			AddedBy:       sql.NullInt64{Int64: params.Principal.UserID, Valid: params.Principal.UserID != 0},
			KeyVersion:    params.KeyVersion,
			Ciphertext:    params.Ciphertext,
			Nonce:         params.Nonce,
			Signature:     sig,
			SigningPubKey: signPubKey,
		})
		if err != nil {
			return err
		}
		row, err = tx.GetChatChannelResource(params.Ctx, db.GetChatChannelResourceParams{
			ChannelID: params.ChannelID,
			ID:        id,
		})
		return err
	})
	if sqlutil.IsUniqueConstraintErr(err) {
		return ChannelResource{}, ErrDuplicateResource
	}
	if err != nil {
		return ChannelResource{}, err
	}
	resource := resourceFromRow(
		row.ID, row.ChannelID, row.AddedBy, row.AddedByName,
		row.KeyVersion, row.Ciphertext, row.Nonce, row.Signature, row.SigningPubKey,
		row.CreatedAt, p,
	)
	if err := p.done(); err != nil {
		return ChannelResource{}, err
	}
	if err := publishResourcesChanged(params.Ctx, queries, params.EventBus, params.ChannelID, resource.ID, true); err != nil {
		return ChannelResource{}, err
	}
	return resource, nil
}

// RemoveResourceParams removes a standing resource link from a channel.
type RemoveResourceParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// EventBus hears chat_resources_changed. Nil skips it.
	EventBus   *eventbus.Bus
	Principal  accessutil.Principal
	ChannelID  int64
	ResourceID int64
}

// RemoveResource deletes a standing resource link from its channel (#5537)
// without touching any underlying file, folder, or album. Permission checks
// match AddResource.
func RemoveResource(params RemoveResourceParams) error {
	if params.Database == nil {
		return accessutil.ErrNoDatabase
	}
	queries := params.Database.Queries
	if _, err := requireResourceManager(params.Ctx, queries, params.Principal, params.ChannelID); err != nil {
		return err
	}
	if params.ResourceID <= 0 {
		return ErrResourceNotFound
	}
	deleted, err := queries.DeleteChatChannelResource(params.Ctx, db.DeleteChatChannelResourceParams{
		ChannelID: params.ChannelID,
		ID:        params.ResourceID,
	})
	if err != nil {
		return err
	}
	if deleted == 0 {
		return ErrResourceNotFound
	}
	return publishResourcesChanged(params.Ctx, queries, params.EventBus, params.ChannelID, params.ResourceID, false)
}

func requireResourceManager(
	ctx context.Context,
	queries db.Querier,
	principal accessutil.Principal,
	channelID int64,
) (db.ChatChannel, error) {
	perms, err := memberPerms(ctx, queries, principal, channelID)
	if err != nil {
		return db.ChatChannel{}, err
	}
	channel, err := queries.GetChatChannel(ctx, channelID)
	if errors.Is(err, sql.ErrNoRows) {
		return db.ChatChannel{}, ErrChannelNotFound
	}
	if err != nil {
		return db.ChatChannel{}, err
	}
	if !perms.Has(PermManageChannel) && (!principal.IsAdmin || channel.Kind == KindDirect) {
		return db.ChatChannel{}, ErrForbidden
	}
	return channel, nil
}

func validateResourceSignature(
	ctx context.Context,
	queries db.Querier,
	principal accessutil.Principal,
	p *pseudonyms,
	channelID, keyVersion int64,
	nonce, ciphertext, signature, signingPubKey []byte,
) ([]byte, []byte, error) {
	if len(signature) == 0 && len(signingPubKey) == 0 {
		return nil, nil, nil
	}
	if len(signature) != ed25519.SignatureSize {
		return nil, nil, ErrInvalidResourceSignature
	}
	callerSignKey, _, err := callerKeys(ctx, queries, principal, p)
	if errors.Is(err, ErrKeysNotFound) {
		return nil, nil, ErrInvalidResourceSignature
	}
	if err != nil {
		return nil, nil, err
	}
	if len(callerSignKey) != ed25519.PublicKeySize {
		return nil, nil, ErrInvalidResourceSignature
	}
	if len(signingPubKey) > 0 && !bytes.Equal(signingPubKey, callerSignKey) {
		return nil, nil, ErrInvalidResourceSignature
	}
	if !ed25519.Verify(callerSignKey, ResourceSignMessage(channelID, keyVersion, nonce, ciphertext), signature) {
		return nil, nil, ErrInvalidResourceSignature
	}
	return signature, callerSignKey, nil
}

func resourceFromRow(
	id, channelID int64,
	addedBy sql.NullInt64,
	addedByName string,
	keyVersion int64,
	ciphertext, nonce, signature, signingPubKey []byte,
	createdAt time.Time,
	p *pseudonyms,
) ChannelResource {
	var byID int64
	var byName string
	if addedBy.Valid {
		if p != nil {
			byID = p.id(addedBy.Int64)
			byName = p.alias(addedBy.Int64)
		} else {
			byID = addedBy.Int64
			byName = addedByName
		}
	}
	return ChannelResource{
		ID:            id,
		ChannelID:     channelID,
		AddedBy:       byID,
		AddedByName:   byName,
		KeyVersion:    keyVersion,
		Ciphertext:    ciphertext,
		Nonce:         nonce,
		Signature:     signature,
		SigningPubKey: signingPubKey,
		CreatedAt:     createdAt,
	}
}

func publishResourcesChanged(
	ctx context.Context,
	queries db.Querier,
	bus *eventbus.Bus,
	channelID, resourceID int64,
	added bool,
) error {
	if bus == nil {
		return nil
	}
	audience, err := readers(ctx, queries, channelID)
	if err != nil {
		return err
	}
	bus.Publish(eventbus.Event{
		Kind: eventbus.EventChatResourcesChanged,
		Data: eventbus.ChatResourcesChanged{
			ChannelID:  channelID,
			ResourceID: resourceID,
			Added:      added,
			Audience:   audience,
		},
	})
	return nil
}
