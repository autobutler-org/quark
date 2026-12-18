package auth

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base32"
	"encoding/hex"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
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
// The same codes unlock a screen that is already signed in (#4722). A frame
// asks a phone before it leaves its album or signs out, so a child or a guest
// tapping the picture cannot take it off its slideshow. An unlock code is
// started with unlock set and can only be approved as one, so the phone's
// prompt says truthfully which it is. Only the account whose session the
// screen claims with, or an admin, may approve it, and collecting it makes no
// session.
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
	// pendingKindDisplay and pendingKindConnect partition auth_pending_codes so
	// display sign-ins and connect codes never cross or share caps (#2967).
	pendingKindDisplay = "display"
	pendingKindConnect = "connect"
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
	// unlock marks a code that unlocks a signed-in screen rather than signing
	// one in (#4722).
	unlock bool
	// session is the id of the session that issued a connect code (#2345),
	// empty for a screen's sign-in.
	session string
}

// displaySignIns holds the screens waiting for a phone, keyed by the hash of
// their poll token. Only hashes are kept, so nothing here is a usable secret.
// When backed by db, rows live in PostgreSQL (auth_pending_codes) so approval,
// claiming and connect-code redemption work across instances (#2967, S16/S17).
//
// The same store, as its own instance, holds the connect codes a signed-in
// browser shows a phone (#2345); see issue and redeem.
type displaySignIns struct {
	db     *db.DatabaseSqlc
	kind   string
	mu     sync.Mutex
	byPoll map[string]*pendingDisplaySignIn
	byCode map[string]string
	now    func() time.Time
	ttl    time.Duration
}

func newDisplaySignIns() *displaySignIns {
	return newSignInStore(displaySignInTTL)
}

// newSignInStore returns an empty in-memory store whose entries last ttl.
func newSignInStore(ttl time.Duration) *displaySignIns {
	return newDBSignInStore(ttl, pendingKindDisplay, nil)
}

// newDBSignInStore returns a store backed by database when non-nil, falling
// back to memory when database is nil.
func newDBSignInStore(ttl time.Duration, kind string, database *db.DatabaseSqlc) *displaySignIns {
	var backed *db.DatabaseSqlc
	if database != nil && database.Db != nil {
		backed = database
	}
	return &displaySignIns{
		db:     backed,
		kind:   kind,
		byPoll: map[string]*pendingDisplaySignIn{},
		byCode: map[string]string{},
		now:    time.Now,
		ttl:    ttl,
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

// start registers a screen and returns its code and poll token. unlock asks
// for a code that unlocks the screen instead of signing it in.
func (s *displaySignIns) start(unlock bool) (code, pollToken string, err error) {
	return s.begin(pendingDisplaySignIn{unlock: unlock})
}

// issue registers a sign-in that userID's live session sessionID has already
// approved, and returns the one token that redeems it (#2345). Nothing is
// left to approve, so the entry's code is never handed out.
func (s *displaySignIns) issue(userID int64, sessionID string) (string, error) {
	_, token, err := s.begin(pendingDisplaySignIn{approvedBy: userID, session: sessionID})
	return token, err
}

// redeem returns the session that issued token and forgets it, so a token
// redeems once.
func (s *displaySignIns) redeem(token string) (string, error) {
	if s.db != nil {
		sessionID, err := s.db.Queries.RedeemAuthPendingCode(context.Background(), db.RedeemAuthPendingCodeParams{
			PollHash: secretHash(token),
			Kind:     s.kind,
			Now:      s.now().UTC(),
		})
		if errors.Is(err, sql.ErrNoRows) {
			return "", errDisplayCodeInvalid
		}
		if err != nil {
			return "", err
		}
		return sessionID, nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pruneLocked(s.now())
	poll := secretHash(token)
	pending, ok := s.byPoll[poll]
	if !ok || pending.session == "" {
		return "", errDisplayCodeInvalid
	}
	s.removeLocked(poll, pending)
	return pending.session, nil
}

// begin stores pending under a new code and poll token.
func (s *displaySignIns) begin(pending pendingDisplaySignIn) (code, pollToken string, err error) {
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

	if s.db != nil {
		ctx := context.Background()
		now := s.now().UTC()
		var full bool
		if err := db.InTx(ctx, s.db.Db, func(q db.Querier) error {
			if err := q.LockAuthPendingCodes(ctx, s.kind); err != nil {
				return err
			}
			if err := q.DeleteExpiredAuthPendingCodes(ctx, db.DeleteExpiredAuthPendingCodesParams{
				Kind: s.kind,
				Now:  now,
			}); err != nil {
				return err
			}
			count, err := q.CountAuthPendingCodes(ctx, s.kind)
			if err != nil {
				return err
			}
			if count >= maxPendingDisplaySignIns {
				full = true
				return nil
			}
			return q.InsertAuthPendingCode(ctx, db.InsertAuthPendingCodeParams{
				PollHash:   secretHash(pollToken),
				Kind:       s.kind,
				CodeHash:   secretHash(code),
				ApprovedBy: pending.approvedBy,
				Unlock:     pending.unlock,
				SessionID:  pending.session,
				ExpiresAt:  now.Add(s.ttl),
			})
		}); err != nil {
			return "", "", err
		}
		if full {
			return "", "", errDisplaySignInsFull
		}
		return code, pollToken, nil
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	s.pruneLocked(now)
	if len(s.byPoll) >= maxPendingDisplaySignIns {
		return "", "", errDisplaySignInsFull
	}
	pending.codeHash, pending.expires = secretHash(code), now.Add(s.ttl)
	s.byPoll[secretHash(pollToken)] = &pending
	s.byCode[pending.codeHash] = secretHash(pollToken)
	return code, pollToken, nil
}

// approve gives the screen showing code to userID. A code approves once, and
// only as what it was started as: unlock must match.
func (s *displaySignIns) approve(code string, userID int64, unlock bool) error {
	if s.db != nil {
		_, err := s.db.Queries.ApproveAuthPendingCode(context.Background(), db.ApproveAuthPendingCodeParams{
			UserID:   userID,
			Kind:     s.kind,
			CodeHash: secretHash(strings.ToLower(strings.TrimSpace(code))),
			Now:      s.now().UTC(),
			Unlock:   unlock,
		})
		if errors.Is(err, sql.ErrNoRows) {
			return errDisplayCodeInvalid
		}
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pruneLocked(s.now())
	poll, ok := s.byCode[secretHash(strings.ToLower(strings.TrimSpace(code)))]
	if !ok {
		return errDisplayCodeInvalid
	}
	pending := s.byPoll[poll]
	if pending.approvedBy != 0 || pending.unlock != unlock {
		return errDisplayCodeInvalid
	}
	pending.approvedBy = userID
	return nil
}

// claim returns the account that approved the screen holding pollToken, and
// whether the code was an unlock, and forgets it; the account is 0 while no
// phone has approved it yet.
func (s *displaySignIns) claim(pollToken string) (int64, bool, error) {
	if s.db != nil {
		ctx := context.Background()
		pollHash := secretHash(pollToken)
		now := s.now().UTC()
		var (
			approvedBy int64
			unlock     bool
			invalid    bool
		)
		if err := db.InTx(ctx, s.db.Db, func(q db.Querier) error {
			row, err := q.GetAuthPendingCodeForUpdate(ctx, db.GetAuthPendingCodeForUpdateParams{
				PollHash: pollHash,
				Kind:     s.kind,
			})
			if errors.Is(err, sql.ErrNoRows) {
				invalid = true
				return nil
			}
			if err != nil {
				return err
			}
			if !now.Before(row.ExpiresAt) {
				if err := q.DeleteAuthPendingCode(ctx, pollHash); err != nil {
					return err
				}
				invalid = true
				return nil
			}
			if row.SessionID != "" {
				invalid = true
				return nil
			}
			if row.ApprovedBy == 0 {
				unlock = row.Unlock
				return nil
			}
			if err := q.DeleteAuthPendingCode(ctx, pollHash); err != nil {
				return err
			}
			approvedBy = row.ApprovedBy
			unlock = row.Unlock
			return nil
		}); err != nil {
			return 0, false, err
		}
		if invalid {
			return 0, false, errDisplayCodeInvalid
		}
		return approvedBy, unlock, nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pruneLocked(s.now())
	poll := secretHash(pollToken)
	pending, ok := s.byPoll[poll]
	// A connect code is redeemed, never claimed as a screen's session.
	if !ok || pending.session != "" {
		return 0, false, errDisplayCodeInvalid
	}
	if pending.approvedBy == 0 {
		return 0, pending.unlock, nil
	}
	s.removeLocked(poll, pending)
	return pending.approvedBy, pending.unlock, nil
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

// displayStartBody is what POST /auth/display-sign-in reads. The body is
// optional; without one the code signs a screen in.
type displayStartBody struct {
	// Unlock asks for a code that unlocks a screen already signed in, before
	// it leaves its album or signs out (#4722).
	Unlock bool `json:"unlock,omitempty"`
}

// displayApproveBody is what POST /auth/display-sign-in/approve reads.
type displayApproveBody struct {
	Code string `json:"code" binding:"required"`
	// Unlock says the phone is approving an unlock code (#4722). It must
	// match what the screen asked for, so a phone told it is unlocking a
	// screen can never sign one in instead.
	Unlock bool `json:"unlock,omitempty"`
}

// displayClaimBody is what POST /auth/display-sign-in/claim reads.
type displayClaimBody struct {
	PollToken string `json:"pollToken" binding:"required"`
	// Keep lists the display sessions the screen already holds, other
	// people's sign-ins on a shared screen (#3438). Unless an admin lets
	// screens be shared, the claim ends every one of them, so a screen holds
	// one person. Shared, it ends only the one of the person signing in again.
	// At most 16, which bounds the work an unauthenticated claim can ask for.
	Keep []string `json:"keep,omitempty" binding:"max=16"`
}

// displayClaimResponse is the answer to a claim: waiting until a phone
// approves, then the session's token.
type displayClaimResponse struct {
	// Waiting is true until a phone approves the code.
	Waiting bool `json:"waiting,omitempty"`
	// Token is the display session. The screen sends it as a Bearer token, or
	// as the token query parameter on a photo's address.
	Token string `json:"token,omitempty"`
	// UserID and Name say whose session Token is, for a shared screen's
	// picker (#3438).
	UserID int64  `json:"userId,omitempty"`
	Name   string `json:"name,omitempty"`
	// Shared is whether the screen may keep the other sign-ins it named in
	// keep, those of other people (#3438). False when an admin has not let
	// screens be shared: the claim has ended them all.
	Shared bool `json:"shared,omitempty"`
	// Unlocked is true when an unlock code was approved by the account the
	// screen claimed with, or by an admin (#4722). No token comes with it.
	Unlocked bool `json:"unlocked,omitempty"`
}

// errDisplayUnlockRefused is answered when a phone of another account, not an
// admin, approved a screen's unlock code.
var errDisplayUnlockRefused = errors.New("only the account on this screen, or an admin, can unlock it")

func (r *router) startDisplaySignIn(c *gin.Context) *serverutil.Response {
	var req displayStartBody
	if c.Request.ContentLength != 0 {
		if err := c.ShouldBindJSON(&req); err != nil {
			return serverutil.BadRequest(err)
		}
	}
	code, pollToken, err := r.displaySignIns.start(req.Unlock)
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
	if err := r.displaySignIns.approve(req.Code, userID, req.Unlock); err != nil {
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
	userID, unlock, err := r.displaySignIns.claim(req.PollToken)
	if err != nil {
		return serverutil.NotFound(err)
	}
	if userID == 0 {
		return serverutil.Accepted().WithData(displayClaimResponse{Waiting: true})
	}
	if unlock {
		return r.claimUnlock(c, userID)
	}
	ctx := c.Request.Context()
	queries := r.deps.Database.Queries
	user, err := queries.GetUserByID(ctx, userID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	shared := r.deps.Settings.GetSharedScreens()
	r.endScreenSignIns(c, req.Keep, userID, shared)
	token, err := authutil.NewDisplaySession(ctx, queries, userID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	// No cookie (#3438): a shared screen holds several people's sessions and
	// names the one it shows on every request, and a cookie would be sent
	// beside it, with the photos then read as whoever signed in last.
	return serverutil.Ok().WithData(displayClaimResponse{Token: token, UserID: userID, Name: user.Username, Shared: shared})
}

// endScreenSignIns ends the display sessions a screen named in keep that it
// may not hold beside userID's new one (#3438). On a screen nobody has let be
// shared, that is all of them, so the person who was on it is signed out. On a
// shared screen it is only userID's own earlier one, so each person is on it
// once. Only display sessions are ended: a full session named here is left
// alone, so a claim cannot be used to sign anyone out of the app.
func (r *router) endScreenSignIns(c *gin.Context, keep []string, userID int64, shared bool) {
	ctx := c.Request.Context()
	queries := r.deps.Database.Queries
	for _, token := range keep {
		if !authutil.IsDisplaySession(token) {
			continue
		}
		if shared {
			if _, owner, err := authutil.ValidateSession(ctx, queries, token); err != nil || owner != userID {
				continue
			}
		}
		if err := authutil.Logout(ctx, queries, token); err != nil {
			slog.Warn("display sign-in: could not end a screen's earlier sign-in", "error", err)
		}
	}
}

// claimUnlock answers a screen whose unlock code userID approved (#4722). The
// screen claims with its own session, as a Bearer token or the cookie of a
// typed sign-in, and the unlock holds when userID owns that session or is an
// admin. A screen with no valid session can only be unlocked by an admin.
func (r *router) claimUnlock(c *gin.Context, userID int64) *serverutil.Response {
	ctx := c.Request.Context()
	queries := r.deps.Database.Queries
	token := strings.TrimPrefix(c.GetHeader("Authorization"), "Bearer ")
	if token == c.GetHeader("Authorization") {
		token, _ = c.Cookie(sessionCookieName)
	}
	if token != "" {
		_, owner, err := authutil.ValidateSession(ctx, queries, token)
		if errors.Is(err, authutil.ErrUnavailable) {
			return serverutil.InternalServerError(err)
		}
		if err == nil && owner == userID {
			return serverutil.Ok().WithData(displayClaimResponse{Unlocked: true})
		}
	}
	user, err := queries.GetUserByID(ctx, userID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	admin, err := authutil.IsAdmin(ctx, queries, user.Username)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if !admin {
		return serverutil.Forbidden(errDisplayUnlockRefused)
	}
	return serverutil.Ok().WithData(displayClaimResponse{Unlocked: true})
}
