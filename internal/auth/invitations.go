package auth

import (
	"log/slog"
	"net/http"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

// checkInvitationBody is what POST /auth/invitations/check reads (#4450).
// The code travels in the request body so it never enters access logs.
type checkInvitationBody struct {
	Code string `json:"code" binding:"required"`
}

// checkInvitationResponse tells the invited person who the invitation is for
// before they choose their password.
type checkInvitationResponse struct {
	Username  string `json:"username"`
	QuarkName string `json:"quarkName"`
	ExpiresAt string `json:"expiresAt"`
}

// acceptInvitationBody is what POST /auth/invitations/accept reads (#4450).
type acceptInvitationBody struct {
	Code string `json:"code" binding:"required"`
	// Password is refused with 426, matching POST /auth/setup (#2430).
	Password string `json:"password,omitempty"`
	// AuthKey is the standard base64 of the 32-byte key derived from the
	// invited person's chosen password and GET /auth/salt.
	AuthKey string `json:"authKey,omitempty"`
	// RecoveryKey is the standard base64 of the 32-byte key derived from the
	// recovery phrase the app generated.
	RecoveryKey string `json:"recoveryKey,omitempty"`
	// RecoveryPhraseWords is how many words that recovery phrase had.
	RecoveryPhraseWords int `json:"recoveryPhraseWords,omitempty"`
}

// acceptInvitationResponse is the new account's first session.
type acceptInvitationResponse struct {
	Token      string   `json:"token"`
	Username   string   `json:"username"`
	Apps       []string `json:"apps"`
	LandingApp *string  `json:"landingApp"`
}

func (r *router) checkInvitation(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req checkInvitationBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	checked, err := authutil.CheckInvitation(c.Request.Context(), authutil.CheckInvitationParams{
		Queries: r.deps.Database.Queries,
		Code:    req.Code,
		Now:     r.deps.Now,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	name := "quark"
	if r.deps.QuarkName != nil {
		if qn := r.deps.QuarkName(c.Request.Context()); qn != "" {
			name = qn
		}
	}
	return serverutil.Ok().WithData(checkInvitationResponse{
		Username:  checked.Username,
		QuarkName: name,
		ExpiresAt: checked.ExpiresAt.Format(time.RFC3339),
	})
}

func (r *router) acceptInvitation(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req acceptInvitationBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := authutil.RefuseRawSecrets(req.Password); err != nil {
		return serverutil.UpgradeRequired(err)
	}
	files, err := authutil.InternalFiles(r.deps.VFSRegistry)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := authutil.AcceptInvitation(c.Request.Context(), authutil.AcceptInvitationParams{
		Database:            r.deps.Database,
		Files:               files,
		Code:                req.Code,
		AuthKey:             req.AuthKey,
		RecoveryKey:         req.RecoveryKey,
		RecoveryPhraseWords: req.RecoveryPhraseWords,
		SaltSecret:          r.deps.Settings.AuthSaltSecret,
		Now:                 r.deps.Now,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	if _, err := usersettingsutil.Copy(c.Request.Context(), usersettingsutil.CopyParams{
		Queries:    r.deps.Database.Queries,
		FromUserID: result.InvitedBy,
		ToUserID:   result.UserID,
	}); err != nil {
		slog.Warn("auth: could not copy inviting admin settings to new account", "from", result.InvitedBy, "to", result.UserID, "err", err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: result.FolderPath})
	}
	setSessionCookie(c, result.SessionToken)
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(acceptInvitationResponse{
		Token:      result.SessionToken,
		Username:   result.Username,
		Apps:       result.Apps,
		LandingApp: result.LandingApp,
	})
}
