// cspell:words apns

package push

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

const (
	defaultDebounceWindow = 2 * time.Second
	defaultWakeTimeout    = 10 * time.Second
)

// ErrTokenUnregistered reports that the push relay returned 410 Gone because
// APNs rejected the device token as expired or unregistered.
var ErrTokenUnregistered = errors.New("push device token unregistered")

// RelayClient sends a zero-knowledge wake ping containing only the device token
// and sandbox flag.
type RelayClient interface {
	SendWake(ctx context.Context, token string, sandbox bool) error
}

// HTTPRelayClient calls cmd/push-relay's POST /v1/wake endpoint.
type HTTPRelayClient struct {
	baseURL    string
	httpClient *http.Client
}

// NewHTTPRelayClient returns an HTTPRelayClient pointed at baseURL.
func NewHTTPRelayClient(baseURL string, httpClient *http.Client) *HTTPRelayClient {
	if httpClient == nil {
		httpClient = &http.Client{Timeout: defaultWakeTimeout}
	}
	return &HTTPRelayClient{
		baseURL:    strings.TrimRight(strings.TrimSpace(baseURL), "/"),
		httpClient: httpClient,
	}
}

type relayWakePayload struct {
	Token   string `json:"token"`
	Sandbox bool   `json:"sandbox"`
}

// SendWake posts only {token, sandbox} to POST /v1/wake. No channel, sender,
// user ID, hostname, or message content is ever included.
func (c *HTTPRelayClient) SendWake(ctx context.Context, token string, sandbox bool) error {
	body, err := json.Marshal(relayWakePayload{
		Token:   token,
		Sandbox: sandbox,
	})
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.baseURL+"/v1/wake", bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))

	switch resp.StatusCode {
	case http.StatusOK:
		return nil
	case http.StatusGone:
		return ErrTokenUnregistered
	default:
		return fmt.Errorf("push relay returned %d", resp.StatusCode)
	}
}

// DispatcherConfig configures the event-driven chat wake dispatcher.
type DispatcherConfig struct {
	Database *db.DatabaseSqlc
	EventBus *eventbus.Bus
	Relay    RelayClient
	RelayURL string
	// OpenApps spares a Mac that has the app open the wake. Nil wakes every
	// device.
	OpenApps *OpenApps
	Debounce time.Duration
	Logger   *slog.Logger
}

// Dispatcher subscribes to EventChatMessageCreated on EventBus and sends
// debounced zero-knowledge wake pings to eligible recipients' registered
// iPhones and Macs. When none are registered, zero outbound requests are made.
type Dispatcher struct {
	database *db.DatabaseSqlc
	eventBus *eventbus.Bus
	relay    RelayClient
	openApps *OpenApps
	debounce time.Duration
	logger   *slog.Logger

	mu      sync.Mutex
	pending map[pendingKey]*time.Timer
	wg      sync.WaitGroup
}

type pendingKey struct {
	platform string
	token    string
}

// NewDispatcher creates a Dispatcher. Returns nil when relay delivery is
// disabled or required dependencies are absent.
func NewDispatcher(cfg DispatcherConfig) *Dispatcher {
	relay := cfg.Relay
	if relay == nil {
		if url := strings.TrimSpace(cfg.RelayURL); url != "" {
			relay = NewHTTPRelayClient(url, nil)
		}
	}
	if relay == nil || cfg.Database == nil || cfg.EventBus == nil {
		return nil
	}
	debounce := cfg.Debounce
	if debounce <= 0 {
		debounce = defaultDebounceWindow
	}
	logger := cfg.Logger
	if logger == nil {
		logger = slog.Default()
	}
	return &Dispatcher{
		database: cfg.Database,
		eventBus: cfg.EventBus,
		relay:    relay,
		openApps: cfg.OpenApps,
		debounce: debounce,
		logger:   logger,
		pending:  make(map[pendingKey]*time.Timer),
	}
}

// Run processes chat_message_created events until ctx is canceled and waits for
// any in-flight wake requests to finish before returning.
func (d *Dispatcher) Run(ctx context.Context) {
	if d == nil {
		return
	}
	events, unsubscribe := d.eventBus.Subscribe("push-wake-dispatcher")
	defer func() {
		unsubscribe()
		d.stopPending()
		d.wg.Wait()
	}()

	for {
		select {
		case <-ctx.Done():
			return
		case evt, ok := <-events:
			if !ok {
				return
			}
			if evt.Kind != eventbus.EventChatMessageCreated {
				continue
			}
			changed, ok := evt.Data.(eventbus.ChatMessageChanged)
			if !ok || len(changed.Audience) == 0 {
				continue
			}
			d.handleChatMessage(ctx, changed)
		}
	}
}

func (d *Dispatcher) handleChatMessage(ctx context.Context, changed eventbus.ChatMessageChanged) {
	var authorID int64
	if changed.MessageID > 0 {
		rowAuthor, err := d.database.Queries.GetChatMessageAuthorID(ctx, changed.MessageID)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			d.logger.Debug("push: resolve message author failed", "err", err)
			return
		}
		if rowAuthor.Valid {
			authorID = rowAuthor.Int64
		}
	}

	seenUsers := make(map[int64]struct{}, len(changed.Audience))
	for _, userID := range changed.Audience {
		if userID <= 0 || userID == authorID {
			continue
		}
		if _, dup := seenUsers[userID]; dup {
			continue
		}
		seenUsers[userID] = struct{}{}

		tokens, err := d.database.Queries.ListPushTokensForUser(ctx, userID)
		if err != nil {
			d.logger.Debug("push: list tokens failed", "err", err)
			continue
		}
		if len(tokens) == 0 {
			continue
		}

		apps, err := authutil.ListUserApps(ctx, d.database.Queries, userID)
		if err != nil || !slices.Contains(apps, authutil.AppChat) {
			continue
		}

		settings, err := usersettingsutil.Load(ctx, usersettingsutil.LoadParams{
			Queries: d.database.Queries,
			UserID:  userID,
		})
		if err != nil {
			d.logger.Debug("push: load settings failed", "err", err)
			continue
		}
		if !settings.Settings.PushesChatChannel(changed.ChannelID) {
			continue
		}

		for _, tok := range tokens {
			if tok.Platform == PlatformMacOS && d.openApps.Has(userID, tok.DeviceID) {
				continue
			}
			d.scheduleWake(ctx, tok.Platform, tok.Token, tok.Sandbox)
		}
	}
}

func (d *Dispatcher) scheduleWake(ctx context.Context, platform, token string, sandbox bool) {
	key := pendingKey{platform: platform, token: token}
	d.mu.Lock()
	defer d.mu.Unlock()
	if ctx.Err() != nil {
		return
	}
	if _, exists := d.pending[key]; exists {
		// Coalesce burst: a wake for this device is already pending.
		return
	}
	d.pending[key] = time.AfterFunc(d.debounce, func() {
		d.mu.Lock()
		delete(d.pending, key)
		if ctx.Err() != nil {
			d.mu.Unlock()
			return
		}
		d.wg.Add(1)
		d.mu.Unlock()

		defer d.wg.Done()
		d.deliver(ctx, platform, token, sandbox)
	})
}

func (d *Dispatcher) deliver(ctx context.Context, platform, token string, sandbox bool) {
	wakeCtx, cancel := context.WithTimeout(ctx, defaultWakeTimeout)
	defer cancel()

	err := d.relay.SendWake(wakeCtx, token, sandbox)
	if err == nil {
		return
	}
	if errors.Is(err, ErrTokenUnregistered) {
		if _, delErr := d.database.Queries.DeletePushTokenByValue(wakeCtx, db.DeletePushTokenByValueParams{
			Platform: platform,
			Token:    token,
		}); delErr != nil && ctx.Err() == nil {
			d.logger.Warn("push: failed to prune unregistered token", "err", delErr)
		}
		return
	}
	if ctx.Err() == nil {
		d.logger.Warn("push: wake relay request failed", "err", err)
	}
}

func (d *Dispatcher) stopPending() {
	d.mu.Lock()
	defer d.mu.Unlock()
	for key, timer := range d.pending {
		timer.Stop()
		delete(d.pending, key)
	}
}
