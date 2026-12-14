package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base32"
	"encoding/hex"
	"errors"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// Signing in a screen from a phone (#3435). A screen with no account on it, such
// as a photo frame, asks for a sign-in and shows its code as a QR code. A phone
// that is signed in scans it and approves, and the screen collects a view-only
// display session of the phone's account (authutil.NewDisplaySession).
//
// The screen holds two secrets. The code goes into the QR code and is all the
// phone needs to approve. The poll token never leaves the screen, and is the
// only way to collect the session. So a photo of the QR code is worth nothing:
// approving it signs in the screen that showed it, not the one that took the
// photo, and a code approves once and lasts displaySignInTTL.
//
// Pending sign-ins live in memory, as download tokens do. A restart forgets
// them and the screen asks for a new code; on an install with several instances
// the screen and the phone have to reach the same one.

const (
	// displaySignInTTL is how long a screen's code can be approved and its
	// session collected.
	displaySignInTTL = 5 * time.Minute
	// maxPendingDisplaySignIns bounds the store, which anyone on the network
	// can add to without signing in.
	maxPendingDisplaySignIns = 64
	// displayCodeBytes and displayPollTokenBytes size the two secrets.
	displayCodeBytes      = 20
	displayPollTokenBytes = 32
)

var (
	// errDisplayCodeInvalid covers a code or poll token that is unknown,
	// expired, or already used. They read the same, so a caller learns nothing
	// about codes it does not hold.
	errDisplayCodeInvalid = errors.New("this code has expired")
	// errDisplaySignInsFull is answered when maxPendingDisplaySignIns screens
	// are already waiting.
	errDisplaySignInsFull = errors.New("too many screens are waiting to sign in, try again in a few minutes")
)

// displayCodeEncoding is lowercase base32 without padding: a code that fits a
// URL and a small QR code as it is.
var displayCodeEncoding = base32.NewEncoding("abcdefghijklmnopqrstuvwxyz234567").WithPadding(base32.NoPadding)

// pendingDisplaySignIn is one screen waiting for a phone.
type pendingDisplaySignIn struct {
	codeHash string
	expires  time.Time
	// approvedBy is the account that approved, 0 until one does.
	approvedBy int64
}

// displaySignIns holds the screens waiting for a phone, keyed by the hash of
// their poll token. Only hashes are kept, so nothing here is a usable secret.
type displaySignIns struct {
	mu     sync.Mutex
	byPoll map[string]*pendingDisplaySignIn
	byCode map[string]string
	now    func() time.Time
}

func newDisplaySignIns() *displaySignIns {
	return &displaySignIns{
		byPoll: map[string]*pendingDisplaySignIn{},
		byCode: map[string]string{},
		now:    time.Now,
	}
}

func secretHash(secret string) string {
	sum := sha256.Sum256([]byte(secret))
	return hex.EncodeToString(sum[:])
}

// pruneLocked drops every expired sign-in. The caller holds mu.
func (s *displaySignIns) pruneLocked(now time.Time) {
	for poll, pending := range s.byPoll {
		if !now.Before(pending.expires) {
			s.removeLocked(poll, pending)
		}
	}
}

func (s *displaySignIns) removeLocked(poll string, pending *pendingDisplaySignIn) {
	delete(s.byPoll, poll)
	delete(s.byCode, pending.codeHash)
}

// start registers a screen and returns its code and poll token.
func (s *displaySignIns) start() (code, pollToken string, err error) {
	codeBytes := make([]byte, displayCodeBytes)
	pollBytes := make([]byte, displayPollTokenBytes)
	if _, err := rand.Read(codeBytes); err != nil {
		return "", "", err
	}
	if _, err := rand.Read(pollBytes); err != nil {
		return "", "", err
	}
	code = displayCodeEncoding.EncodeToString(codeBytes)
	pollToken = hex.EncodeToString(pollBytes)

	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	s.pruneLocked(now)
	if len(s.byPoll) >= maxPendingDisplaySignIns {
		return "", "", errDisplaySignInsFull
	}
	pending := &pendingDisplaySignIn{codeHash: secretHash(code), expires: now.Add(displaySignInTTL)}
	s.byPoll[secretHash(pollToken)] = pending
	s.byCode[pending.codeHash] = secretHash(pollToken)
	return code, pollToken, nil
}

// approve gives the screen showing code to userID. A code approves once.
func (s *displaySignIns) approve(code string, userID int64) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pruneLocked(s.now())
	poll, ok := s.byCode[secretHash(strings.ToLower(strings.TrimSpace(code)))]
	if !ok {
		return errDisplayCodeInvalid
	}
	pending := s.byPoll[poll]
	if pending.approvedBy != 0 {
		return errDisplayCodeInvalid
	}
	pending.approvedBy = userID
	return nil
}

// claim returns the account that approved the screen holding pollToken and
// forgets the sign-in, or 0 while no phone has approved it yet.
func (s *displaySignIns) claim(pollToken string) (int64, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pruneLocked(s.now())
	poll := secretHash(pollToken)
	pending, ok := s.byPoll[poll]
	if !ok {
		return 0, errDisplayCodeInvalid
	}
	if pending.approvedBy == 0 {
		return 0, nil
	}
	s.removeLocked(poll, pending)
	return pending.approvedBy, nil
}

// displaySignInStarted is what POST /auth/display-sign-in answers.
type displaySignInStarted struct {
	// Code goes into the QR code the screen shows, as the displayCode query
	// parameter of the app's /display-sign-in page.
	Code string `json:"code"`
	// PollToken stays on the screen. It collects the session once a phone
	// approves the code.
	PollToken string `json:"pollToken"`
	// ExpiresIn is how many seconds the code lasts.
	ExpiresIn int `json:"expiresIn"`
}

// displayApproveBody is what POST /auth/display-sign-in/approve reads.
type displayApproveBody struct {
	Code string `json:"code" binding:"required"`
}

// displayClaimBody is what POST /auth/display-sign-in/claim reads.
type displayClaimBody struct {
	PollToken string `json:"pollToken" binding:"required"`
}

// displayClaimResponse is the answer to a claim: waiting until a phone
// approves, then the session's token.
type displayClaimResponse struct {
	// Waiting is true until a phone approves the code.
	Waiting bool `json:"waiting,omitempty"`
	// Token is the display session, also set as the session cookie.
	Token string `json:"token,omitempty"`
}

func (r *router) startDisplaySignIn(_ *gin.Context) *serverutil.Response {
	code, pollToken, err := r.displaySignIns.start()
	if errors.Is(err, errDisplaySignInsFull) {
		return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(displaySignInStarted{
		Code:      code,
		PollToken: pollToken,
		ExpiresIn: int(displaySignInTTL / time.Second),
	})
}

func (r *router) approveDisplaySignIn(c *gin.Context) *serverutil.Response {
	userID, failed := apiutil.CallerID(c)
	if failed != nil {
		return failed
	}
	var req displayApproveBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := r.displaySignIns.approve(req.Code, userID); err != nil {
		return serverutil.NotFound(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) claimDisplaySignIn(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req displayClaimBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	userID, err := r.displaySignIns.claim(req.PollToken)
	if err != nil {
		return serverutil.NotFound(err)
	}
	if userID == 0 {
		return serverutil.Accepted().WithData(displayClaimResponse{Waiting: true})
	}
	token, err := authutil.NewDisplaySession(c.Request.Context(), r.deps.Database.Queries, userID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	setSessionCookie(c, token)
	return serverutil.Ok().WithData(displayClaimResponse{Token: token})
}
