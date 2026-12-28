package chat_test

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
)

// The states an app or server from before #5244 leaves behind, and the first
// publish of the X-Wing key over them.

// dropKem forgets name's stored X-Wing key, as a key stored before #5244 has
// none.
func (f fixture) dropKem(t *testing.T, name string) {
	t.Helper()
	if _, err := f.database.Db.Exec(`UPDATE user_chat_keys SET kem_public_key = NULL WHERE user_id = $1`, f.users[name]); err != nil {
		t.Fatal(err)
	}
}

// TestPutKeys_FirstKemPublishIsTheSameIdentity checks that publishing the
// X-Wing key over keys stored without one, box and signing keys unchanged,
// keeps the account's grants and its keys in anonymous channels.
func TestPutKeys_FirstKemPublishIsTheSameIdentity(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	f.publishKeys(t, "bob")
	general := f.general(t)
	if _, err := f.createVersion("bob", general.ID, 1); err != nil {
		t.Fatal(err)
	}
	room, err := chat.CreateChannel(chat.CreateChannelParams{
		Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"), Name: "masks", Anonymous: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.putChannelKeys("bob", room.ID, 'B'); err != nil {
		t.Fatal(err)
	}
	f.dropKem(t, "bob")

	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: f.database.Queries, UserID: f.users["bob"], Keys: sampleKeys(f.fills["bob"])}); err != nil {
		t.Fatal(err)
	}
	if grants := f.channelKeys(t, "bob", general.ID).Grants; len(grants) != 1 {
		t.Errorf("bob's grants after his first KEM publish = %+v, want his own kept", grants)
	}
	var kept int
	if err := f.database.Db.QueryRow(`SELECT COUNT(*) FROM chat_channel_pseudonyms WHERE user_id = $1 AND box_public_key IS NOT NULL`, f.users["bob"]).Scan(&kept); err != nil {
		t.Fatal(err)
	}
	if kept != 1 {
		t.Errorf("bob's channel keys after his first KEM publish: %d rows kept, want 1", kept)
	}

	// A different X-Wing key over one stored is a new identity again.
	replacement := sampleKeys(f.fills["bob"])
	replacement.KemPublicKey = sealed(0xee, chat.KemPublicKeyBytes)
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: f.database.Queries, UserID: f.users["bob"], Keys: replacement}); err != nil {
		t.Fatal(err)
	}
	if grants := f.channelKeys(t, "bob", general.ID).Grants; len(grants) != 0 {
		t.Errorf("bob's grants after a new KEM key = %+v, want none", grants)
	}
}

// TestPutKeys_MissingKemKeepsTheStoredOne checks keys sent without an X-Wing
// key, as an app from before #5244 sends them when it changes the password
// or recovers, keep the stored one when the box key is the stored one, and
// are refused otherwise.
func TestPutKeys_MissingKemKeepsTheStoredOne(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	q := f.database.Queries
	old := sampleKeys(1)
	old.KemPublicKey = nil
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"], Keys: old}); !errors.Is(err, chat.ErrInvalidKeys) {
		t.Fatalf("a first identity without a KEM key = %v, want ErrInvalidKeys", err)
	}
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"], Keys: sampleKeys(1)}); err != nil {
		t.Fatal(err)
	}
	rewrapped := sampleKeys(1)
	rewrapped.KemPublicKey = nil
	rewrapped.WrappedByPassword = sealed(7, 104)
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"], Keys: rewrapped}); err != nil {
		t.Fatalf("a re-wrap without a KEM key: %v", err)
	}
	got, err := chat.GetKeys(chat.GetKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"]})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got.Keys.KemPublicKey, sampleKeys(1).KemPublicKey) || !bytes.Equal(got.Keys.WrappedByPassword, rewrapped.WrappedByPassword) {
		t.Errorf("after a re-wrap without a KEM key = %+v, want the new wrap and the stored KEM key", got.Keys)
	}
	other := sampleKeys(2)
	other.KemPublicKey = nil
	if _, err := chat.PutKeys(chat.PutKeysParams{Ctx: ctx, Queries: q, UserID: f.users["bob"], Keys: other}); !errors.Is(err, chat.ErrInvalidKeys) {
		t.Errorf("a new box key without a KEM key = %v, want ErrInvalidKeys", err)
	}
}

// TestUpsertUserChatKeys_NullKemKeepsTheStoredOne checks the upsert itself
// keeps a stored X-Wing key a NULL would overwrite when the X25519 key is the
// same: PutKeys reads the row before it writes, so an old device's password
// change racing a new device's first publish could otherwise write NULL back.
// A new X25519 key still stores NULL and never inherits the old identity's.
func TestUpsertUserChatKeys_NullKemKeepsTheStoredOne(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	q := f.database.Queries
	upsert := func(k chat.Keys) []byte {
		t.Helper()
		row, err := q.UpsertUserChatKeys(ctx, db.UpsertUserChatKeysParams{
			UserID: f.users["bob"], BoxPublicKey: k.BoxPublicKey, SignPublicKey: k.SignPublicKey,
			KemPublicKey: k.KemPublicKey, WrappedByPassword: k.WrappedByPassword, SaltPw: k.SaltPw,
			WrappedByPhrase: k.WrappedByPhrase, SaltRp: k.SaltRp, KdfParams: string(k.KdfParams),
		})
		if err != nil {
			t.Fatal(err)
		}
		return row.KemPublicKey
	}
	upsert(sampleKeys(1))
	stale := sampleKeys(1)
	stale.KemPublicKey = nil
	if got := upsert(stale); !bytes.Equal(got, sampleKeys(1).KemPublicKey) {
		t.Errorf("a NULL KEM key with the same box key stored %d bytes, want the stored key", len(got))
	}
	other := sampleKeys(2)
	other.KemPublicKey = nil
	if got := upsert(other); got != nil {
		t.Errorf("a new box key inherited %d bytes of the old identity's KEM key", len(got))
	}
}

// TestCreateKeyVersion_NeedsCallerKem checks a member without a published
// X-Wing key can't start a key version, since its own grant could only be
// sealed to a key the Quark doesn't know.
func TestCreateKeyVersion_NeedsCallerKem(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	f.publishKeys(t, "bob")
	general := f.general(t)
	f.dropKem(t, "bob")
	if _, err := f.createVersion("bob", general.ID, 1); !errors.Is(err, chat.ErrKeysNotFound) {
		t.Errorf("creating a version without a KEM key = %v, want ErrKeysNotFound", err)
	}

	room, err := chat.CreateChannel(chat.CreateChannelParams{
		Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"), Name: "masks", Anonymous: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.putChannelKeys("bob", room.ID, 'B'); err != nil {
		t.Fatal(err)
	}
	if _, err := f.database.Db.Exec(`UPDATE chat_channel_pseudonyms SET kem_public_key = NULL WHERE channel_id = $1`, room.ID); err != nil {
		t.Fatal(err)
	}
	own := anonGrant('B', room.ID, 1, room.SelfID, 9)
	if _, err := chat.CreateKeyVersion(chat.CreateKeyVersionParams{
		Ctx: ctx, Database: f.database, Principal: f.as("bob"), ChannelID: room.ID,
		Version: 1, SealedKey: own.SealedKey, Signature: own.Signature,
	}); !errors.Is(err, chat.ErrKeysNotFound) {
		t.Errorf("creating a version in an anonymous channel without a channel KEM key = %v, want ErrKeysNotFound", err)
	}
}

// TestPutChannelKeys_CompletesAKeyWithoutKem checks a pseudonym an older
// server stored box and signing keys for, but no X-Wing key, can still be
// completed.
func TestPutChannelKeys_CompletesAKeyWithoutKem(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	f.publishKeys(t, "bob")
	room, err := chat.CreateChannel(chat.CreateChannelParams{
		Ctx: ctx, Database: f.database, EventBus: f.bus, Principal: f.as("bob"), Name: "masks", Anonymous: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.putChannelKeys("bob", room.ID, 'B'); err != nil {
		t.Fatal(err)
	}
	if _, err := f.database.Db.Exec(`UPDATE chat_channel_pseudonyms SET kem_public_key = NULL WHERE channel_id = $1`, room.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := f.putChannelKeys("bob", room.ID, 'C'); !errors.Is(err, chat.ErrChannelKeysSet) {
		t.Errorf("replacing channel keys stored without a KEM key = %v, want ErrChannelKeysSet", err)
	}
	if _, err := f.putChannelKeys("bob", room.ID, 'B'); err != nil {
		t.Fatalf("completing channel keys without a KEM key = %v", err)
	}
	var kem []byte
	if err := f.database.Db.QueryRow(`SELECT kem_public_key FROM chat_channel_pseudonyms WHERE channel_id = $1`, room.ID).Scan(&kem); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(kem, sealed('B', chat.KemPublicKeyBytes)) {
		t.Errorf("channel KEM key = %d bytes, want the one published", len(kem))
	}
}

// TestKeyState_WrongLengthGrantsAreAbsent checks a grant that isn't
// SealedKeyBytes long, as an app from before #5244 could still write, counts
// for nothing: its member is pending again, and a current version nobody
// holds a usable grant of needs rotating.
func TestKeyState_WrongLengthGrantsAreAbsent(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.publishKeys(t, "bob", "carol")
	general := f.general(t)
	if _, err := f.createVersion("bob", general.ID, 1); err != nil {
		t.Fatal(err)
	}
	if _, err := f.grant("bob", general.ID, 1, "carol", 1); err != nil {
		t.Fatal(err)
	}
	if _, err := f.database.Db.Exec(`UPDATE chat_key_grants SET sealed_key = $1 WHERE user_id = $2`, sealed(1, 80), f.users["carol"]); err != nil {
		t.Fatal(err)
	}
	if got := f.pendingFor(t, "bob", general.ID); len(got[1]) != 1 || got[1][0] != "carol" {
		t.Errorf("pending with carol's 80-byte grant = %v, want carol", got)
	}
	if f.channelKeys(t, "bob", general.ID).RotationNeeded {
		t.Error("rotation needed while bob still holds a usable grant")
	}
	// bob's refill replaces the grant nobody can open.
	if _, err := f.grant("bob", general.ID, 1, "carol", 2); err != nil {
		t.Fatal(err)
	}
	if got := f.pendingFor(t, "bob", general.ID); len(got) != 0 {
		t.Errorf("pending after bob refilled carol = %v, want none", got)
	}
	if grants := f.channelKeys(t, "carol", general.ID).Grants; len(grants) != 1 || len(grants[0].SealedKey) != chat.SealedKeyBytes {
		t.Errorf("carol's grants after the refill = %+v, want one usable", grants)
	}

	if _, err := f.database.Db.Exec(`UPDATE chat_key_grants SET sealed_key = $1`, sealed(1, 80)); err != nil {
		t.Fatal(err)
	}
	if !f.channelKeys(t, "carol", general.ID).RotationNeeded {
		t.Error("no rotation needed with no usable grant of the current version")
	}
	if _, err := f.createVersion("carol", general.ID, 2); err != nil {
		t.Errorf("carol rotating a version nobody can open: %v", err)
	}
}

// TestKeyState_NoGrantIsNoRotation checks only the legacy case, grants of
// the current version that are all the wrong length, asks for a new version:
// a sole holder who rejects their own grant leaves no row, and must not be
// able to mint versions nobody needs (#2485).
func TestKeyState_NoGrantIsNoRotation(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.publishKeys(t, "bob")
	general := f.general(t)
	if _, err := f.createVersion("bob", general.ID, 1); err != nil {
		t.Fatal(err)
	}
	if _, err := chat.RejectGrant(chat.RejectGrantParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as("bob"),
		ChannelID: general.ID, Version: 1,
	}); err != nil {
		t.Fatal(err)
	}
	if f.channelKeys(t, "bob", general.ID).RotationNeeded {
		t.Error("rotation needed after the sole holder rejected their grant")
	}
	if _, err := f.createVersion("bob", general.ID, 2); err == nil {
		t.Error("the sole holder minted version 2 after rejecting version 1")
	}
}

// TestInsertChatKeyGrant_KeepsAUsableGrant checks a refill replaces only a
// grant of the wrong length: a usable grant is first-write-wins still.
func TestInsertChatKeyGrant_KeepsAUsableGrant(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	f.publishKeys(t, "bob", "carol")
	general := f.general(t)
	if _, err := f.createVersion("bob", general.ID, 1); err != nil {
		t.Fatal(err)
	}
	if _, err := f.grant("bob", general.ID, 1, "carol", 1); err != nil {
		t.Fatal(err)
	}
	first := f.channelKeys(t, "carol", general.ID).Grants[0].SealedKey
	if _, err := f.grant("bob", general.ID, 1, "carol", 2); err != nil {
		t.Fatal(err)
	}
	if got := f.channelKeys(t, "carol", general.ID).Grants[0].SealedKey; !bytes.Equal(got, first) {
		t.Error("a second upload replaced carol's usable grant")
	}
}

// TestChatRejectGrant_NeedsTheGrantFormat checks an app from before #5244,
// which can't open a 1168-byte grant and doesn't send format=2, can't delete
// it for every device of the account.
func TestChatRejectGrant_NeedsTheGrantFormat(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', false), nil)
	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "bob", "", &channels)
	general := channels.Channels[0].ID
	keysPath := "/chat/channels/" + strconv.FormatInt(general, 10) + "/keys"
	h.expect(t, http.StatusOK, http.MethodPost, keysPath, "bob", createKeyBody('b', general, 1, h.users["bob"]), nil)

	h.expect(t, http.StatusBadRequest, http.MethodDelete, keysPath+"/grants/1", "bob", "", nil)
	h.expect(t, http.StatusBadRequest, http.MethodDelete, keysPath+"/grants/1?format=1", "bob", "", nil)
	h.expect(t, http.StatusOK, http.MethodDelete, keysPath+"/grants/1?format=2", "bob", "", nil)
}

// TestSweepOrphanAttachmentFiles checks attachment files no row names, as
// migration 107 left behind, go once they are older than an upload can take,
// and that files a row names, or too new to tell, stay. The sweep trusts the
// database only for a channel it has a row for, made before the file: a
// directory with no channel row, or a file older than its channel's row, as a
// fresh or wrong database against a real data directory leaves, stays.
func TestSweepOrphanAttachmentFiles(t *testing.T) {
	t.Parallel()
	f := newFixture(t)
	ctx := context.Background()
	dir := t.TempDir()
	channel := f.create(t, "bob", "drops")
	backdate := func(channelID int64, age time.Duration) {
		t.Helper()
		if _, err := f.database.Db.Exec(`UPDATE chat_channels SET created_at = $1 WHERE id = $2`, time.Now().Add(-age), channelID); err != nil {
			t.Fatal(err)
		}
	}
	backdate(channel.ID, 72*time.Hour)
	kept := strings.Repeat("1", 64)
	if _, err := chat.PutAttachment(chat.PutAttachmentParams{
		Ctx: ctx, Database: f.database, Principal: f.as("bob"),
		ChannelID: channel.ID, ID: kept, DataDir: dir, Body: strings.NewReader("named"),
	}); err != nil {
		t.Fatal(err)
	}
	write := func(channelID int64, id string, age time.Duration) string {
		t.Helper()
		path, err := chat.AttachmentPath(dir, channelID, id)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("orphan"), 0o600); err != nil {
			t.Fatal(err)
		}
		at := time.Now().Add(-age)
		if err := os.Chtimes(path, at, at); err != nil {
			t.Fatal(err)
		}
		return path
	}
	keptPath, _ := chat.AttachmentPath(dir, channel.ID, kept)
	if err := os.Chtimes(keptPath, time.Now().Add(-48*time.Hour), time.Now().Add(-48*time.Hour)); err != nil {
		t.Fatal(err)
	}
	orphan := write(channel.ID, strings.Repeat("2", 64), 48*time.Hour)
	fresh := write(channel.ID, strings.Repeat("4", 64), time.Minute)
	olderThanChannel := write(channel.ID, strings.Repeat("5", 64), 96*time.Hour)
	noChannel := write(channel.ID+1000, strings.Repeat("3", 64), 48*time.Hour)

	// A database error deletes nothing.
	if _, err := chat.SweepOrphanAttachmentFiles(ctx, failingQueries{f.database.Queries}, dir); err == nil {
		t.Error("a failing database swept without an error")
	}
	// So does one that finds the channel but can't list its attachments,
	// and a sweep already canceled.
	if _, err := chat.SweepOrphanAttachmentFiles(ctx, failingListQueries{f.database.Queries}, dir); err == nil {
		t.Error("a failing attachment list swept without an error")
	}
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := chat.SweepOrphanAttachmentFiles(canceled, f.database.Queries, dir); !errors.Is(err, context.Canceled) {
		t.Errorf("a canceled sweep = %v, want context.Canceled", err)
	}
	for _, path := range []string{orphan, keptPath} {
		if _, err := os.Stat(path); err != nil {
			t.Fatalf("a failed sweep removed %s: %v", path, err)
		}
	}

	removed, err := chat.SweepOrphanAttachmentFiles(ctx, f.database.Queries, dir)
	if err != nil {
		t.Fatal(err)
	}
	if removed != 1 {
		t.Errorf("removed %d files, want 1", removed)
	}
	if _, err := os.Stat(orphan); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("%s = %v, want it removed", orphan, err)
	}
	for _, path := range []string{keptPath, fresh, olderThanChannel, noChannel} {
		if _, err := os.Stat(path); err != nil {
			t.Errorf("%s: %v, want it kept", path, err)
		}
	}
	if _, err := chat.SweepOrphanAttachmentFiles(ctx, f.database.Queries, t.TempDir()); err != nil {
		t.Errorf("a data directory with no attachments: %v", err)
	}

	// With no channel rows at all, as a fresh database has none but the
	// seeded ones, nothing goes.
	if _, err := f.database.Db.Exec(`DELETE FROM chat_channels`); err != nil {
		t.Fatal(err)
	}
	stray := write(channel.ID, strings.Repeat("6", 64), 48*time.Hour)
	if n, err := chat.SweepOrphanAttachmentFiles(ctx, f.database.Queries, dir); err != nil || n != 0 {
		t.Errorf("an empty chat_channels swept %d files, err %v; want none", n, err)
	}
	if _, err := os.Stat(stray); err != nil {
		t.Errorf("%s: %v, want it kept", stray, err)
	}
}

// failingQueries fails every channel lookup, as a database that has gone
// away does.
type failingQueries struct{ db.Querier }

func (failingQueries) GetChatChannel(context.Context, int64) (db.ChatChannel, error) {
	return db.ChatChannel{}, errors.New("database unavailable")
}

func (failingQueries) ListChatAttachmentIDsByChannel(context.Context, int64) ([]string, error) {
	return nil, errors.New("database unavailable")
}

// failingListQueries finds channels but fails listing their attachments.
type failingListQueries struct{ db.Querier }

func (failingListQueries) ListChatAttachmentIDsByChannel(context.Context, int64) ([]string, error) {
	return nil, errors.New("database unavailable")
}
