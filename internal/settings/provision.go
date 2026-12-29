package settings

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"io"
	"log"
	"net/http"
	"os"
	"strings"
	"time"
)

const defaultProvisioningURL = "https://quark.ts.autobutler.org/provision"

// ProvisionAuthKeyParams configures one request for a key. Every field is
// optional; empty means the default.
type ProvisionAuthKeyParams struct {
	// URL is the provisioning endpoint. Empty means QUARK_PROVISIONING_URL,
	// or the production endpoint when that is unset.
	URL string
	// PublicOnly refuses to connect to a private address. Set for a URL an
	// admin stored.
	PublicOnly bool
	// DeviceID identifies the device the key is for to the service's rate
	// limiter. Empty means this Quark's DeviceID.
	DeviceID string
	// Household and HouseholdToken are the credential a first enrollment
	// returned (#2358). Set, they ask for a key in that household (pair
	// mode); empty, the service creates a new household.
	Household      string
	HouseholdToken string
}

// ProvisionAuthKeyResult carries the key the service minted and the
// household it belongs to.
type ProvisionAuthKeyResult struct {
	// AuthKey is a single-use Headscale pre-auth key.
	AuthKey string
	// Household is the Headscale user the key belongs to.
	Household string
	// HouseholdToken authenticates later pair requests for Household.
	HouseholdToken string
}

// EnrollResult carries the key for this Quark's own Tailscale node.
type EnrollResult struct {
	// AuthKey is a single-use Headscale pre-auth key.
	AuthKey string
}

// DeviceID is this Quark's stable device ID: the sha256 of the hostname and
// machine-id, hex-encoded. Hosts without a machine-id (macOS, some containers)
// hash the hostname alone.
func DeviceID() string {
	return defaultDeviceID()
}

// Enroll asks for a key for this Quark's own node. It presents the household
// credential stored in settings when there is one, so a Quark re-enabled
// after Disable rejoins its own household; otherwise the service creates a
// household, and its credential is stored for next time (#2358). A connection
// service with no provisioning service gives an empty key and no error: the
// node then signs in with its saved key or a login an admin completes.
//
// A service that refuses the stored credential was replaced by one with other
// keys, and will refuse it every time, so Enroll asks for a new household
// (#5903). The phones in the old one have to pair again, but they had lost the
// Quark already: a key is only asked for when its node is not signed in. Any
// other failure leaves the credential stored.
func Enroll(settings *settingsutil.Store) (EnrollResult, error) {
	stored := settings.GetRemoteAccessConfig()
	cfg := resolveRemoteConfig(stored)
	if cfg.provisioningURL == "" {
		return EnrollResult{}, nil
	}
	household, token := settings.GetHousehold()
	params := ProvisionAuthKeyParams{
		URL:            cfg.provisioningURL,
		PublicOnly:     cfg.publicOnly,
		Household:      household,
		HouseholdToken: token,
	}
	result, err := ProvisionAuthKey(params)
	refused := household != "" && errors.Is(err, errCredentialRefused)
	if refused {
		log.Printf("[remote] the connection service no longer knows this Quark's household, asking for a new one")
		params.Household, params.HouseholdToken = "", ""
		result, err = ProvisionAuthKey(params)
	}
	if err != nil {
		return EnrollResult{}, err
	}
	// The credential belongs to the service that was asked. An admin who
	// switched services meanwhile must not have it stored for the new one.
	if settings.GetRemoteAccessConfig() != stored {
		return EnrollResult{}, errConfigChanged
	}
	if refused {
		if err := settings.ReplaceHousehold(result.Household, result.HouseholdToken, time.Now()); err != nil {
			return EnrollResult{}, fmt.Errorf("store household credential: %w", err)
		}
	} else if result.Household != household || result.HouseholdToken != token || cfg.authMode == settingsutil.RemoteAccessAuthManual {
		if err := settings.SetHousehold(result.Household, result.HouseholdToken); err != nil {
			return EnrollResult{}, fmt.Errorf("store household credential: %w", err)
		}
	}
	return EnrollResult{AuthKey: result.AuthKey}, nil
}

// ProvisionAuthKey asks the provisioning service for a fresh pre-auth key.
// The service takes no secret (#1879), so any build can ask.
func ProvisionAuthKey(params ProvisionAuthKeyParams) (ProvisionAuthKeyResult, error) {
	url := params.URL
	if url == "" {
		url = resolveRemoteConfig(settingsutil.RemoteAccessConfig{}).provisioningURL
	}
	deviceID := params.DeviceID
	if deviceID == "" {
		deviceID = defaultDeviceID()
	}

	body, err := json.Marshal(provisionRequest{
		DeviceID:       deviceID,
		Household:      params.Household,
		HouseholdToken: params.HouseholdToken,
	})
	if err != nil {
		return ProvisionAuthKeyResult{}, fmt.Errorf("marshal provision request: %w", err)
	}
	req, err := http.NewRequest(http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return ProvisionAuthKeyResult{}, fmt.Errorf("create provision request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")

	client := &http.Client{Timeout: requestTimeout}
	if params.PublicOnly {
		client = publicOnlyClient()
	}
	resp, err := client.Do(req)
	if err != nil {
		return ProvisionAuthKeyResult{}, fmt.Errorf("provision request: %w", err)
	}
	defer resp.Body.Close()

	// The reply is a short JSON object; anything longer is not one.
	respBody, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes+1))
	if err != nil {
		return ProvisionAuthKeyResult{}, fmt.Errorf("read provision response: %w", err)
	}
	if len(respBody) > maxResponseBytes {
		return ProvisionAuthKeyResult{}, fmt.Errorf("provision response is over %d bytes", maxResponseBytes)
	}
	if resp.StatusCode == http.StatusUnauthorized {
		return ProvisionAuthKeyResult{}, fmt.Errorf("%w: %s", errCredentialRefused, respBody)
	}
	if resp.StatusCode != http.StatusOK {
		return ProvisionAuthKeyResult{}, fmt.Errorf("provisioning service returned %d: %s", resp.StatusCode, respBody)
	}
	var pResp provisionResponse
	if err := json.Unmarshal(respBody, &pResp); err != nil {
		return ProvisionAuthKeyResult{}, fmt.Errorf("parse provision response: %w", err)
	}
	if pResp.AuthKey == "" {
		return ProvisionAuthKeyResult{}, errors.New("provisioning service returned an empty auth key")
	}
	return ProvisionAuthKeyResult(pResp), nil
}

// errCredentialRefused is the provisioning service answering 401: it did not
// issue the household credential it was sent.
var errCredentialRefused = errors.New("provisioning service returned 401")

// requestTimeout bounds the whole exchange, so a hung provisioning service
// fails an enable rather than holding it open.
const requestTimeout = 15 * time.Second

// maxResponseBytes caps what is read from the service.
const maxResponseBytes = 4096

type provisionRequest struct {
	DeviceID       string `json:"device_id"`
	Household      string `json:"household,omitempty"`
	HouseholdToken string `json:"household_token,omitempty"`
}

type provisionResponse struct {
	AuthKey        string `json:"auth_key"`
	Household      string `json:"household"`
	HouseholdToken string `json:"household_token"`
}

// defaultDeviceID is the sha256 of the hostname and machine-id. It is stable
// across restarts, so the service's per-device rate limit sees one device and
// the Tailscale hostname derived from it stays put.
func defaultDeviceID() string {
	hostname, _ := os.Hostname()
	sum := sha256.Sum256([]byte(hostname + ":" + machineID()))
	return hex.EncodeToString(sum[:])
}

func machineID() string {
	for _, path := range []string{"/etc/machine-id", "/var/lib/dbus/machine-id"} {
		// A 33-byte system file, not user content.
		if data, err := os.ReadFile(path); err == nil {
			return strings.TrimSpace(string(data))
		}
	}
	return ""
}
