package authutil

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/base32"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// InvitationTTL is how long an admin's invitation stays valid (#4450):
	// long enough to hand over at dinner or over the weekend, short enough
	// that forgotten links expire on their own.
	InvitationTTL = 7 * 24 * time.Hour

	// MaxPendingInvitations bounds how many live invitations may wait at once.
	MaxPendingInvitations = 64

	// invitationCodeBytes sizes the random secret behind an invitation code
	// (160 bits, encoded as 32 lowercase base32 characters).
	invitationCodeBytes = 20
)

var (
	// ErrInvitationInvalid covers an invitation code or id that is unknown,
	// expired, canceled, or already used.
	ErrInvitationInvalid error = serverutil.NewHttpError(http.StatusNotFound, "this invitation has expired or has already been used")

	// ErrInvitationAlreadyPending refuses a second active invitation for the
	// same username.
	ErrInvitationAlreadyPending error = serverutil.NewHttpError(http.StatusConflict, "an invitation for that username is already pending")

	// ErrTooManyInvitations refuses creating another invitation when
	// MaxPendingInvitations are already active.
	ErrTooManyInvitations error = serverutil.NewHttpError(http.StatusTooManyRequests, "too many invitations are pending; cancel one before creating another")
)

var invitationCodeEncoding = base32.NewEncoding("abcdefghijklmnopqrstuvwxyz234567").WithPadding(base32.NoPadding)

// Invitation is a pending family-member invitation shown to admins (#4450).
type Invitation struct {
	ID         int64
	Username   string
	CreatedBy  int64
	Apps       []string
	LandingApp *string
	ExpiresAt  time.Time
	CreatedAt  time.Time
}

// CreateInvitationParams describes a new invitation created by an admin.
type CreateInvitationParams struct {
	Database   *db.DatabaseSqlc
	Username   string
	CreatedBy  int64
	Apps       *[]string
	LandingApp *string
	Now        func() time.Time
}

// CreateInvitationResult is returned once when an invitation is created.
// Code is never stored in plaintext and cannot be retrieved again.
type CreateInvitationResult struct {
	Invitation
	Code string
}

// CheckInvitationParams looks up a live invitation by its raw code.
type CheckInvitationParams struct {
	Queries db.Querier
	Code    string
	Now     func() time.Time
}

// CheckInvitationResult tells the onboarding UI who was invited before they
// choose a password.
type CheckInvitationResult struct {
	Username  string
	ExpiresAt time.Time
}

// AcceptInvitationParams consumes a single-use invitation and creates the
// invited person's active account with their own password and recovery key.
type AcceptInvitationParams struct {
	Database            *db.DatabaseSqlc
	Files               vfs.VFS
	Code                string
	AuthKey             string
	RecoveryKey         string
	RecoveryPhraseWords int
	SaltSecret          func() ([]byte, error)
	Now                 func() time.Time
}

// AcceptInvitationResult is the newly created account and its first session.
type AcceptInvitationResult struct {
	UserID         int64
	Username       string
	InvitedBy      int64
	SessionToken   string
	FolderPath     string
	Apps           []string
	AppsCustomized bool
	LandingApp     *string
}

func nowUTC(fn func() time.Time) time.Time {
	if fn != nil {
		return fn().UTC()
	}
	return time.Now().UTC()
}

func normalizeInvitationCode(code string) string {
	return strings.ToLower(strings.TrimSpace(code))
}

func invitationFromRow(id int64, username string, createdBy int64, apps sql.NullString, landingApp sql.NullString, expiresAt, createdAt time.Time) Invitation {
	var parsedApps []string
	if apps.Valid && apps.String != "" {
		var raw []string
		if err := json.Unmarshal([]byte(apps.String), &raw); err == nil {
			parsedApps = orderApps(raw)
		}
	}
	return Invitation{
		ID:         id,
		Username:   username,
		CreatedBy:  createdBy,
		Apps:       parsedApps,
		LandingApp: LandingAppFromNull(landingApp),
		ExpiresAt:  expiresAt.UTC(),
		CreatedAt:  createdAt.UTC(),
	}
}

// CreateInvitation reserves Username for InvitationTTL and returns a one-time
// code for the invited person to claim the account.
func CreateInvitation(ctx context.Context, params CreateInvitationParams) (CreateInvitationResult, error) {
	if err := validateNewUsername(params.Username); err != nil {
		return CreateInvitationResult{}, err
	}
	if params.Database == nil {
		return CreateInvitationResult{}, errors.New("database not initialized")
	}

	codeBytes := make([]byte, invitationCodeBytes)
	if _, err := rand.Read(codeBytes); err != nil {
		return CreateInvitationResult{}, fmt.Errorf("generate invitation code: %w", err)
	}
	code := invitationCodeEncoding.EncodeToString(codeBytes)
	now := nowUTC(params.Now)
	expiresAt := now.Add(InvitationTTL)

	var created Invitation
	err := db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		if err := q.LockUserInvitations(ctx); err != nil {
			return fmt.Errorf("lock invitations: %w", err)
		}
		if err := q.DeleteExpiredUserInvitations(ctx, now); err != nil {
			return fmt.Errorf("prune expired invitations: %w", err)
		}
		// Validate apps and landingApp against either the chosen list or the
		// current default apps before inserting.
		var appsColumn sql.NullString
		var grantedForValidation []string
		if params.Apps != nil {
			validated, err := ValidateApps(*params.Apps)
			if err != nil {
				return err
			}
			grantedForValidation = validated
			appsColumn = sql.NullString{String: db.MarshalStringList(validated), Valid: true}
		} else {
			defaults, err := DefaultApps(ctx, q)
			if err != nil {
				return err
			}
			grantedForValidation = defaults
		}
		validatedLanding, err := ValidateLandingApp(params.LandingApp, grantedForValidation)
		if err != nil {
			return err
		}

		if _, err := q.GetUserByUsername(ctx, params.Username); err == nil {
			return ErrUsernameTaken
		} else if !errors.Is(err, sql.ErrNoRows) {
			return fmt.Errorf("check username: %w", err)
		}
		if err := refuseNickname(ctx, q, params.Username); err != nil {
			return err
		}
		if _, err := q.GetActiveUserInvitationByUsername(ctx, db.GetActiveUserInvitationByUsernameParams{
			Username: params.Username,
			Now:      now,
		}); err == nil {
			return ErrInvitationAlreadyPending
		} else if !errors.Is(err, sql.ErrNoRows) {
			return fmt.Errorf("check pending invitation: %w", err)
		}

		count, err := q.CountActiveUserInvitations(ctx, now)
		if err != nil {
			return fmt.Errorf("count pending invitations: %w", err)
		}
		if count >= MaxPendingInvitations {
			return ErrTooManyInvitations
		}

		row, err := q.CreateUserInvitation(ctx, db.CreateUserInvitationParams{
			CodeHash:   hashToken(code),
			Username:   params.Username,
			CreatedBy:  params.CreatedBy,
			Apps:       appsColumn,
			LandingApp: nullStringFromPtr(validatedLanding),
			ExpiresAt:  expiresAt,
			CreatedAt:  now,
		})
		if err != nil {
			return fmt.Errorf("create invitation: %w", err)
		}
		created = invitationFromRow(row.ID, row.Username, row.CreatedBy, row.Apps, row.LandingApp, row.ExpiresAt, row.CreatedAt)
		return nil
	})
	if err != nil {
		return CreateInvitationResult{}, err
	}
	return CreateInvitationResult{Invitation: created, Code: code}, nil
}

// ListInvitations returns every non-expired pending invitation, newest first,
// after pruning any that have expired.
func ListInvitations(ctx context.Context, database *db.DatabaseSqlc, nowFn func() time.Time) ([]Invitation, error) {
	if database == nil {
		return nil, errors.New("database not initialized")
	}
	now := nowUTC(nowFn)
	if err := database.Queries.DeleteExpiredUserInvitations(ctx, now); err != nil {
		return nil, fmt.Errorf("prune expired invitations: %w", err)
	}
	rows, err := database.Queries.ListActiveUserInvitations(ctx, now)
	if err != nil {
		return nil, fmt.Errorf("list invitations: %w", err)
	}
	out := make([]Invitation, 0, len(rows))
	for _, row := range rows {
		out = append(out, invitationFromRow(row.ID, row.Username, row.CreatedBy, row.Apps, row.LandingApp, row.ExpiresAt, row.CreatedAt))
	}
	return out, nil
}

// CancelInvitation deletes the pending invitation with id, returning
// ErrInvitationInvalid when no such invitation exists.
func CancelInvitation(ctx context.Context, queries db.Querier, id int64) error {
	if queries == nil {
		return errors.New("database not initialized")
	}
	if _, err := queries.DeleteUserInvitationByID(ctx, id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrInvitationInvalid
		}
		return fmt.Errorf("cancel invitation: %w", err)
	}
	return nil
}

// CheckInvitation checks that Code names a live invitation without consuming it.
func CheckInvitation(ctx context.Context, params CheckInvitationParams) (CheckInvitationResult, error) {
	if params.Queries == nil {
		return CheckInvitationResult{}, errors.New("database not initialized")
	}
	code := normalizeInvitationCode(params.Code)
	if code == "" {
		return CheckInvitationResult{}, ErrInvitationInvalid
	}
	row, err := params.Queries.GetActiveUserInvitationByCodeHash(ctx, db.GetActiveUserInvitationByCodeHashParams{
		CodeHash: hashToken(code),
		Now:      nowUTC(params.Now),
	})
	if errors.Is(err, sql.ErrNoRows) {
		return CheckInvitationResult{}, ErrInvitationInvalid
	}
	if err != nil {
		return CheckInvitationResult{}, fmt.Errorf("check invitation: %w", err)
	}
	return CheckInvitationResult{
		Username:  row.Username,
		ExpiresAt: row.ExpiresAt.UTC(),
	}, nil
}

// AcceptInvitation atomically consumes a single-use invitation and creates the
// invited person's active account, home folder, app grants, and first session.
// When the admin left landingApp unset and Photos is granted, the new account
// defaults to opening in Photos (#4450).
func AcceptInvitation(ctx context.Context, params AcceptInvitationParams) (AcceptInvitationResult, error) {
	if params.Database == nil {
		return AcceptInvitationResult{}, errors.New("database not initialized")
	}
	code := normalizeInvitationCode(params.Code)
	if code == "" {
		return AcceptInvitationResult{}, ErrInvitationInvalid
	}
	// Validate key shapes before consuming the invitation so a malformed client
	// request never burns a valid code.
	if err := validateKey(params.AuthKey, ErrInvalidAuthKey); err != nil {
		return AcceptInvitationResult{}, err
	}
	recoveryKeyHash, recoveryPhraseWords, err := recoveryKeyHashFor(params.RecoveryKey, params.RecoveryPhraseWords)
	if err != nil {
		return AcceptInvitationResult{}, err
	}

	now := nowUTC(params.Now)
	var result AcceptInvitationResult
	madeDir := ""
	err = db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		if err := q.LockAppGrants(ctx); err != nil {
			return fmt.Errorf("lock app grants: %w", err)
		}
		inv, err := q.ConsumeUserInvitationByCodeHash(ctx, db.ConsumeUserInvitationByCodeHashParams{
			CodeHash: hashToken(code),
			Now:      now,
		})
		if errors.Is(err, sql.ErrNoRows) {
			return ErrInvitationInvalid
		}
		if err != nil {
			return fmt.Errorf("consume invitation: %w", err)
		}

		authKeyHash, authSalt, err := newCredentials(inv.Username, params.AuthKey, params.SaltSecret)
		if err != nil {
			return err
		}

		var appsOverride *[]string
		if inv.Apps.Valid && inv.Apps.String != "" {
			var parsed []string
			if err := json.Unmarshal([]byte(inv.Apps.String), &parsed); err == nil {
				appsOverride = &parsed
			}
		}
		storedLanding := LandingAppFromNull(inv.LandingApp)
		var apps []string
		var customized bool
		if appsOverride == nil {
			apps, err = DefaultApps(ctx, q)
			if err != nil {
				return err
			}
		} else {
			apps, err = ValidateApps(*appsOverride)
			if err != nil {
				return err
			}
			customized = true
		}

		var landingApp *string
		if storedLanding != nil && slices.Contains(apps, *storedLanding) {
			landingApp = storedLanding
		} else if storedLanding == nil && slices.Contains(apps, AppPhotos) {
			photos := AppPhotos
			landingApp = &photos
		}

		if err := refuseNickname(ctx, q, inv.Username); err != nil {
			return err
		}
		user, err := q.CreateUser(ctx, db.CreateUserParams{
			Username:            inv.Username,
			AuthKeyHash:         authKeyHash,
			AuthSalt:            authSalt,
			RecoveryKeyHash:     recoveryKeyHash,
			RecoveryPhraseWords: recoveryPhraseWords,
		})
		if sqlutil.IsUniqueConstraintErr(err) {
			return ErrUsernameTaken
		}
		if err != nil {
			return fmt.Errorf("create invited account: %w", err)
		}

		if err := replaceUserAppsTx(ctx, q, user.ID, apps, customized); err != nil {
			return err
		}
		if err := writeUserAppPrefsTx(ctx, q, user.ID, landingApp != nil, landingApp, false, nil); err != nil {
			return err
		}

		relPath, dir, err := createHome(ctx, q, params.Files, inv.Username, user.ID)
		madeDir = dir
		if err != nil {
			return err
		}

		result = AcceptInvitationResult{
			UserID:         user.ID,
			Username:       inv.Username,
			InvitedBy:      inv.CreatedBy,
			FolderPath:     relPath,
			Apps:           apps,
			AppsCustomized: customized,
			LandingApp:     landingApp,
		}
		return nil
	})
	if err != nil {
		RemoveMadeFolder(ctx, params.Files, madeDir)
		return AcceptInvitationResult{}, err
	}

	token, err := newSession(ctx, params.Database.Queries, result.UserID)
	if err != nil {
		return AcceptInvitationResult{}, err
	}
	result.SessionToken = token
	return result, nil
}
