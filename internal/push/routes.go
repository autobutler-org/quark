// cspell:words apns

package push

import (
	"net/http"
	"strings"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies for the /api/v1/push router.
type Deps struct {
	Database *db.DatabaseSqlc
	RelayURL string
}

// NewRouter returns the push token and wake-summary HTTP router.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"PUT /push/tokens": {
		Summary:         "Register or refresh a device push wake token",
		Description:     "Stores the caller's iOS or macOS APNs device token for zero-knowledge wake pings and returns a narrow, read-only wakeToken accepted solely by GET /push/wake-summary. Only the SHA-256 hash of wakeToken is stored. If another account previously registered the same device token, ownership transfers cleanly.",
		Tags:            []string{"push"},
		Request:         RegisterTokenInput{},
		RequestRequired: true,
		Response:        RegisterTokenResult{},
		Errors:          []int{400, 401, 500},
	},
	"DELETE /push/tokens/{deviceId}": {
		Summary:     "Unregister a device push wake token",
		Description: "Removes a registered device's APNs token and immediately revokes its wakeToken.",
		Tags:        []string{"push"},
		Params: []serverutil.ParamSpec{
			{Name: "deviceId", In: "path", Required: true, Description: "Client device identifier"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 500},
	},
	"GET /push/status": {
		Summary:     "Get push wake status for the caller",
		Description: "Reports whether this Quark has a push wake relay configured and how many devices this account has registered. Never returns raw push tokens or wake secrets.",
		Tags:        []string{"push"},
		Response:    StatusResult{},
		Errors:      []int{401, 500},
	},
	"GET /push/wake-summary": {
		Summary:     "Fetch a minimal wake notification summary",
		Description: "Authenticated solely with Authorization: Wake <wakeToken> from PUT /push/tokens (never a full session token). Called directly by the iOS or macOS NotificationServiceExtension after an empty APNs wake ping to resolve the newest unread chat channel or direct-message label, leaving out muted and mentions-only channels. Never returns encrypted message content.",
		Tags:        []string{"push"},
		Response:    WakeSummaryResult{},
		Errors:      []int{401, 429, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("PUT", "/push/tokens", r.registerToken),
		serverutil.ApiRoute("DELETE", "/push/tokens/:deviceId", r.unregisterToken),
		serverutil.ApiRoute("GET", "/push/status", r.status),
		serverutil.ApiRoute("GET", "/push/wake-summary", r.wakeSummary, serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
	}, routeOps)
}

func (r *router) registerToken(c *gin.Context) *serverutil.Response {
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var input RegisterTokenInput
	if err := c.ShouldBindJSON(&input); err != nil {
		return serverutil.BadRequest(err)
	}
	res, err := RegisterToken(c.Request.Context(), r.deps.Database, principal.UserID, input)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(res)
}

func (r *router) unregisterToken(c *gin.Context) *serverutil.Response {
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	if err := UnregisterToken(c.Request.Context(), r.deps.Database, principal.UserID, c.Param("deviceId")); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) status(c *gin.Context) *serverutil.Response {
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	res, err := Status(c.Request.Context(), r.deps.Database, principal.UserID, r.deps.RelayURL)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(res)
}

func (r *router) wakeSummary(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	wakeToken, ok := parseWakeAuthorization(c.GetHeader("Authorization"))
	if !ok {
		return serverutil.ErrorResponse(ErrInvalidWakeToken)
	}
	res, err := WakeSummary(c.Request.Context(), r.deps.Database, wakeToken)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(res)
}

func parseWakeAuthorization(header string) (string, bool) {
	scheme, token, found := strings.Cut(strings.TrimSpace(header), " ")
	if !found || !strings.EqualFold(scheme, "Wake") {
		return "", false
	}
	token = strings.TrimSpace(token)
	if token == "" {
		return "", false
	}
	return token, true
}
