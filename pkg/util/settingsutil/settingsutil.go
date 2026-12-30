// Package settingsutil reads and writes the Quark's settings. They live in the database's settings table, one
// row per setting, so every instance serving an install reads the same values and a change to one setting never
// reverts another (#3083). Nothing is cached: each read is a query. Open builds a Store against a database and
// imports the settings.json an older build kept in the data directory.
package settingsutil

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"time"

	"github.com/autobutler-org/quark/internal/db"
)

const settingsFileName = "settings.json"

// ErrNotBound reports a use of a settings Store with no database attached.
var ErrNotBound = errors.New("settings store has no database: construct with settingsutil.NewStore or settingsutil.Open")

// authSaltSecretSize is the salt secret's length in bytes.
const authSaltSecretSize = 32

// Store reads and writes settings in a database's settings table. A nil Store
// or one built with nil queries fails closed: Load and writes return
// ErrNotBound, and convenience getters answer off/empty.
type Store struct {
	queries db.Querier
}

// NewStore builds a Store backed by queries without running legacy file import.
func NewStore(queries db.Querier) *Store {
	return &Store{queries: queries}
}

// Open builds a Store backed by database and imports any legacy settings.json
// at importPath (or the default data-directory path when importPath is empty).
//
// A file that cannot be imported returns an unbound Store alongside the error,
// so every read fails and the getters answer off, rather than starting the
// Quark on defaults (account requests open, new salt secret).
func Open(database *db.DatabaseSqlc, importPath string) (*Store, error) {
	if database == nil || database.Queries == nil {
		return &Store{}, ErrNotBound
	}
	s := &Store{queries: database.Queries}
	if importPath == "" {
		importPath = defaultSettingsPath()
	}
	if err := s.importFile(importPath); err != nil {
		return &Store{}, err
	}
	return s, nil
}

// Settings holds application-level user-configurable settings.
type Settings struct {
	// SettingsVersion is how many of the package's migrations settings.json
	// had been through. The import runs the rest, so Load always reports the
	// current count; a change to stored settings is now a database migration.
	SettingsVersion int `json:"settingsVersion"`
	// RemoteAccessEnabled is the user's choice. The node's credential is its
	// tsnet state dir, not a key kept here (#1876): files written before then
	// still carry a remoteAccessAuthKey, which the import leaves behind.
	RemoteAccessEnabled bool `json:"remoteAccessEnabled"`
	// RemoteAccessHousehold and RemoteAccessHouseholdToken are the Quark's
	// Headscale household and the token that authenticates pair requests for
	// it (#2358). They outlive Disable, so the next Enable rejoins the same
	// household.
	RemoteAccessHousehold      string `json:"remoteAccessHousehold,omitempty"`
	RemoteAccessHouseholdToken string `json:"remoteAccessHouseholdToken,omitempty"`
	// RemoteAccessHouseholdReplacedAt is when the household took the place of
	// one its service no longer knew, which left the phones behind (#5903).
	RemoteAccessHouseholdReplacedAt string `json:"remoteAccessHouseholdReplacedAt,omitempty"`
	// RemoteAccessMode, RemoteAccessControlURL, RemoteAccessProvisioningURL and
	// RemoteAccessAuthMode are the fields of RemoteAccessConfig (#5656).
	RemoteAccessMode            RemoteAccessMode     `json:"remoteAccessMode,omitempty"`
	RemoteAccessControlURL      string               `json:"remoteAccessControlUrl,omitempty"`
	RemoteAccessProvisioningURL string               `json:"remoteAccessProvisioningUrl,omitempty"`
	RemoteAccessAuthMode        RemoteAccessAuthMode `json:"remoteAccessAuthMode,omitempty"`
	DeviceID                    string               `json:"deviceId,omitempty"`
	// AccessRequestsEnabled is whether people may request an account from the
	// sign-in page (#1908). Nil means on: requests start on, and a file written
	// before the setting existed carries no value.
	AccessRequestsEnabled *bool `json:"accessRequestsEnabled,omitempty"`
	// ThemeColor is the theme color an admin chose for the whole Quark (#2740),
	// in the form ValidateThemeColor accepts. Empty means the client's default.
	ThemeColor string `json:"themeColor,omitempty"`
	// AuthSaltSecret is the hex of the 32 random bytes that key the salt
	// /auth/salt answers with for an account that has none stored (#2430).
	// AuthSaltSecret makes it on first use and nothing clears it.
	AuthSaltSecret string `json:"authSaltSecret,omitempty"`
	// PhotoMapDefaults is what an admin decided about the photo map for the
	// whole Quark (#4277). Nil means both enabled and OpenStreetMap allowed.
	PhotoMapDefaults *PhotoMapDefaults `json:"photoMapDefaults,omitempty"`
	// SharedScreens is whether several people may sign in one screen, such as
	// a photo frame, at once (#3438). Off until an admin turns it on: a screen
	// then holds one person, and signing in someone else signs the first out.
	SharedScreens bool `json:"sharedScreens,omitempty"`
	// CustomDomain is the vanity subdomain an admin points at this Quark's
	// Tailscale MagicDNS name via a DNS CNAME record (#1558). Stored lowercase
	// without a trailing dot. Empty when unset.
	CustomDomain string `json:"customDomain,omitempty"`
	// AutoUpdate is what an admin chose for automatic Quark updates (#3113).
	// Stored under "automaticUpdates" rather than the retired boolean
	// "autoUpdate" key (#2792) so legacy rows never collide or opt devices in.
	// Nil means off with the default quiet hour.
	AutoUpdate *AutoUpdateSettings `json:"automaticUpdates,omitempty"`
	// AutoUpdateState holds the persisted outcome and backoff state of
	// automatic update runs (#3113).
	AutoUpdateState *AutoUpdateState `json:"automaticUpdatesState,omitempty"`
	// SharedLibraryGroup is the id of the group whose folder holds the
	// household's shared photo library (#4181). Zero means it is off.
	SharedLibraryGroup int64 `json:"photos.sharedLibrary,omitempty"`
	// CalendarHolidays holds the household's public holiday countries and
	// optional standalone calendars (#4887). Nil or empty means holidays are off.
	CalendarHolidays *CalendarHolidays `json:"calendar.holidays,omitempty"`
	// NetworkDriveEnabled is whether the WebDAV /dav/ endpoint is turned on
	// (#3700). Off by default until an admin enables it.
	NetworkDriveEnabled bool `json:"networkDriveEnabled,omitempty"`
	// LyricsLookup is what an admin chose for looking up lyrics online. Nil
	// means off: nothing is sent until an admin turns it on.
	LyricsLookup *LyricsLookup `json:"music.lyricsLookup,omitempty"`
}

// DefaultAutoUpdateQuietHour is the default local hour (3:00 AM) when
// automatic updates may run (#3113).
const DefaultAutoUpdateQuietHour = 3

// ErrInvalidQuietHour reports a quiet hour outside 0..23.
var ErrInvalidQuietHour = errors.New("quiet hour must be between 0 and 23")

// ErrInvalidTimeZone reports a time zone that is not a known IANA name.
var ErrInvalidTimeZone = errors.New("time zone must be a known IANA name")

// AutoUpdateSettings is what an admin chose for automatic Quark updates (#3113).
type AutoUpdateSettings struct {
	// Enabled is whether Quark checks for and installs updates on its own
	// during the quiet hour.
	Enabled bool `json:"enabled"`
	// QuietHour is the hour of the day (0-23) in TimeZone when automatic
	// updates run and restart the device.
	QuietHour int `json:"quietHour"`
	// TimeZone is the IANA zone QuietHour is in: the admin's, as their app
	// named it. Empty for a setting saved before zones were, which runs in UTC
	// (#5931).
	TimeZone string `json:"timeZone,omitempty"`
}

// Location is the zone the quiet hour is in, UTC when none is stored.
func (cfg AutoUpdateSettings) Location() *time.Location {
	if zone, err := LoadTimeZone(cfg.TimeZone); err == nil {
		return zone
	}
	return time.UTC
}

// LoadTimeZone returns the IANA zone an app named. "Local" and "" are the
// server's own zone, which says nothing about the household's, so they are
// ErrInvalidTimeZone, as is a name the zone database does not know.
func LoadTimeZone(name string) (*time.Location, error) {
	zone, err := time.LoadLocation(name)
	if err != nil || name == "" || name == "Local" {
		return nil, ErrInvalidTimeZone
	}
	return zone, nil
}

// AutoUpdateState holds the persisted outcome and backoff state of automatic
// update runs (#3113).
type AutoUpdateState struct {
	// LastCheckedAt is when Quark last checked for or ran an update.
	LastCheckedAt *time.Time `json:"lastCheckedAt,omitempty"`
	// LastAttemptAt is when an update run last finished (succeeded or failed).
	LastAttemptAt *time.Time `json:"lastAttemptAt,omitempty"`
	// LastOutcome is the outcome of the last attempt:
	// "up_to_date", "staged", "deferred", "failed", "skipped_failed_release", or "".
	LastOutcome string `json:"lastOutcome,omitempty"`
	// LastError is the plain-language summary of why the last run failed or
	// was deferred, cleared on a successful run.
	LastError string `json:"lastError,omitempty"`
	// ConsecutiveFailures counts back-to-back failed update runs.
	ConsecutiveFailures int `json:"consecutiveFailures,omitempty"`
	// NextRetryAt is the earliest time the automatic scheduler will try again
	// after a failure.
	NextRetryAt *time.Time `json:"nextRetryAt,omitempty"`
	// LastScheduledDay is the calendar date ("2006-01-02"), in the setting's
	// time zone, whose scheduled run is over, so the scheduler runs, and
	// restarts the device, at most once per day.
	LastScheduledDay string `json:"lastScheduledDay,omitempty"`
}

// ValidateQuietHour checks that hour is a valid 24-hour clock hour (0-23).
func ValidateQuietHour(hour int) error {
	if hour < 0 || hour > 23 {
		return ErrInvalidQuietHour
	}
	return nil
}

// GetAutoUpdate returns the automatic update settings. Unset or unreadable
// settings fail closed (disabled) with DefaultAutoUpdateQuietHour.
func (s *Store) GetAutoUpdate() AutoUpdateSettings {
	loaded, err := s.Load()
	if err != nil || loaded.AutoUpdate == nil {
		return AutoUpdateSettings{Enabled: false, QuietHour: DefaultAutoUpdateQuietHour}
	}
	cfg := *loaded.AutoUpdate
	if ValidateQuietHour(cfg.QuietHour) != nil {
		cfg.QuietHour = DefaultAutoUpdateQuietHour
	}
	if _, err := LoadTimeZone(cfg.TimeZone); err != nil {
		cfg.TimeZone = ""
	}
	return cfg
}

// SetAutoUpdate validates and persists the automatic update settings atomically
// in one settings row.
func (s *Store) SetAutoUpdate(cfg AutoUpdateSettings) error {
	if err := ValidateQuietHour(cfg.QuietHour); err != nil {
		return err
	}
	if cfg.TimeZone != "" {
		if _, err := LoadTimeZone(cfg.TimeZone); err != nil {
			return err
		}
	}
	return s.set("automaticUpdates", cfg)
}

// GetAutoUpdateState returns the persisted automatic update run state, or the
// zero value when unset or unreadable.
func (s *Store) GetAutoUpdateState() AutoUpdateState {
	loaded, err := s.Load()
	if err != nil || loaded.AutoUpdateState == nil {
		return AutoUpdateState{}
	}
	return *loaded.AutoUpdateState
}

// SetAutoUpdateState persists the automatic update run state atomically in one
// settings row.
func (s *Store) SetAutoUpdateState(state AutoUpdateState) error {
	return s.set("automaticUpdatesState", state)
}

// PhotoMapDefaults is what an admin decided about the photo map for the whole
// Quark (#4277).
type PhotoMapDefaults struct {
	// Enabled is whether an account that never chose shows the map.
	Enabled bool `json:"enabled"`
	// OpenStreetMapAllowed is whether OpenStreetMap's public tile servers may
	// be offered at all.
	OpenStreetMapAllowed bool `json:"openStreetMapAllowed"`
}

// GetPhotoMapDefaults returns the photo map's admin defaults. Unset values
// are on. Settings that cannot be read turn both off, so a broken database
// sends no request to a third party.
func (s *Store) GetPhotoMapDefaults() PhotoMapDefaults {
	loaded, err := s.Load()
	if err != nil {
		return PhotoMapDefaults{}
	}
	if loaded.PhotoMapDefaults == nil {
		return PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: true}
	}
	return *loaded.PhotoMapDefaults
}

// SetPhotoMapDefaults persists the photo map's admin defaults atomically in
// one settings row.
func (s *Store) SetPhotoMapDefaults(defaults PhotoMapDefaults) error {
	return s.set("photoMapDefaults", defaults)
}

// ErrInvalidThemeColor reports a theme color that is neither empty, a preset name,
// nor a lowercase #rrggbb color.
var ErrInvalidThemeColor = errors.New("theme color must be empty, a preset name, or a lowercase #rrggbb color")

// themeColorPattern is a preset name or a custom color.
var themeColorPattern = regexp.MustCompile(`^(?:[a-z][a-z0-9-]{0,31}|#[0-9a-f]{6})$`)

// ValidateThemeColor checks the shape of a theme color, the Quark's or an account's
// own: empty (no choice), a preset name, or a custom color as lowercase
// #rrggbb. Anything else is ErrInvalidThemeColor.
//
// Shape is all the server checks, on purpose. The list of preset names lives
// in the Flutter package, and a client falls back to classic for a name
// it does not know, so a preset can be added or retired without a server
// release.
func ValidateThemeColor(themeColor string) error {
	if themeColor != "" && !themeColorPattern.MatchString(themeColor) {
		return ErrInvalidThemeColor
	}
	return nil
}

// Load reads every setting from the database. A setting with no row has its
// zero value. The result is the caller's own: changing it changes nothing
// stored, which is what the Set functions are for.
func (s *Store) Load() (*Settings, error) {
	queries, err := s.bound()
	if err != nil {
		return nil, err
	}
	rows, err := queries.ListSettings(context.Background())
	if err != nil {
		return nil, fmt.Errorf("failed to read settings: %w", err)
	}
	raw := map[string]json.RawMessage{}
	for _, row := range rows {
		raw[row.Key] = json.RawMessage(row.Value)
	}
	out := &Settings{}
	if err := decodeRaw(raw, out); err != nil {
		return nil, fmt.Errorf("failed to parse settings: %w", err)
	}
	out.SettingsVersion = len(migrations)
	return out, nil
}

// GetRemoteAccess returns whether remote access is enabled.
func (s *Store) GetRemoteAccess() bool {
	loaded, err := s.Load()
	if err != nil {
		return false
	}
	return loaded.RemoteAccessEnabled
}

// SetRemoteAccess sets the remote access enabled flag and persists it.
func (s *Store) SetRemoteAccess(enabled bool) error {
	return s.set("remoteAccessEnabled", enabled)
}

// GetHousehold returns the stored household credential, or two empty strings
// when the Quark has not enrolled.
func (s *Store) GetHousehold() (household, token string) {
	loaded, err := s.Load()
	if err != nil {
		return "", ""
	}
	return loaded.RemoteAccessHousehold, loaded.RemoteAccessHouseholdToken
}

// SetHousehold persists the household credential, and that the node enrolls
// with keys the provisioning service mints for it.
func (s *Store) SetHousehold(household, token string) error {
	return s.setAll(map[string]any{
		"remoteAccessHousehold":      household,
		"remoteAccessHouseholdToken": token,
		"remoteAccessAuthMode":       RemoteAccessAuthProvision,
	})
}

// GetAccessRequestsEnabled returns whether account requests are on. An unset
// value is on; settings that cannot be read are off, so a broken database does
// not open the sign-in page to requests.
func (s *Store) GetAccessRequestsEnabled() bool {
	loaded, err := s.Load()
	if err != nil {
		return false
	}
	return loaded.AccessRequestsEnabled == nil || *loaded.AccessRequestsEnabled
}

// SetAccessRequestsEnabled turns account requests on or off and persists it.
func (s *Store) SetAccessRequestsEnabled(enabled bool) error {
	return s.set("accessRequestsEnabled", enabled)
}

// GetSharedScreens returns whether several people may sign in one screen at
// once (#3438). Settings that cannot be read answer off, so a broken database
// leaves each screen with one person.
func (s *Store) GetSharedScreens() bool {
	loaded, err := s.Load()
	if err != nil {
		return false
	}
	return loaded.SharedScreens
}

// SetSharedScreens turns shared screens on or off and persists it.
func (s *Store) SetSharedScreens(enabled bool) error {
	return s.set("sharedScreens", enabled)
}

// GetNetworkDriveEnabled returns whether WebDAV network drive access (/dav/)
// is turned on (#3700). Unset or unreadable settings fail closed (off).
func (s *Store) GetNetworkDriveEnabled() bool {
	loaded, err := s.Load()
	if err != nil {
		return false
	}
	return loaded.NetworkDriveEnabled
}

// SetNetworkDriveEnabled turns WebDAV network drive access on or off and
// persists it (#3700).
func (s *Store) SetNetworkDriveEnabled(enabled bool) error {
	return s.set("networkDriveEnabled", enabled)
}

// SetSharedLibraryGroup makes groupID's folder the household's shared photo
// library (#4181). Zero turns the library off.
func (s *Store) SetSharedLibraryGroup(groupID int64) error {
	return s.set("photos.sharedLibrary", groupID)
}

// GetThemeColor returns the Quark's theme color, or the empty string when an admin has
// not chosen one or settings cannot be read.
func (s *Store) GetThemeColor() string {
	loaded, err := s.Load()
	if err != nil {
		return ""
	}
	return loaded.ThemeColor
}

// SetThemeColor validates and persists the Quark's theme color. The empty string
// clears it.
func (s *Store) SetThemeColor(themeColor string) error {
	if err := ValidateThemeColor(themeColor); err != nil {
		return err
	}
	return s.set("themeColor", themeColor)
}

// GetCustomDomain returns the configured custom domain, or the empty string
// when none is set or settings cannot be read (#1558).
func (s *Store) GetCustomDomain() string {
	loaded, err := s.Load()
	if err != nil {
		return ""
	}
	return loaded.CustomDomain
}

// SetCustomDomain validates, normalizes, and persists the custom domain,
// returning the stored lowercase hostname without a trailing dot (#1558).
func (s *Store) SetCustomDomain(domain string) (string, error) {
	normalized, err := ValidateCustomDomain(domain)
	if err != nil {
		return "", err
	}
	if err := s.set("customDomain", normalized); err != nil {
		return "", err
	}
	return normalized, nil
}

// ClearCustomDomain removes any configured custom domain (#1558).
func (s *Store) ClearCustomDomain() error {
	return s.set("customDomain", "")
}

// GetDeviceID returns the persisted device ID, or empty string if not set.
func (s *Store) GetDeviceID() string {
	loaded, err := s.Load()
	if err != nil {
		return ""
	}
	return loaded.DeviceID
}

// SetDeviceID persists the device ID.
func (s *Store) SetDeviceID(id string) error {
	return s.set("deviceId", id)
}

// AuthSaltSecret returns this install's salt secret, making and persisting it
// on first use. Losing it locks nobody out: an account's real salt is stored
// with the account, and the secret only decides the salt offered for a
// username that has none.
//
// Two instances on a fresh install may both make one. Each offers its own to
// the database, which keeps the first, and then both read back what is
// stored, so they answer /auth/salt alike (#3083).
func (s *Store) AuthSaltSecret() ([]byte, error) {
	queries, err := s.bound()
	if err != nil {
		return nil, err
	}
	return AuthSaltSecretIn(context.Background(), queries)
}

// AuthSaltSecretIn is [Store.AuthSaltSecret] read from, and made in, queries.
// pkg/backup keys a snapshot's binding off it with the database it already
// holds (#4010).
func AuthSaltSecretIn(ctx context.Context, queries db.Querier) ([]byte, error) {
	if secret, err := storedSaltSecret(ctx, queries); secret != nil || err != nil {
		return secret, err
	}
	secret := make([]byte, authSaltSecretSize)
	if _, err := rand.Read(secret); err != nil {
		return nil, fmt.Errorf("failed to generate the salt secret: %w", err)
	}
	value, err := json.Marshal(hex.EncodeToString(secret))
	if err != nil {
		return nil, err
	}
	offer := db.AddSettingParams{Key: authSaltSecretKey, Value: string(value)}
	if err := queries.AddSetting(ctx, offer); err != nil {
		return nil, fmt.Errorf("failed to store the salt secret: %w", err)
	}
	if stored, err := storedSaltSecret(ctx, queries); stored != nil || err != nil {
		return stored, err
	}
	// What is stored is not a secret, so the offer was turned away: replace it.
	if err := queries.SetSetting(ctx, db.SetSettingParams(offer)); err != nil {
		return nil, fmt.Errorf("failed to store the salt secret: %w", err)
	}
	return secret, nil
}
