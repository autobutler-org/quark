package webdav

// cspell:ignore xwebdav

import (
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	xwebdav "golang.org/x/net/webdav"
)

const (
	// MaxLockDuration caps every WebDAV lock timeout (including Timeout: Infinite).
	MaxLockDuration = 10 * time.Minute
	// MaxLocksPerUser caps concurrent active locks held by a single account.
	MaxLocksPerUser = 1000
	// unmatchableToken replaces another user's lock token so Confirm rejects it
	// without leaking whether the token exists.
	unmatchableToken = "urn:quark:invalid-lock-token"
)

type lockMeta struct {
	userID    int64
	serial    string
	root      string
	ownerXML  string
	expiresAt time.Time
	zeroDepth bool
}

// LockManager wraps golang.org/x/net/webdav.NewMemLS with per-user lock token
// ownership, drive-serial path scoping, timeout capping, and per-user lock caps.
type LockManager struct {
	mu     sync.Mutex
	ls     xwebdav.LockSystem
	tokens map[string]lockMeta
	now    func() time.Time
}

// NewLockManager returns an initialized in-memory WebDAV lock manager.
func NewLockManager() *LockManager {
	return &LockManager{
		ls:     xwebdav.NewMemLS(),
		tokens: make(map[string]lockMeta),
		now:    time.Now,
	}
}

func (m *LockManager) currentTime() time.Time {
	if m != nil && m.now != nil {
		return m.now()
	}
	return time.Now()
}

// ForRequest returns a LockSystem view scoped to userID and drive serial.
func (m *LockManager) ForRequest(userID int64, serial string) xwebdav.LockSystem {
	return &userLockSystem{
		manager: m,
		userID:  userID,
		serial:  serial,
	}
}

// OwnerXMLFor returns the lock's owner XML for viewerUserID on (serial, rel).
// When the lock belongs to a different user, the owner XML is stripped to avoid
// leaking computer or account names across household members.
func (m *LockManager) OwnerXMLFor(viewerUserID int64, serial, rel string) (ownerXML string, locked bool) {
	if m == nil {
		return "", false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	now := m.currentTime()
	m.pruneExpiredLocked(now)
	target := lockPath(serial, rel)
	for _, meta := range m.tokens {
		if meta.serial != serial {
			continue
		}
		metaPath := lockPath(meta.serial, meta.root)
		if target == metaPath || (!meta.zeroDepth && (metaPath == lockPrefix(serial) || strings.HasPrefix(target, metaPath+"/"))) {
			if meta.userID == viewerUserID {
				return meta.ownerXML, true
			}
			return "", true
		}
	}
	return "", false
}

// ConfirmRequest confirms locks for a Quark write handler (PUT, DELETE, MKCOL,
// MOVE, COPY). When the request carries an If header, conditions are evaluated
// against the caller's own lock tokens; otherwise temporary zero-depth locks
// check that no other client currently holds a conflicting lock on src or dst.
func (m *LockManager) ConfirmRequest(
	r *http.Request,
	userID int64,
	srcSerial, srcRel string,
	dstSerial, dstRel string,
	resolveHref func(hrefPath string) (serial, rel string, ok bool),
) (release func(), status int, err error) {
	if m == nil {
		return func() {}, 0, nil
	}
	now := m.currentTime()
	srcPath := ""
	if srcRel != "" || srcSerial != "" {
		srcPath = lockPath(srcSerial, srcRel)
	}
	dstPath := ""
	if dstRel != "" || dstSerial != "" {
		dstPath = lockPath(dstSerial, dstRel)
	}

	hdr := r.Header.Get("If")
	if hdr == "" {
		var srcTok, dstTok string
		if srcPath != "" {
			srcTok, err = m.ls.Create(now, xwebdav.LockDetails{
				Root:      srcPath,
				Duration:  MaxLockDuration,
				ZeroDepth: true,
			})
			if err != nil {
				if err == xwebdav.ErrLocked {
					return nil, xwebdav.StatusLocked, err
				}
				return nil, http.StatusInternalServerError, err
			}
		}
		if dstPath != "" && dstPath != srcPath {
			dstTok, err = m.ls.Create(now, xwebdav.LockDetails{
				Root:      dstPath,
				Duration:  MaxLockDuration,
				ZeroDepth: true,
			})
			if err != nil {
				if srcTok != "" {
					_ = m.ls.Unlock(now, srcTok)
				}
				if err == xwebdav.ErrLocked {
					return nil, xwebdav.StatusLocked, err
				}
				return nil, http.StatusInternalServerError, err
			}
		}
		return func() {
			if dstTok != "" {
				_ = m.ls.Unlock(m.currentTime(), dstTok)
			}
			if srcTok != "" {
				_ = m.ls.Unlock(m.currentTime(), srcTok)
			}
		}, 0, nil
	}

	ih, ok := parseIfHeader(hdr)
	if !ok {
		return nil, http.StatusBadRequest, errInvalidIfHeader
	}
	for _, list := range ih.lists {
		lockSrc := srcPath
		if list.resourceTag != "" {
			u, err := url.Parse(list.resourceTag)
			if err != nil {
				continue
			}
			if u.Host != "" && u.Host != r.Host {
				continue
			}
			ser, rel, ok := resolveHref(u.Path)
			if !ok {
				continue
			}
			lockSrc = lockPath(ser, rel)
		}
		filtered := m.filterConditionsForUser(now, userID, list.conditions)
		relFn, err := m.ls.Confirm(now, lockSrc, dstPath, filtered...)
		if err == xwebdav.ErrConfirmationFailed {
			continue
		}
		if err != nil {
			return nil, http.StatusInternalServerError, err
		}
		return relFn, 0, nil
	}
	return nil, http.StatusPreconditionFailed, xwebdav.ErrLocked
}

func (m *LockManager) pruneExpiredLocked(now time.Time) {
	for tok, meta := range m.tokens {
		if !now.Before(meta.expiresAt) {
			delete(m.tokens, tok)
		}
	}
}

func (m *LockManager) countUserLocksLocked(userID int64) int {
	n := 0
	for _, meta := range m.tokens {
		if meta.userID == userID {
			n++
		}
	}
	return n
}

func (m *LockManager) filterConditionsForUser(now time.Time, userID int64, conditions []xwebdav.Condition) []xwebdav.Condition {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.pruneExpiredLocked(now)
	out := make([]xwebdav.Condition, len(conditions))
	for i, c := range conditions {
		if c.Token != "" {
			meta, ok := m.tokens[c.Token]
			if !ok || meta.userID != userID {
				c.Token = unmatchableToken
			}
		}
		out[i] = c
	}
	return out
}

func clampLockDuration(d time.Duration) time.Duration {
	if d <= 0 || d > MaxLockDuration {
		return MaxLockDuration
	}
	return d
}

func lockPrefix(serial string) string {
	if serial == "" {
		return "/_internal"
	}
	return "/_drive_" + serial
}

func lockPath(serial, rel string) string {
	clean := accessutil.Canonical(rel)
	if clean == "" {
		return lockPrefix(serial)
	}
	return lockPrefix(serial) + "/" + clean
}

type userLockSystem struct {
	manager *LockManager
	userID  int64
	serial  string
}

func (u *userLockSystem) Confirm(now time.Time, name0, name1 string, conditions ...xwebdav.Condition) (func(), error) {
	if u.manager.now != nil {
		now = u.manager.now()
	}
	p0 := ""
	if name0 != "" {
		p0 = lockPath(u.serial, name0)
	}
	p1 := ""
	if name1 != "" {
		p1 = lockPath(u.serial, name1)
	}
	filtered := u.manager.filterConditionsForUser(now, u.userID, conditions)
	return u.manager.ls.Confirm(now, p0, p1, filtered...)
}

func (u *userLockSystem) Create(now time.Time, details xwebdav.LockDetails) (string, error) {
	if u.manager.now != nil {
		now = u.manager.now()
	}
	u.manager.mu.Lock()
	defer u.manager.mu.Unlock()
	u.manager.pruneExpiredLocked(now)
	if u.manager.countUserLocksLocked(u.userID) >= MaxLocksPerUser {
		return "", xwebdav.ErrLocked
	}
	origRoot := accessutil.Canonical(details.Root)
	details.Duration = clampLockDuration(details.Duration)
	details.Root = lockPath(u.serial, origRoot)
	token, err := u.manager.ls.Create(now, details)
	if err != nil {
		return "", err
	}
	u.manager.tokens[token] = lockMeta{
		userID:    u.userID,
		serial:    u.serial,
		root:      origRoot,
		ownerXML:  details.OwnerXML,
		expiresAt: now.Add(details.Duration),
		zeroDepth: details.ZeroDepth,
	}
	return token, nil
}

func (u *userLockSystem) Refresh(now time.Time, token string, duration time.Duration) (xwebdav.LockDetails, error) {
	if u.manager.now != nil {
		now = u.manager.now()
	}
	u.manager.mu.Lock()
	defer u.manager.mu.Unlock()
	u.manager.pruneExpiredLocked(now)
	meta, ok := u.manager.tokens[token]
	if !ok || meta.userID != u.userID || meta.serial != u.serial {
		return xwebdav.LockDetails{}, xwebdav.ErrNoSuchLock
	}
	duration = clampLockDuration(duration)
	details, err := u.manager.ls.Refresh(now, token, duration)
	if err != nil {
		if err == xwebdav.ErrNoSuchLock {
			delete(u.manager.tokens, token)
		}
		return xwebdav.LockDetails{}, err
	}
	meta.expiresAt = now.Add(duration)
	u.manager.tokens[token] = meta
	details.Root = "/" + meta.root
	return details, nil
}

func (u *userLockSystem) Unlock(now time.Time, token string) error {
	if u.manager.now != nil {
		now = u.manager.now()
	}
	u.manager.mu.Lock()
	defer u.manager.mu.Unlock()
	u.manager.pruneExpiredLocked(now)
	meta, ok := u.manager.tokens[token]
	if !ok || meta.userID != u.userID || meta.serial != u.serial {
		return xwebdav.ErrNoSuchLock
	}
	err := u.manager.ls.Unlock(now, token)
	if err == nil || err == xwebdav.ErrNoSuchLock {
		delete(u.manager.tokens, token)
	}
	return err
}

// RFC 4918 §10.4 If header parser producing xwebdav.Condition lists.

var errInvalidIfHeader = xwebdav.ErrConfirmationFailed

type ifHeader struct {
	lists []ifList
}

type ifList struct {
	resourceTag string
	conditions  []xwebdav.Condition
}

func parseIfHeader(httpHeader string) (ifHeader, bool) {
	s := strings.TrimSpace(httpHeader)
	switch tokType, _, _ := lexIf(s); tokType {
	case '(':
		return parseIfNoTagLists(s)
	case ifAngleToken:
		return parseIfTaggedLists(s)
	default:
		return ifHeader{}, false
	}
}

func parseIfNoTagLists(s string) (ifHeader, bool) {
	var h ifHeader
	for {
		l, rem, ok := parseIfList(s)
		if !ok {
			return ifHeader{}, false
		}
		h.lists = append(h.lists, l)
		if rem == "" {
			return h, true
		}
		s = rem
	}
}

func parseIfTaggedLists(s string) (ifHeader, bool) {
	var h ifHeader
	resourceTag, n := "", 0
	for first := true; ; first = false {
		tokType, tokStr, rem := lexIf(s)
		switch tokType {
		case ifAngleToken:
			if !first && n == 0 {
				return ifHeader{}, false
			}
			resourceTag, n = tokStr, 0
			s = rem
		case '(':
			n++
			l, rem, ok := parseIfList(s)
			if !ok {
				return ifHeader{}, false
			}
			l.resourceTag = resourceTag
			h.lists = append(h.lists, l)
			if rem == "" {
				return h, true
			}
			s = rem
		default:
			return ifHeader{}, false
		}
	}
}

func parseIfList(s string) (ifList, string, bool) {
	tokType, _, s := lexIf(s)
	if tokType != '(' {
		return ifList{}, "", false
	}
	var l ifList
	for {
		tokType, _, rem := lexIf(s)
		if tokType == ')' {
			if len(l.conditions) == 0 {
				return ifList{}, "", false
			}
			return l, rem, true
		}
		c, rem, ok := parseIfCondition(s)
		if !ok {
			return ifList{}, "", false
		}
		l.conditions = append(l.conditions, c)
		s = rem
	}
}

func parseIfCondition(s string) (xwebdav.Condition, string, bool) {
	var c xwebdav.Condition
	tokType, tokStr, s := lexIf(s)
	if tokType == ifNotToken {
		c.Not = true
		tokType, tokStr, s = lexIf(s)
	}
	switch tokType {
	case ifStrToken, ifAngleToken:
		c.Token = tokStr
	case ifSquareToken:
		c.ETag = tokStr
	default:
		return xwebdav.Condition{}, "", false
	}
	return c, s, true
}

const (
	ifErrToken    = rune(-1)
	ifEOFToken    = rune(-2)
	ifStrToken    = rune(-3)
	ifNotToken    = rune(-4)
	ifAngleToken  = rune(-5)
	ifSquareToken = rune(-6)
)

func lexIf(s string) (tokType rune, tokStr, rem string) {
	for len(s) > 0 && (s[0] == '\t' || s[0] == ' ') {
		s = s[1:]
	}
	if len(s) == 0 {
		return ifEOFToken, "", ""
	}
	i := 0
	for ; i < len(s); i++ {
		switch s[i] {
		case '\t', ' ', '(', ')', '<', '>', '[', ']':
			goto doneWord
		}
	}
doneWord:
	if i != 0 {
		tokStr, rem = s[:i], s[i:]
		if tokStr == "Not" {
			return ifNotToken, "", rem
		}
		return ifStrToken, tokStr, rem
	}
	switch s[0] {
	case '<':
		j := strings.IndexByte(s, '>')
		if j < 0 {
			return ifErrToken, "", ""
		}
		return ifAngleToken, s[1:j], s[j+1:]
	case '[':
		j := strings.IndexByte(s, ']')
		if j < 0 {
			return ifErrToken, "", ""
		}
		return ifSquareToken, s[1:j], s[j+1:]
	default:
		return rune(s[0]), "", s[1:]
	}
}
