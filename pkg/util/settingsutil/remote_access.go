package settingsutil

import "time"

// RemoteAccessMode is whose connection service the Quark joins (#5656).
type RemoteAccessMode string

// The values of RemoteAccessMode.
const (
	// RemoteAccessAutobutler is Autobutler's coordination server, the default.
	RemoteAccessAutobutler RemoteAccessMode = "autobutler"
	// RemoteAccessCustomHeadscale is a Headscale server someone else runs.
	RemoteAccessCustomHeadscale RemoteAccessMode = "custom_headscale"
	// RemoteAccessCustomTailnet is a tailnet the user already has (#1810).
	RemoteAccessCustomTailnet RemoteAccessMode = "custom_tailnet"
)

// RemoteAccessAuthMode is how the Quark's node signs in to its tailnet.
type RemoteAccessAuthMode string

// The values of RemoteAccessAuthMode.
const (
	// RemoteAccessAuthProvision signs in with keys a provisioning service mints
	// for the stored household, the default.
	RemoteAccessAuthProvision RemoteAccessAuthMode = "provision"
	// RemoteAccessAuthManual signs in with a key an admin supplied or a login
	// an admin completes. The credential is the node key tailscaled saves, so
	// there is no household to store.
	RemoteAccessAuthManual RemoteAccessAuthMode = "manual"
)

// RemoteAccessConfig is which connection service an admin chose.
type RemoteAccessConfig struct {
	// Mode is whose service it is, never empty when read.
	Mode RemoteAccessMode
	// ControlURL is the control server. Empty means the mode's default.
	ControlURL string
	// ProvisioningURL is the service that mints keys for ControlURL. Empty
	// means the mode's default, or none for a custom service.
	ProvisioningURL string
	// AuthMode is how the node signs in, never empty when read.
	AuthMode RemoteAccessAuthMode
}

// GetRemoteAccessConfig returns the stored connection service, or the default
// one when none is stored or settings cannot be read.
func (s *Store) GetRemoteAccessConfig() RemoteAccessConfig {
	cfg := RemoteAccessConfig{Mode: RemoteAccessAutobutler, AuthMode: RemoteAccessAuthProvision}
	loaded, err := s.Load()
	if err != nil {
		return cfg
	}
	cfg.ControlURL, cfg.ProvisioningURL = loaded.RemoteAccessControlURL, loaded.RemoteAccessProvisioningURL
	if loaded.RemoteAccessMode != "" {
		cfg.Mode = loaded.RemoteAccessMode
	}
	if loaded.RemoteAccessAuthMode != "" {
		cfg.AuthMode = loaded.RemoteAccessAuthMode
	}
	return cfg
}

// SetRemoteAccessConfig persists cfg in one statement. With forgetHousehold it
// also clears the household credential, which belongs to the service that
// issued it and must not be sent to another.
func (s *Store) SetRemoteAccessConfig(cfg RemoteAccessConfig, forgetHousehold bool) error {
	values := map[string]any{
		"remoteAccessMode":            cfg.Mode,
		"remoteAccessControlUrl":      cfg.ControlURL,
		"remoteAccessProvisioningUrl": cfg.ProvisioningURL,
		"remoteAccessAuthMode":        cfg.AuthMode,
	}
	if forgetHousehold {
		values["remoteAccessHousehold"] = ""
		values["remoteAccessHouseholdToken"] = ""
		values["remoteAccessHouseholdReplacedAt"] = ""
	}
	return s.setAll(values)
}

// ReplaceHousehold is SetHousehold for a household that takes the place of one
// its service no longer knew. The phones are still in the old one, so when it
// happened is kept too (#5903).
func (s *Store) ReplaceHousehold(household, token string, at time.Time) error {
	return s.setAll(map[string]any{
		"remoteAccessHousehold":           household,
		"remoteAccessHouseholdToken":      token,
		"remoteAccessAuthMode":            RemoteAccessAuthProvision,
		"remoteAccessHouseholdReplacedAt": at.UTC().Format(time.RFC3339),
	})
}

// HouseholdReplacedAt is when ReplaceHousehold last ran, or zero for never.
func (s *Store) HouseholdReplacedAt() time.Time {
	loaded, err := s.Load()
	if err != nil {
		return time.Time{}
	}
	at, _ := time.Parse(time.RFC3339, loaded.RemoteAccessHouseholdReplacedAt)
	return at
}

// SetRemoteAccessAuthMode persists how the node signs in.
func (s *Store) SetRemoteAccessAuthMode(mode RemoteAccessAuthMode) error {
	return s.set("remoteAccessAuthMode", mode)
}
