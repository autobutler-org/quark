package webdav

// cspell:ignore xwebdav lockroot

import (
	"net/http"
	"net/url"
	"slices"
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

// ActiveLock describes an active WebDAV lock as visible to a specific viewer.
// When OwnedByViewer is false, OwnerXML and Token are omitted so household
// members cannot read another user's computer/account owner XML or lock token.
type ActiveLock struct {
	Root             string
	ZeroDepth        bool
	RemainingSeconds int64
	OwnerXML         string
	Token            string
	OwnedByViewer    bool
}

// ForRequest returns a LockSystem view scoped to userID and drive serial.
func (m *LockManager) ForRequest(userID int64, serial string) xwebdav.LockSystem {
	return &userLockSystem{
		manager: m,
		userID:  userID,
		serial:  serial,
	}
}

// ForPathRequest returns a LockSystem view scoped to userID, drive serial,
// mount prefix, and request relative path. UNLOCK verifies the request path is
// covered by the lock (RFC 4918 §9.11), and Refresh emits the full DAV URI in
// lockroot.
func (m *LockManager) ForPathRequest(userID int64, serial, prefix, reqRel string) xwebdav.LockSystem {
	return &userLockSystem{
		manager:    m,
		userID:     userID,
		serial:     serial,
		prefix:     prefix,
		reqRel:     accessutil.Canonical(reqRel),
		hasReqPath: true,
	}
}

// ActiveLocksFor returns active locks covering (serial, rel) visible to
// viewerUserID, ordered deterministically by root path then token. For locks
// owned by another user, OwnerXML and Token are stripped.
func (m *LockManager) ActiveLocksFor(viewerUserID int64, serial, rel string) []ActiveLock {
	if m == nil {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	now := m.currentTime()
	m.pruneExpiredLocked(now)

	target := lockPath(serial, rel)
	var out []ActiveLock
	for token, meta := range m.tokens {
		if meta.serial != serial {
			continue
		}
		if !lockCoversTarget(meta, target) {
			continue
		}
		rem := int64(meta.expiresAt.Sub(now) / time.Second)
		if rem < 1 {
			rem = 1
		}
		al := ActiveLock{
			Root:             meta.root,
			ZeroDepth:        meta.zeroDepth,
			RemainingSeconds: rem,
			OwnedByViewer:    meta.userID == viewerUserID,
		}
		if al.OwnedByViewer {
			al.OwnerXML = meta.ownerXML
			al.Token = token
		}
		out = append(out, al)
	}
	slices.SortFunc(out, func(a, b ActiveLock) int {
		if c := strings.Compare(a.Root, b.Root); c != 0 {
			return c
		}
		return strings.Compare(a.Token, b.Token)
	})
	return out
}

// ReleaseSubtree removes all locks rooted at or beneath (serial, rel). Callers
// must release any active ConfirmRequest hold first so underlying locks are
// not held when unlocked (RFC 4918 §7.6 / §7.7 for DELETE and MOVE).
func (m *LockManager) ReleaseSubtree(serial, rel string) {
	if m == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	now := m.currentTime()
	m.pruneExpiredLocked(now)
	cleanRel := accessutil.Canonical(rel)
	for token, meta := range m.tokens {
		if meta.serial != serial {
			continue
		}
		if cleanRel == "" || meta.root == cleanRel || strings.HasPrefix(meta.root, cleanRel+"/") {
			_ = m.ls.Unlock(now, token)
			delete(m.tokens, token)
		}
	}
}

func lockCoversTarget(meta lockMeta, target string) bool {
	metaPath := lockPath(meta.serial, meta.root)
	if target == metaPath {
		return true
	}
	if meta.zeroDepth {
		return false
	}
	return metaPath == lockPrefix(meta.serial) || strings.HasPrefix(target, metaPath+"/")
}

// OwnerXMLFor returns the lock's owner XML for viewerUserID on (serial, rel).
// When the lock belongs to a different user, the owner XML is stripped to avoid
// leaking computer or account names across household members.
func (m *LockManager) OwnerXMLFor(viewerUserID int64, serial, rel string) (ownerXML string, locked bool) {
	locks := m.ActiveLocksFor(viewerUserID, serial, rel)
	if len(locks) == 0 {
		return "", false
	}
	for _, al := range locks {
		if al.OwnedByViewer && al.OwnerXML != "" {
			return al.OwnerXML, true
		}
	}
	return "", true
}

// ConfirmRequest confirms locks for a Quark write handler (PUT, DELETE, MKCOL,
// MOVE, COPY). It answers two separate questions (RFC 4918 §10.4):
//
//   - When the request carries an If header, one of its lists must hold. A list
//     tagged with a resource is about that resource, which need not be src or
//     dst; an untagged one is about src or dst.
//   - Whatever the If header is about, src, dst, and any locked descendant
//     beneath either must each be unlocked or locked by the caller with its
//     token submitted in the header.
//
// src, dst, and any confirmed descendant locks stay guarded until release is
// called.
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
	var targets []string
	if srcRel != "" || srcSerial != "" {
		targets = append(targets, lockPath(srcSerial, srcRel))
	}
	if dstRel != "" || dstSerial != "" {
		if dst := lockPath(dstSerial, dstRel); !slices.Contains(targets, dst) {
			targets = append(targets, dst)
		}
	}

	var submitted []xwebdav.Condition
	if hdr := r.Header.Get("If"); hdr != "" {
		ih, ok := parseIfHeader(hdr)
		if !ok {
			return nil, http.StatusBadRequest, errInvalidIfHeader
		}
		holds := false
		for _, list := range ih.lists {
			conditions := m.filterConditionsForUser(now, userID, list.conditions)
			submitted = append(submitted, conditions...)
			if holds {
				continue
			}
			about := targets
			if list.resourceTag != "" {
				tagged, ok := resolveTag(r, list.resourceTag, resolveHref)
				if !ok {
					continue
				}
				about = []string{tagged}
			}
			if holds, err = m.listHolds(now, about, conditions); err != nil {
				return nil, http.StatusInternalServerError, err
			}
		}
		if !holds {
			return nil, http.StatusPreconditionFailed, xwebdav.ErrLocked
		}
	}

	releaseAll, err := m.guard(now, targets, m.descendantLocks(now, targets), submitted)
	if err == xwebdav.ErrLocked {
		return nil, xwebdav.StatusLocked, err
	}
	if err != nil {
		return nil, http.StatusInternalServerError, err
	}
	var once sync.Once
	return func() { once.Do(releaseAll) }, 0, nil
}

// resolveTag returns the lock path of the resource an If header's tag names,
// or false when it is not on this Quark's drives.
func resolveTag(r *http.Request, tag string, resolveHref func(string) (serial, rel string, ok bool)) (string, bool) {
	u, err := url.Parse(tag)
	if err != nil || (u.Host != "" && !strings.EqualFold(u.Host, r.Host)) {
		return "", false
	}
	serial, rel, ok := resolveHref(u.Path)
	if !ok {
		return "", false
	}
	return lockPath(serial, rel), true
}

// listHolds reports whether conditions name a lock covering one of paths.
func (m *LockManager) listHolds(now time.Time, paths []string, conditions []xwebdav.Condition) (bool, error) {
	for _, p := range paths {
		release, err := m.ls.Confirm(now, p, "", conditions...)
		if err == nil {
			release()
			return true, nil
		}
		if err != xwebdav.ErrConfirmationFailed {
			return false, err
		}
	}
	return false, nil
}

// descendantLocks returns the sorted lock paths of active locks rooted strictly
// beneath any of paths that do not already cover one of paths. Deleting, moving
// or replacing a folder requires a submitted lock token for every lock inside it.
func (m *LockManager) descendantLocks(now time.Time, paths []string) []string {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.pruneExpiredLocked(now)
	var out []string
	for _, meta := range m.tokens {
		locked := lockPath(meta.serial, meta.root)
		beneath := false
		for _, p := range paths {
			if strings.HasPrefix(locked, p+"/") {
				beneath = true
				break
			}
		}
		if !beneath {
			continue
		}
		coversTarget := false
		for _, p := range paths {
			if lockCoversTarget(meta, p) {
				coversTarget = true
				break
			}
		}
		if !coversTarget && !slices.Contains(out, locked) {
			out = append(out, locked)
		}
	}
	slices.Sort(out)
	return out
}

// isLocked reports whether any active lock covers target.
func (m *LockManager) isLocked(now time.Time, target string) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.pruneExpiredLocked(now)
	for _, meta := range m.tokens {
		if lockCoversTarget(meta, target) {
			return true
		}
	}
	return false
}

// guard holds every one of paths (at most two) and every locked descendant
// path until the returned release is called: by the lock conditions name when
// one covers it, and otherwise (for paths) by a temporary zero-depth lock. It
// is [xwebdav.ErrLocked] when a target or descendant lock is not satisfied by
// conditions.
func (m *LockManager) guard(now time.Time, paths, descendants []string, conditions []xwebdav.Condition) (func(), error) {
	var releases []func()
	releaseAll := func() {
		for _, release := range slices.Backward(releases) {
			release()
		}
	}
	guarded := false
	if len(paths) == 2 {
		// One lock can cover both, and holding it twice would fail.
		release, err := m.ls.Confirm(now, paths[0], paths[1], conditions...)
		if err == nil {
			releases = append(releases, release)
			guarded = true
		} else if err != xwebdav.ErrConfirmationFailed {
			return nil, err
		}
	}
	if !guarded {
		for _, p := range paths {
			release, err := m.ls.Confirm(now, p, "", conditions...)
			if err == xwebdav.ErrConfirmationFailed {
				var token string
				token, err = m.ls.Create(now, xwebdav.LockDetails{
					Root:      p,
					Duration:  MaxLockDuration,
					ZeroDepth: true,
				})
				release = func() { _ = m.ls.Unlock(m.currentTime(), token) }
			}
			if err != nil {
				releaseAll()
				return nil, err
			}
			releases = append(releases, release)
		}
	}
	for _, d := range descendants {
		release, err := m.ls.Confirm(now, d, "", conditions...)
		if err != nil {
			if err == xwebdav.ErrConfirmationFailed && !m.isLocked(now, d) {
				continue
			}
			releaseAll()
			if err == xwebdav.ErrConfirmationFailed {
				return nil, xwebdav.ErrLocked
			}
			return nil, err
		}
		releases = append(releases, release)
	}
	return releaseAll, nil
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
	manager    *LockManager
	userID     int64
	serial     string
	prefix     string
	reqRel     string
	hasReqPath bool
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
	// A tagged If list makes name0 the tagged resource, not the one written to.
	if u.hasReqPath {
		reqTarget := lockPath(u.serial, u.reqRel)
		if u.manager.isLocked(now, reqTarget) && p0 != reqTarget && p1 != reqTarget {
			switch {
			case p1 == "":
				p1 = reqTarget
			case p0 == "":
				p0 = reqTarget
			default:
				relReq, err := u.manager.ls.Confirm(now, reqTarget, "", filtered...)
				if err != nil {
					return nil, err
				}
				rel, err := u.manager.ls.Confirm(now, p0, p1, filtered...)
				if err != nil {
					relReq()
					return nil, err
				}
				return func() {
					rel()
					relReq()
				}, nil
			}
		}
	}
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
	if u.prefix != "" {
		details.Root = davResourceHref(u.prefix, meta.root, false)
	} else {
		details.Root = "/" + meta.root
	}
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
	// RFC 4918 §9.11: the request-URI of UNLOCK must identify a resource
	// covered by the lock token.
	if u.hasReqPath && !lockCoversTarget(meta, lockPath(u.serial, u.reqRel)) {
		return xwebdav.ErrNoSuchLock
	}
	err := u.manager.ls.Unlock(now, token)
	if err == nil || err == xwebdav.ErrNoSuchLock {
		delete(u.manager.tokens, token)
	}
	return err
}

// davResourceHref builds a percent-encoded WebDAV href for (prefix, rel).
func davResourceHref(prefix, rel string, isDir bool) string {
	clean := accessutil.Canonical(rel)
	raw := prefix
	if clean == "" {
		raw += "/"
	} else {
		raw += "/" + clean
		if isDir {
			raw += "/"
		}
	}
	return (&url.URL{Path: raw}).EscapedPath()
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
