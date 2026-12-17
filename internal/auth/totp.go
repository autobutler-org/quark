package auth

import (
	"database/sql"
	"errors"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/totputil"
	"github.com/gin-gonic/gin"
)

var (
	errTotpAlreadyEnabled = errors.New("two-factor authentication is already enabled")
	errTotpNotEnabled     = errors.New("two-factor authentication is not enabled")
	errTotpNoPendingSetup = errors.New("no pending two-factor setup found")
)

type totpStatusResponse struct {
	Enabled   bool    `json:"enabled"`
	EnabledAt *string `json:"enabledAt,omitempty"`
}

type totpSetupBody struct {
	// Password carries the caller's auth key to re-confirm identity before
	// generating a new TOTP secret; a raw password is refused with 426.
	Password string `json:"password"`
}

type totpSetupResponse struct {
	Secret      string `json:"secret"`
	OtpauthURI  string `json:"otpauthUri"`
	Issuer      string `json:"issuer"`
	AccountName string `json:"accountName"`
}

type totpVerifyBody struct {
	Code string `json:"code" binding:"required"`
}

type totpDisableBody struct {
	// Password carries the caller's auth key; a raw password is refused with 426.
	Password string `json:"password"`
	Code     string `json:"code" binding:"required"`
}

type totpChallengeResponse struct {
	Error        string `json:"error"`
	Code         string `json:"code"`
	TotpRequired bool   `json:"totpRequired"`
}

type totpInvalidResponse struct {
	Error string `json:"error"`
	Code  string `json:"code"`
}

func (r *router) now() time.Time {
	if r.deps.Now != nil {
		return r.deps.Now()
	}
	return time.Now()
}

func formatEnabledAt(ts sql.NullTime) *string {
	if !ts.Valid {
		return nil
	}
	formatted := ts.Time.UTC().Format(time.RFC3339)
	return &formatted
}

func (r *router) getTotpStatus(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}

	row, err := r.deps.Database.Queries.GetUserTotp(c.Request.Context(), userID)
	if errors.Is(err, sql.ErrNoRows) {
		return serverutil.Ok().WithData(totpStatusResponse{Enabled: false})
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !row.Enabled {
		return serverutil.Ok().WithData(totpStatusResponse{Enabled: false})
	}
	return serverutil.Ok().WithData(totpStatusResponse{
		Enabled:   true,
		EnabledAt: formatEnabledAt(row.EnabledAt),
	})
}

func (r *router) setupTotp(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	username, hasName := ctxutil.Get[string](c, "username")
	if failed != nil || !hasName || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}

	var req totpSetupBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	_, err := authutil.VerifyPassword(c.Request.Context(), authutil.VerifyPasswordParams{
		Queries:  r.deps.Database.Queries,
		Username: username,
		Password: req.Password,
	})
	if resp := passwordRefusal(err); resp != nil {
		return resp
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	secret, err := totputil.GenerateSecret()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	masterKey, err := r.deps.Settings.AuthSaltSecret()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	sealed, err := totputil.SealSecret(masterKey, userID, secret)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	_, err = r.deps.Database.Queries.UpsertPendingUserTotp(c.Request.Context(), db.UpsertPendingUserTotpParams{
		UserID:           userID,
		SecretCiphertext: sealed,
		CreatedAt:        r.now().UTC(),
	})
	if errors.Is(err, sql.ErrNoRows) {
		return serverutil.Conflict(errTotpAlreadyEnabled)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(totpSetupResponse{
		Secret:      secret,
		OtpauthURI:  totputil.FormatOtpauthURI(totputil.DefaultIssuer, username, secret),
		Issuer:      totputil.DefaultIssuer,
		AccountName: username,
	})
}

func (r *router) verifyTotp(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}

	var req totpVerifyBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}

	row, err := r.deps.Database.Queries.GetUserTotp(c.Request.Context(), userID)
	if errors.Is(err, sql.ErrNoRows) {
		return serverutil.BadRequest(errTotpNoPendingSetup)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if row.Enabled {
		return serverutil.Conflict(errTotpAlreadyEnabled)
	}

	masterKey, err := r.deps.Settings.AuthSaltSecret()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	secret, err := totputil.OpenSecret(masterKey, userID, row.SecretCiphertext)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	now := r.now().UTC()
	step, ok := totputil.Verify(secret, req.Code, now)
	if !ok {
		return serverutil.BadRequest(authutil.ErrInvalidTotpCode)
	}

	enabledRow, err := r.deps.Database.Queries.EnableUserTotp(c.Request.Context(), db.EnableUserTotpParams{
		UserID:       userID,
		LastUsedStep: step,
		EnabledAt:    sql.NullTime{Time: now, Valid: true},
	})
	if errors.Is(err, sql.ErrNoRows) {
		return serverutil.Conflict(errTotpAlreadyEnabled)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(totpStatusResponse{
		Enabled:   true,
		EnabledAt: formatEnabledAt(enabledRow.EnabledAt),
	})
}

func (r *router) disableTotp(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, failed := apiutil.CallerID(c)
	username, hasName := ctxutil.Get[string](c, "username")
	if failed != nil || !hasName || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}

	var req totpDisableBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	_, err := authutil.VerifyPassword(c.Request.Context(), authutil.VerifyPasswordParams{
		Queries:  r.deps.Database.Queries,
		Username: username,
		Password: req.Password,
	})
	if resp := passwordRefusal(err); resp != nil {
		return resp
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	row, err := r.deps.Database.Queries.GetUserTotp(c.Request.Context(), userID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && !row.Enabled) {
		return serverutil.NotFound(errTotpNotEnabled)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	masterKey, err := r.deps.Settings.AuthSaltSecret()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	secret, err := totputil.OpenSecret(masterKey, userID, row.SecretCiphertext)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	step, ok := totputil.Verify(secret, req.Code, r.now().UTC())
	if !ok {
		return serverutil.Forbidden(authutil.ErrInvalidTotpCode)
	}

	err = db.InTx(c.Request.Context(), r.deps.Database.Db, func(q db.Querier) error {
		consumed, err := q.ConsumeTotpStep(c.Request.Context(), db.ConsumeTotpStepParams{
			UserID: userID,
			Step:   step,
		})
		if err != nil {
			return err
		}
		if consumed == 0 {
			return authutil.ErrInvalidTotpCode
		}
		_, err = q.DeleteUserTotp(c.Request.Context(), userID)
		return err
	})
	if errors.Is(err, authutil.ErrInvalidTotpCode) {
		return serverutil.Forbidden(authutil.ErrInvalidTotpCode)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(totpStatusResponse{Enabled: false})
}
