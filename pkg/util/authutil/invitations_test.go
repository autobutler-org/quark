package authutil_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestInvitations_CreateCheckAcceptSingleUse(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	files := vfstest.NewMemVFS("files")
	if _, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:   database,
		Files:      files,
		Username:   "owner",
		AuthKey:    dbtest.AuthKey("owner-password"),
		SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	owner, err := database.Queries.GetUserByUsername(ctx, "owner")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	now := time.Date(2026, 6, 1, 12, 0, 0, 0, time.UTC)
	clock := func() time.Time { return now }

	created, err := authutil.CreateInvitation(ctx, authutil.CreateInvitationParams{
		Database:  database,
		Username:  "grandma",
		CreatedBy: owner.ID,
		Now:       clock,
	})
	if err != nil {
		t.Fatalf("CreateInvitation: %v", err)
	}
	if created.Code == "" || created.Username != "grandma" {
		t.Fatalf("created = %+v", created)
	}
	if !created.ExpiresAt.Equal(now.Add(authutil.InvitationTTL)) {
		t.Errorf("expiresAt = %v, want %v", created.ExpiresAt, now.Add(authutil.InvitationTTL))
	}

	// Duplicate active invitation for the same username is refused.
	if _, err := authutil.CreateInvitation(ctx, authutil.CreateInvitationParams{
		Database:  database,
		Username:  "grandma",
		CreatedBy: owner.ID,
		Now:       clock,
	}); !errors.Is(err, authutil.ErrInvitationAlreadyPending) {
		t.Fatalf("duplicate invite err = %v, want ErrInvitationAlreadyPending", err)
	}

	// Inviting an existing user is refused with ErrUsernameTaken.
	if _, err := authutil.CreateInvitation(ctx, authutil.CreateInvitationParams{
		Database:  database,
		Username:  "owner",
		CreatedBy: owner.ID,
		Now:       clock,
	}); !errors.Is(err, authutil.ErrUsernameTaken) {
		t.Fatalf("existing user invite err = %v, want ErrUsernameTaken", err)
	}

	// CheckInvitation returns username without consuming the code.
	checked, err := authutil.CheckInvitation(ctx, authutil.CheckInvitationParams{
		Queries: database.Queries,
		Code:    "  " + created.Code + "  ",
		Now:     clock,
	})
	if err != nil {
		t.Fatalf("CheckInvitation: %v", err)
	}
	if checked.Username != "grandma" {
		t.Errorf("checked.Username = %q, want grandma", checked.Username)
	}

	// Malformed authKey does not consume the invitation.
	if _, err := authutil.AcceptInvitation(ctx, authutil.AcceptInvitationParams{
		Database:   database,
		Files:      files,
		Code:       created.Code,
		AuthKey:    "not-a-valid-key",
		SaltSecret: dbtest.SaltSecret,
		Now:        clock,
	}); !errors.Is(err, authutil.ErrInvalidAuthKey) {
		t.Fatalf("bad authKey err = %v, want ErrInvalidAuthKey", err)
	}

	// Accepting consumes the code, creates the active account + home + Photos landing app + session.
	authKey := dbtest.AuthKey("grandma-secret-pass")
	recoveryKey := dbtest.AuthKey("grandma-recovery-phrase")
	accepted, err := authutil.AcceptInvitation(ctx, authutil.AcceptInvitationParams{
		Database:            database,
		Files:               files,
		Code:                created.Code,
		AuthKey:             authKey,
		RecoveryKey:         recoveryKey,
		RecoveryPhraseWords: 16,
		SaltSecret:          dbtest.SaltSecret,
		Now:                 clock,
	})
	if err != nil {
		t.Fatalf("AcceptInvitation: %v", err)
	}
	if accepted.Username != "grandma" || accepted.SessionToken == "" || accepted.FolderPath != "users/grandma" {
		t.Fatalf("accepted = %+v", accepted)
	}
	if accepted.LandingApp == nil || *accepted.LandingApp != authutil.AppPhotos {
		t.Errorf("LandingApp = %v, want photos", accepted.LandingApp)
	}
	if info, err := files.Stat(ctx, "users/grandma"); err != nil || !info.IsDir {
		t.Errorf("home folder: %v", err)
	}

	// Reusing the code fails with ErrInvitationInvalid.
	if _, err := authutil.AcceptInvitation(ctx, authutil.AcceptInvitationParams{
		Database:   database,
		Files:      files,
		Code:       created.Code,
		AuthKey:    authKey,
		SaltSecret: dbtest.SaltSecret,
		Now:        clock,
	}); !errors.Is(err, authutil.ErrInvitationInvalid) {
		t.Fatalf("second accept err = %v, want ErrInvitationInvalid", err)
	}
	if _, err := authutil.CheckInvitation(ctx, authutil.CheckInvitationParams{
		Queries: database.Queries,
		Code:    created.Code,
		Now:     clock,
	}); !errors.Is(err, authutil.ErrInvitationInvalid) {
		t.Fatalf("check after accept err = %v, want ErrInvitationInvalid", err)
	}
}

func TestInvitations_ExpireAndCancel(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	files := vfstest.NewMemVFS("files")
	if _, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:   database,
		Files:      files,
		Username:   "owner",
		AuthKey:    dbtest.AuthKey("owner-password"),
		SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	owner, err := database.Queries.GetUserByUsername(ctx, "owner")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	now := time.Date(2026, 6, 1, 12, 0, 0, 0, time.UTC)
	clock := func() time.Time { return now }

	first, err := authutil.CreateInvitation(ctx, authutil.CreateInvitationParams{
		Database:  database,
		Username:  "grandpa",
		CreatedBy: owner.ID,
		Now:       clock,
	})
	if err != nil {
		t.Fatalf("CreateInvitation: %v", err)
	}

	// Cancel frees the username and invalidates the code.
	if err := authutil.CancelInvitation(ctx, database.Queries, first.ID); err != nil {
		t.Fatalf("CancelInvitation: %v", err)
	}
	if err := authutil.CancelInvitation(ctx, database.Queries, first.ID); !errors.Is(err, authutil.ErrInvitationInvalid) {
		t.Fatalf("second cancel err = %v, want ErrInvitationInvalid", err)
	}
	if _, err := authutil.CheckInvitation(ctx, authutil.CheckInvitationParams{
		Queries: database.Queries,
		Code:    first.Code,
		Now:     clock,
	}); !errors.Is(err, authutil.ErrInvitationInvalid) {
		t.Fatalf("check after cancel err = %v, want ErrInvitationInvalid", err)
	}

	// Creating again after cancel succeeds; advancing past TTL expires it.
	second, err := authutil.CreateInvitation(ctx, authutil.CreateInvitationParams{
		Database:  database,
		Username:  "grandpa",
		CreatedBy: owner.ID,
		Now:       clock,
	})
	if err != nil {
		t.Fatalf("CreateInvitation after cancel: %v", err)
	}

	now = now.Add(authutil.InvitationTTL)
	if _, err := authutil.CheckInvitation(ctx, authutil.CheckInvitationParams{
		Queries: database.Queries,
		Code:    second.Code,
		Now:     clock,
	}); !errors.Is(err, authutil.ErrInvitationInvalid) {
		t.Fatalf("check after expiry err = %v, want ErrInvitationInvalid", err)
	}
	listed, err := authutil.ListInvitations(ctx, database, clock)
	if err != nil {
		t.Fatalf("ListInvitations: %v", err)
	}
	if len(listed) != 0 {
		t.Errorf("listed after expiry = %d, want 0", len(listed))
	}
}
