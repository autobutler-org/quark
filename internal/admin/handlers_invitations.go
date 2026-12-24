package admin

import (
	"net/http"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/gin-gonic/gin"
)

// createInvitationBody is what POST /admin/invitations reads (#4450).
type createInvitationBody struct {
	Username   string    `json:"username" binding:"required"`
	Apps       *[]string `json:"apps,omitempty"`
	LandingApp *string   `json:"landingApp,omitempty"`
}

// invitationSummary is one pending invitation in GET /admin/invitations.
type invitationSummary struct {
	ID         int64    `json:"id"`
	Username   string   `json:"username"`
	Apps       []string `json:"apps,omitempty"`
	LandingApp *string  `json:"landingApp"`
	ExpiresAt  string   `json:"expiresAt"`
	CreatedAt  string   `json:"createdAt"`
}

// invitationCreated is answered once by POST /admin/invitations. It carries
// the one-time code and what a phone on the home network needs to reach this
// Quark and pin its certificate, matching connect-code (#2345, #4450).
type invitationCreated struct {
	ID                int64    `json:"id"`
	Username          string   `json:"username"`
	Code              string   `json:"code"`
	Apps              []string `json:"apps,omitempty"`
	LandingApp        *string  `json:"landingApp"`
	ExpiresAt         string   `json:"expiresAt"`
	CreatedAt         string   `json:"createdAt"`
	Hosts             []string `json:"hosts"`
	CertificateSHA256 string   `json:"certificateSha256,omitempty"`
	QuarkName         string   `json:"quarkName"`
}

func (r *router) listInvitations(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	invitations, err := authutil.ListInvitations(c.Request.Context(), r.deps.Database, r.deps.Now)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	out := make([]invitationSummary, 0, len(invitations))
	for _, inv := range invitations {
		out = append(out, invitationSummary{
			ID:         inv.ID,
			Username:   inv.Username,
			Apps:       inv.Apps,
			LandingApp: inv.LandingApp,
			ExpiresAt:  inv.ExpiresAt.Format(time.RFC3339),
			CreatedAt:  inv.CreatedAt.Format(time.RFC3339),
		})
	}
	return serverutil.Ok().WithData(out)
}

func (r *router) createInvitation(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	actorID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	var req createInvitationBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	result, err := authutil.CreateInvitation(c.Request.Context(), authutil.CreateInvitationParams{
		Database:   r.deps.Database,
		Username:   req.Username,
		CreatedBy:  actorID,
		Apps:       req.Apps,
		LandingApp: req.LandingApp,
		Now:        r.deps.Now,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}

	hosts := tlsutil.LANAddresses()
	if r.deps.LANAddresses != nil {
		hosts = r.deps.LANAddresses()
	}
	name := "quark"
	if r.deps.QuarkName != nil {
		if qn := r.deps.QuarkName(c.Request.Context()); qn != "" {
			name = qn
		}
	}
	created := invitationCreated{
		ID:         result.ID,
		Username:   result.Username,
		Code:       result.Code,
		Apps:       result.Apps,
		LandingApp: result.LandingApp,
		ExpiresAt:  result.ExpiresAt.Format(time.RFC3339),
		CreatedAt:  result.CreatedAt.Format(time.RFC3339),
		Hosts:      append([]string{}, hosts...),
		QuarkName:  name,
	}
	if r.deps.Certificate != nil {
		if cert, err := r.deps.Certificate(nil); err == nil {
			created.CertificateSHA256 = tlsutil.CertificateSHA256(cert)
		}
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(created)
}

func (r *router) cancelInvitation(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, err := idParam(c, "id", authutil.ErrInvitationInvalid)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if err := authutil.CancelInvitation(c.Request.Context(), r.deps.Database.Queries, id); err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
