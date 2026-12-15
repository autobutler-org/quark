package auth

import (
	"errors"
	"net/http"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/gin-gonic/gin"
)

// Connecting a phone by QR code (#2345). A browser that is signed in, the one
// the owner set the Quark up from, shows a QR code that holds what a phone
// needs to reach this Quark — its addresses and its certificate's fingerprint —
// and a connect code. The app on the phone redeems the code for a session of
// the same account, so the phone lands signed in without typing anything.
//
// The code reuses the store a screen's sign-in uses (#3435), as its own
// instance, so a code of one kind is never accepted as the other. A connect
// code is approved when it is made: only a signed-in session can ask for one,
// for its own account, and the code remembers that session. It redeems once,
// lasts connectCodeTTL, and signs nobody in once the session that made it has
// ended. It travels to the Quark only in a request body, so it never reaches an
// access log, and it is never logged.

const (
	// connectCodeTTL is how long a connect code can be redeemed: long enough
	// to find a phone and open its camera.
	connectCodeTTL = 2 * time.Minute
)

// errConnectNeedsSession refuses a connect code to a caller that did not sign
// in with a session, such as HTTP Basic.
var errConnectNeedsSession = errors.New("a connect code can only be made from a signed-in session")

// connectCodeIssued is what POST /auth/connect-code answers.
type connectCodeIssued struct {
	// Code is redeemed once, by the phone, with POST /auth/connect-code/redeem.
	Code string `json:"code"`
	// ExpiresIn is how many seconds the code lasts.
	ExpiresIn int `json:"expiresIn"`
	// Hosts are the names and addresses a phone on the home network can reach
	// this Quark at, best first: its mDNS name, then its private IPv4
	// addresses, for a phone that cannot resolve .local names.
	Hosts []string `json:"hosts"`
	// CertificateSHA256 is the lowercase hex SHA-256 of the certificate this
	// Quark serves, which the app pins instead of trusting the first one it
	// sees. Empty when the Quark serves plain HTTP.
	CertificateSHA256 string `json:"certificateSha256,omitempty"`
}

// connectRedeemBody is what POST /auth/connect-code/redeem reads.
type connectRedeemBody struct {
	Code string `json:"code" binding:"required"`
}

// connectRedeemed is the session a redeemed connect code signs a phone in to.
type connectRedeemed struct {
	Token    string `json:"token"`
	Username string `json:"username"`
}

func (r *router) issueConnectCode(c *gin.Context) *serverutil.Response {
	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}
	// Only a session, never a Basic credential or a download token: the code
	// is shown on the screen of someone already signed in at it.
	sessionID, ok := ctxutil.Get[string](c, "sessionID")
	if !ok || sessionID == "" {
		return serverutil.Forbidden(errConnectNeedsSession)
	}
	code, err := r.connectCodes.issue(userID, sessionID)
	if errors.Is(err, errDisplaySignInsFull) {
		return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	issued := connectCodeIssued{
		Code:      code,
		ExpiresIn: int(connectCodeTTL / time.Second),
		Hosts:     append([]string{}, r.deps.LANAddresses()...),
	}
	if r.deps.Certificate != nil {
		if cert, err := r.deps.Certificate(nil); err == nil {
			issued.CertificateSHA256 = tlsutil.CertificateSHA256(cert)
		}
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(issued)
}

func (r *router) redeemConnectCode(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req connectRedeemBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	sessionID, err := r.connectCodes.redeem(req.Code)
	if err != nil {
		return serverutil.NotFound(err)
	}
	token, username, err := authutil.NewSessionFrom(c.Request.Context(), r.deps.Database.Queries, sessionID)
	if errors.Is(err, authutil.ErrSessionEnded) {
		return serverutil.NotFound(errDisplayCodeInvalid)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(connectRedeemed{Token: token, Username: username})
}
