package settings

import (
	"context"
	"log"
	"net/http"
	"strings"
	"time"
)

// How often KeepConnected looks at the node, and how long it leaves between
// attempts to bring it back: a failed one doubles the wait, up to the longest.
// The provisioning service gives an address five new households an hour, which
// this stays under.
var (
	reconnectInterval    = 5 * time.Minute
	reconnectLongestWait = time.Hour
)

// phonesNeedPairingFor is how long Settings asks for the phones to be opened at
// home after a household was replaced. The Quark cannot tell which phones are
// left, so the note goes by time.
const phonesNeedPairingFor = 30 * 24 * time.Hour

// phonesNeedPairing reports whether the household was replaced recently.
func (m *Manager) phonesNeedPairing() bool {
	return time.Since(m.settings.HouseholdReplacedAt()) < phonesNeedPairingFor
}

// KeepConnected brings remote access back on its own, until ctx ends (#5903).
// It looks at the node every reconnectInterval while an admin has remote access
// on, and repairs two things nothing else does:
//
//   - A start that failed, or a node superviseLogin gave up on. It is started
//     again, as at boot.
//   - A node whose coordination service was replaced. tailscaled keeps the old
//     service's identity for as long as it runs, so it stays Running and
//     offline. Starting it again fetches the new identity, and superviseLogin
//     enrolls it afresh when the new service does not know it.
//
// A connection service that cannot provision keys is left to its admin.
func (m *Manager) KeepConnected(ctx context.Context, provisionFn func() (string, error)) {
	wait := reconnectInterval
	wasOffline := false
	for {
		select {
		case <-ctx.Done():
			return
		case <-time.After(wait):
		}
		var tried bool
		wasOffline, tried = m.checkConnection(ctx, wasOffline, provisionFn)
		switch {
		case tried:
			wait = min(2*wait, reconnectLongestWait)
		case !wasOffline:
			wait = reconnectInterval
		}
	}
}

// checkConnection is one look by KeepConnected. It reports whether the node is
// offline and whether it tried to bring it back. A running node has to be
// offline twice in a row, with its service answering: without that second
// condition an internet outage, which looks the same from here, would have the
// node restarted throughout.
func (m *Manager) checkConnection(ctx context.Context, wasOffline bool, provisionFn func() (string, error)) (offline, tried bool) {
	m.switchMu.Lock()
	defer m.switchMu.Unlock()
	cfg := m.config()
	if !m.settings.GetRemoteAccess() || !m.Enrolled() || cfg.provisioningURL == "" {
		return false, false
	}
	if !m.IsRunning() {
		log.Printf("[remote] remote access is on but not running, starting it again")
		if err := m.ensureStarted(false, provisionFn); err != nil {
			log.Printf("[remote] failed to start: %v", err)
		}
		return true, true
	}
	statusCtx, cancel := context.WithTimeout(ctx, localAPITimeout)
	st, err := m.localClient().StatusWithoutPeers(statusCtx)
	cancel()
	if err != nil {
		return wasOffline, false
	}
	if signedIn(st) {
		return false, false
	}
	if !wasOffline || !serviceAnswers(ctx, cfg.controlURL) {
		return true, false
	}
	log.Printf("[remote] the node is offline though its connection service answers, starting it again")
	m.Stop()
	if err := m.start(startParams{}); err != nil {
		log.Printf("[remote] failed to start: %v", err)
		return true, true
	}
	go m.superviseLogin(true, provisionFn)
	return true, true
}

// serviceAnswers reports whether the coordination service at controlURL is up:
// any answer but a server error, from the path tailscaled reads its key at.
func serviceAnswers(ctx context.Context, controlURL string) bool {
	ctx, cancel := context.WithTimeout(ctx, requestTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, strings.TrimSuffix(controlURL, "/")+"/key", nil)
	if err != nil {
		return false
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	return resp.StatusCode < http.StatusInternalServerError
}
