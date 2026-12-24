package authutil_test

// cspell:ignore Crockford

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestDevicePasswordLifecycle(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)

	setup, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:   database,
		Files:      vfstest.NewMemVFS("files"),
		Username:   "alice",
		AuthKey:    dbtest.AuthKey("alice-pw"),
		SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := database.Queries.GetUserByUsername(ctx, "alice")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	// Create a device password.
	created, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  user.ID,
		Label:   "Kindle Paperwhite",
		Scope:   authutil.ScopeBooksOPDS,
	})
	if err != nil {
		t.Fatalf("CreateDevicePassword: %v", err)
	}
	if len(created.Password) != 24 || strings.Count(created.Password, "-") != 4 {
		t.Fatalf("formatted password = %q, want 5 groups of 4", created.Password)
	}
	if created.Info.Prefix != created.Password[:4] {
		t.Fatalf("prefix = %q, want %q", created.Info.Prefix, created.Password[:4])
	}
	if created.Info.Label != "Kindle Paperwhite" || created.Info.Scope != authutil.ScopeBooksOPDS {
		t.Fatalf("unexpected info: %+v", created.Info)
	}

	// Authenticate with exact grouped format, and with lowercase unhyphenated format.
	now := time.Now().UTC()
	for _, variant := range []string{
		created.Password,
		strings.ToLower(strings.ReplaceAll(created.Password, "-", "")),
		"  " + strings.ToLower(created.Password) + "\n",
	} {
		res, err := authutil.AuthenticateDevicePassword(ctx, authutil.AuthenticateDevicePasswordParams{
			Queries:  database.Queries,
			Username: "ALICE",
			Password: variant,
			Scope:    authutil.ScopeBooksOPDS,
			Now:      func() time.Time { return now },
		})
		if err != nil {
			t.Fatalf("AuthenticateDevicePassword(%q): %v", variant, err)
		}
		if res.UserID != user.ID || res.Username != "alice" || res.PasswordID != created.Info.ID {
			t.Fatalf("auth result = %+v", res)
		}
	}

	// LastUsedAt was recorded and throttled for < 1 minute.
	listed, err := authutil.ListDevicePasswords(ctx, database.Queries, user.ID, authutil.ScopeBooksOPDS)
	if err != nil || len(listed) != 1 || listed[0].LastUsedAt == nil {
		t.Fatalf("listed = %+v, err = %v", listed, err)
	}
	firstUsed := *listed[0].LastUsedAt

	// Calling again 10s later does not overwrite last_used_at.
	_, err = authutil.AuthenticateDevicePassword(ctx, authutil.AuthenticateDevicePasswordParams{
		Queries:  database.Queries,
		Username: "alice",
		Password: created.Password,
		Scope:    authutil.ScopeBooksOPDS,
		Now:      func() time.Time { return now.Add(10 * time.Second) },
	})
	if err != nil {
		t.Fatalf("second auth: %v", err)
	}
	listed, _ = authutil.ListDevicePasswords(ctx, database.Queries, user.ID, "")
	if !listed[0].LastUsedAt.Equal(firstUsed) {
		t.Errorf("last_used_at updated within throttle interval: got %v, want %v", listed[0].LastUsedAt, firstUsed)
	}

	// Rejects raw password, authKey, session token, ambiguous Crockford chars, and wrong user.
	for _, bad := range []string{
		"alice-pw",
		dbtest.AuthKey("alice-pw"),
		setup.SessionToken,
		"IIII-LLLL-OOOO-UUUU-0000",
		"0000-0000-0000-0000-0000",
	} {
		_, err := authutil.AuthenticateDevicePassword(ctx, authutil.AuthenticateDevicePasswordParams{
			Queries:  database.Queries,
			Username: "alice",
			Password: bad,
			Scope:    authutil.ScopeBooksOPDS,
		})
		if !errors.Is(err, authutil.ErrInvalidDevicePassword) {
			t.Errorf("bad password %q: err = %v, want ErrInvalidDevicePassword", bad, err)
		}
	}

	// Revoke returns true, removes from active list, and auth reports ErrDevicePasswordRevoked.
	ok, err := authutil.RevokeDevicePassword(ctx, database.Queries, user.ID, created.Info.ID)
	if err != nil || !ok {
		t.Fatalf("RevokeDevicePassword = %v, %v", ok, err)
	}
	listed, err = authutil.ListDevicePasswords(ctx, database.Queries, user.ID, "")
	if err != nil || len(listed) != 0 {
		t.Fatalf("expected 0 active passwords after revoke, got %d (%v)", len(listed), err)
	}
	_, err = authutil.AuthenticateDevicePassword(ctx, authutil.AuthenticateDevicePasswordParams{
		Queries:  database.Queries,
		Username: "alice",
		Password: created.Password,
		Scope:    authutil.ScopeBooksOPDS,
	})
	if !errors.Is(err, authutil.ErrDevicePasswordRevoked) {
		t.Fatalf("revoked password auth err = %v, want ErrDevicePasswordRevoked", err)
	}

	// Enforces MaxActiveDevicePasswords cap.
	for i := range authutil.MaxActiveDevicePasswords {
		_, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
			Queries: database.Queries,
			UserID:  user.ID,
			Label:   "Device",
			Scope:   authutil.ScopeBooksOPDS,
		})
		if err != nil {
			t.Fatalf("create %d: %v", i, err)
		}
	}
	_, err = authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  user.ID,
		Label:   "One Too Many",
		Scope:   authutil.ScopeBooksOPDS,
	})
	if !errors.Is(err, authutil.ErrTooManyDevicePasswords) {
		t.Fatalf("cap err = %v, want ErrTooManyDevicePasswords", err)
	}

	// RevokeAllDevicePasswords clears all active rows.
	if err := authutil.RevokeAllDevicePasswords(ctx, database.Queries, user.ID, authutil.ScopeBooksOPDS); err != nil {
		t.Fatalf("RevokeAllDevicePasswords: %v", err)
	}
	listed, _ = authutil.ListDevicePasswords(ctx, database.Queries, user.ID, "")
	if len(listed) != 0 {
		t.Fatalf("expected 0 active passwords after RevokeAll, got %d", len(listed))
	}
}

func TestDevicePasswordRevokedOnRecoverAndDisable(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)

	_, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:    database,
		Files:       vfstest.NewMemVFS("files"),
		Username:    "admin",
		AuthKey:     dbtest.AuthKey("admin-pw"),
		RecoveryKey: dbtest.AuthKey("admin-recovery"),
		SaltSecret:  dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}
	admin, err := database.Queries.GetUserByUsername(ctx, "admin")
	if err != nil {
		t.Fatal(err)
	}
	pw, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  admin.ID,
		Label:   "Kobo",
		Scope:   authutil.ScopeBooksOPDS,
	})
	if err != nil {
		t.Fatal(err)
	}

	// Account recovery revokes all device passwords in the same transaction.
	if _, err := authutil.Recover(ctx, database, authutil.RecoverParams{
		Username:    "admin",
		RecoveryKey: dbtest.AuthKey("admin-recovery"),
		NewAuthKey:  dbtest.AuthKey("admin-pw-new"),
		SaltSecret:  dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Recover: %v", err)
	}
	_, err = authutil.AuthenticateDevicePassword(ctx, authutil.AuthenticateDevicePasswordParams{
		Queries:  database.Queries,
		Username: "admin",
		Password: pw.Password,
		Scope:    authutil.ScopeBooksOPDS,
	})
	if !errors.Is(err, authutil.ErrDevicePasswordRevoked) {
		t.Fatalf("post-recovery auth err = %v, want ErrDevicePasswordRevoked", err)
	}

	// Create a second user and verify DisableUser revokes their device passwords.
	hash, err := authutil.HashKey(dbtest.AuthKey("bob-pw"))
	if err != nil {
		t.Fatal(err)
	}
	bob, err := database.Queries.CreateUser(ctx, db.CreateUserParams{
		Username:    "bob",
		AuthKeyHash: hash,
	})
	if err != nil {
		t.Fatal(err)
	}
	bobPW, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  bob.ID,
		Label:   "PocketBook",
		Scope:   authutil.ScopeBooksOPDS,
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.DisableUser(ctx, authutil.DisableUserParams{
		Database:    database,
		ActorUserID: admin.ID,
		Username:    "bob",
	}); err != nil {
		t.Fatalf("DisableUser: %v", err)
	}
	_, err = authutil.AuthenticateDevicePassword(ctx, authutil.AuthenticateDevicePasswordParams{
		Queries:  database.Queries,
		Username: "bob",
		Password: bobPW.Password,
		Scope:    authutil.ScopeBooksOPDS,
	})
	if !errors.Is(err, authutil.ErrDevicePasswordRevoked) {
		t.Fatalf("post-disable auth err = %v, want ErrDevicePasswordRevoked", err)
	}
}

func TestSubsonicDevicePasswordAuth(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)

	_, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:   database,
		Files:      vfstest.NewMemVFS("files"),
		Username:   "alice",
		AuthKey:    dbtest.AuthKey("alice-pw"),
		SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := database.Queries.GetUserByUsername(ctx, "alice")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	// Creating music:subsonic without SealKey fails.
	if _, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  user.ID,
		Label:   "Symfonium",
		Scope:   authutil.ScopeMusicSubsonic,
	}); !errors.Is(err, authutil.ErrDevicePasswordSealKeyRequired) {
		t.Fatalf("create without seal key err = %v, want ErrDevicePasswordSealKeyRequired", err)
	}

	// Create an OPDS password too to verify scope isolation.
	opdsPW, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  user.ID,
		Label:   "Paperwhite",
		Scope:   authutil.ScopeBooksOPDS,
	})
	if err != nil {
		t.Fatalf("create opds: %v", err)
	}

	sealKey, err := dbtest.SaltSecret()
	if err != nil {
		t.Fatalf("SaltSecret: %v", err)
	}
	subPW, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: database.Queries,
		UserID:  user.ID,
		Label:   "Symfonium",
		Scope:   authutil.ScopeMusicSubsonic,
		SealKey: sealKey,
	})
	if err != nil {
		t.Fatalf("create subsonic: %v", err)
	}

	md5Hex := func(s string) string {
		sum := md5.Sum([]byte(s))
		return hex.EncodeToString(sum[:])
	}

	// Token+salt auth accepts grouped, ungrouped, uppercase, and lowercase forms.
	salt := "c19b2d"
	ungrouped := strings.ReplaceAll(subPW.Password, "-", "")
	for _, variant := range []string{
		subPW.Password,
		ungrouped,
		strings.ToLower(ungrouped),
		strings.ToLower(subPW.Password),
	} {
		res, err := authutil.AuthenticateSubsonicToken(ctx, authutil.AuthenticateSubsonicTokenParams{
			Queries:  database.Queries,
			Username: "ALICE",
			Token:    md5Hex(variant + salt),
			Salt:     salt,
			SealKey:  sealKey,
		})
		if err != nil {
			t.Fatalf("AuthenticateSubsonicToken(%q): %v", variant, err)
		}
		if res.UserID != user.ID || res.Username != "alice" || res.PasswordID != subPW.Info.ID {
			t.Fatalf("unexpected result: %+v", res)
		}
	}

	// OpenSubsonic apiKey auth works with grouped or lowercase ungrouped forms.
	for _, variant := range []string{subPW.Password, strings.ToLower(ungrouped)} {
		res, err := authutil.AuthenticateSubsonicAPIKey(ctx, authutil.AuthenticateSubsonicAPIKeyParams{
			Queries: database.Queries,
			APIKey:  variant,
		})
		if err != nil {
			t.Fatalf("AuthenticateSubsonicAPIKey(%q): %v", variant, err)
		}
		if res.UserID != user.ID || res.PasswordID != subPW.Info.ID {
			t.Fatalf("unexpected apiKey result: %+v", res)
		}
	}

	// OPDS password does not authenticate on Subsonic (token or apiKey), and
	// Subsonic password does not authenticate on OPDS.
	if _, err := authutil.AuthenticateSubsonicToken(ctx, authutil.AuthenticateSubsonicTokenParams{
		Queries:  database.Queries,
		Username: "alice",
		Token:    md5Hex(opdsPW.Password + salt),
		Salt:     salt,
		SealKey:  sealKey,
	}); !errors.Is(err, authutil.ErrInvalidDevicePassword) {
		t.Fatalf("opds password via subsonic token err = %v, want ErrInvalidDevicePassword", err)
	}
	if _, err := authutil.AuthenticateSubsonicAPIKey(ctx, authutil.AuthenticateSubsonicAPIKeyParams{
		Queries: database.Queries,
		APIKey:  opdsPW.Password,
	}); !errors.Is(err, authutil.ErrInvalidDevicePassword) {
		t.Fatalf("opds password via subsonic apiKey err = %v, want ErrInvalidDevicePassword", err)
	}
	if _, err := authutil.AuthenticateDevicePassword(ctx, authutil.AuthenticateDevicePasswordParams{
		Queries:  database.Queries,
		Username: "alice",
		Password: subPW.Password,
		Scope:    authutil.ScopeBooksOPDS,
	}); !errors.Is(err, authutil.ErrInvalidDevicePassword) {
		t.Fatalf("subsonic password via opds err = %v, want ErrInvalidDevicePassword", err)
	}

	// Wrong seal key fails to unseal and returns ErrInvalidDevicePassword.
	if _, err := authutil.AuthenticateSubsonicToken(ctx, authutil.AuthenticateSubsonicTokenParams{
		Queries:  database.Queries,
		Username: "alice",
		Token:    md5Hex(subPW.Password + salt),
		Salt:     salt,
		SealKey:  []byte("different-master-key-0123456789ab"),
	}); !errors.Is(err, authutil.ErrInvalidDevicePassword) {
		t.Fatalf("wrong seal key err = %v, want ErrInvalidDevicePassword", err)
	}

	// Revocation returns ErrDevicePasswordRevoked for both token+salt and apiKey.
	revoked, err := authutil.RevokeDevicePassword(ctx, database.Queries, user.ID, subPW.Info.ID)
	if err != nil || !revoked {
		t.Fatalf("RevokeDevicePassword: revoked=%v err=%v", revoked, err)
	}
	if _, err := authutil.AuthenticateSubsonicToken(ctx, authutil.AuthenticateSubsonicTokenParams{
		Queries:  database.Queries,
		Username: "alice",
		Token:    md5Hex(subPW.Password + salt),
		Salt:     salt,
		SealKey:  sealKey,
	}); !errors.Is(err, authutil.ErrDevicePasswordRevoked) {
		t.Fatalf("revoked subsonic token err = %v, want ErrDevicePasswordRevoked", err)
	}
	if _, err := authutil.AuthenticateSubsonicAPIKey(ctx, authutil.AuthenticateSubsonicAPIKeyParams{
		Queries: database.Queries,
		APIKey:  subPW.Password,
	}); !errors.Is(err, authutil.ErrDevicePasswordRevoked) {
		t.Fatalf("revoked subsonic apiKey err = %v, want ErrDevicePasswordRevoked", err)
	}
}
