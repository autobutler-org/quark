package backup

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/vault"
)

func TestVaultIntegrity_StagedRestorePreservesAndValidatesManifest(t *testing.T) {
	ctx := context.Background()
	live := dbtest.NewDB(t)

	// Create live users alice and bob.
	aliceUser, err := live.Queries.CreateUser(ctx, db.CreateUserParams{Username: "alice", AuthKeyHash: "h"})
	if err != nil {
		t.Fatal(err)
	}
	bobUser, err := live.Queries.CreateUser(ctx, db.CreateUserParams{Username: "bob", AuthKeyHash: "h"})
	if err != nil {
		t.Fatal(err)
	}
	aliceLiveID, bobLiveID := aliceUser.ID, bobUser.ID

	info, err := pgRunner.connInfo(ctx, live.Db)
	if err != nil {
		t.Fatal(err)
	}
	liveSchema := info.Schema
	if liveSchema == "" {
		liveSchema = "public"
	}
	quotedLive := quotePGIdent(liveSchema)

	createStage := func(name string) string {
		t.Helper()
		quotedStage := quotePGIdent(name)
		if _, err := live.Db.ExecContext(ctx, `CREATE SCHEMA `+quotedStage); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() {
			_, _ = live.Db.ExecContext(context.WithoutCancel(ctx), `DROP SCHEMA IF EXISTS `+quotedStage+` CASCADE`)
		})
		for _, table := range []string{"users", "vault_keys", "vault_items"} {
			qTable := quotePGIdent(table)
			stmt := fmt.Sprintf(`CREATE TABLE %s.%s (LIKE %s.%s INCLUDING DEFAULTS)`, quotedStage, qTable, quotedLive, qTable)
			if _, err := live.Db.ExecContext(ctx, stmt); err != nil {
				t.Fatal(err)
			}
		}
		return quotedStage
	}

	kdf := `{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}`
	wrapped := bytes.Repeat([]byte{1}, 72)
	salt := bytes.Repeat([]byte{2}, 16)
	ct := bytes.Repeat([]byte{3}, 48)
	nonce := bytes.Repeat([]byte{4}, 24)
	manifest := bytes.Repeat([]byte{0xAB}, 132)

	// 1. Inconsistent staged manifest (counter 0 with non-null manifest) is refused.
	badStage := createStage(liveSchema + "_stage_bad")
	if _, err := live.Db.ExecContext(ctx, `INSERT INTO `+badStage+`.users (id, username, password_hash, recovery_phrase_hash) VALUES (101, 'alice', 'h', '')`); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.ExecContext(ctx,
		`INSERT INTO `+badStage+`.vault_keys (user_id, wrapped_by_password, salt_pw, kdf_params, manifest, manifest_counter) VALUES (101, $1, $2, $3, $4, 0)`,
		wrapped, salt, kdf, manifest,
	); err != nil {
		t.Fatal(err)
	}
	if _, err := applyStagedVaultRestore(ctx, live.Db, quotedLive, badStage); !errors.Is(err, ErrVaultBackupInvalid) {
		t.Fatalf("bad manifest restore err = %v, want ErrVaultBackupInvalid", err)
	}

	// 2. Valid staged restore: alice carries a manifest (counter 7) and bob is
	// a pre-migration account (NULL manifest, counter 0); both share item ID 7777777.
	goodStage := createStage(liveSchema + "_stage_good")
	if _, err := live.Db.ExecContext(ctx,
		`INSERT INTO `+goodStage+`.users (id, username, password_hash, recovery_phrase_hash) VALUES (201, 'alice', 'h', ''), (202, 'bob', 'h', '')`,
	); err != nil {
		t.Fatal(err)
	}
	if _, err := live.Db.ExecContext(ctx,
		`INSERT INTO `+goodStage+`.vault_keys (user_id, wrapped_by_password, salt_pw, kdf_params, manifest, manifest_counter) VALUES (201, $1, $2, $3, $4, 7)`,
		wrapped, salt, kdf, manifest,
	); err != nil {
		t.Fatal(err)
	}
	// Pre-migration insert omitting manifest and manifest_counter columns.
	if _, err := live.Db.ExecContext(ctx,
		`INSERT INTO `+goodStage+`.vault_keys (user_id, wrapped_by_password, salt_pw, kdf_params) VALUES (202, $1, $2, $3)`,
		wrapped, salt, kdf,
	); err != nil {
		t.Fatal(err)
	}
	const sharedItemID int64 = 7777777
	if _, err := live.Db.ExecContext(ctx,
		`INSERT INTO `+goodStage+`.vault_items (id, user_id, ciphertext, nonce, format_version) VALUES ($1, 201, $2, $3, 1), ($1, 202, $2, $3, 1)`,
		sharedItemID, ct, nonce,
	); err != nil {
		t.Fatal(err)
	}

	res, err := applyStagedVaultRestore(ctx, live.Db, quotedLive, goodStage)
	if err != nil {
		t.Fatalf("applyStagedVaultRestore: %v", err)
	}
	if res.Accounts != 2 || res.Items != 2 {
		t.Fatalf("restore result = %+v, want 2 accounts and 2 items", res)
	}

	aliceState, err := vault.GetState(ctx, live, aliceLiveID)
	if err != nil {
		t.Fatalf("alice GetState: %v", err)
	}
	if aliceState.Counter != 7 || !bytes.Equal(aliceState.Manifest, manifest) || len(aliceState.Items) != 1 || aliceState.Items[0].ID != sharedItemID {
		t.Fatalf("alice restored state = %+v", aliceState)
	}

	bobState, err := vault.GetState(ctx, live, bobLiveID)
	if err != nil {
		t.Fatalf("bob GetState: %v", err)
	}
	if bobState.Counter != 0 || bobState.Manifest != nil || len(bobState.Items) != 1 || bobState.Items[0].ID != sharedItemID {
		t.Fatalf("bob restored state = %+v", bobState)
	}
}
