package settingsutil_test

import (
	"bytes"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

var (
	testStoreSchemasMu sync.Mutex
	testStoreSchemas   = map[string]string{}
)

// settingsFile returns the path used by settingsutil during the test.
func settingsFile(t *testing.T) string {
	t.Helper()
	return filepath.Join(t.TempDir(), "settings.json")
}

// openTestStore opens (or reopens) the PostgreSQL schema paired with path, and
// opens a Store importing path if present. Calling it a second time with the
// same path models a process restart on the same database.
func openTestStore(t *testing.T, path string) (*settingsutil.Store, db.Querier) {
	t.Helper()
	testStoreSchemasMu.Lock()
	pgURL, ok := testStoreSchemas[path]
	testStoreSchemasMu.Unlock()
	if !ok {
		pgURL = dbtest.PostgresURL(t)
		testStoreSchemasMu.Lock()
		testStoreSchemas[path] = pgURL
		testStoreSchemasMu.Unlock()
		t.Cleanup(func() {
			testStoreSchemasMu.Lock()
			delete(testStoreSchemas, path)
			testStoreSchemasMu.Unlock()
		})
	}
	database, err := db.ConnectToPostgres(pgURL)
	if err != nil {
		t.Fatalf("open test database: %v", err)
	}
	t.Cleanup(func() { _ = database.Db.Close() })
	store, _ := settingsutil.Open(database, path)
	return store, database.Queries
}

func TestGetSetRemoteAccess_RoundTrip(t *testing.T) {
	store, _ := openTestStore(t, settingsFile(t))

	if store.GetRemoteAccess() {
		t.Error("expected enabled=false with no settings file")
	}
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess enable: %v", err)
	}
	if !store.GetRemoteAccess() {
		t.Error("expected enabled=true after enable")
	}
	if err := store.SetRemoteAccess(false); err != nil {
		t.Fatalf("SetRemoteAccess disable: %v", err)
	}
	if store.GetRemoteAccess() {
		t.Error("expected enabled=false after disable")
	}
}

// TestLegacyKeys_IgnoredAndDropped verifies a settings.json from an older
// build keeps the settings this build knows on import and brings in none it
// has retired: remoteAccessAuthKey (#1876), autoUpdate (#2792), devMode,
// activeBranch, chatEnabled, and featureFlags (#4596). Leftover rows in the
// database are ignored too.
func TestLegacyKeys_IgnoredAndDropped(t *testing.T) {
	path := settingsFile(t)
	legacy := `{"autoUpdate":true,"remoteAccessEnabled":true,"remoteAccessAuthKey":"hskey-old",` +
		`"devMode":true,"activeBranch":"dev","chatEnabled":false,"featureFlags":{"chat":false,"slides":true}}`
	if err := os.WriteFile(path, []byte(legacy), 0600); err != nil {
		t.Fatalf("write legacy settings: %v", err)
	}
	store, queries := openTestStore(t, path)

	if !store.GetRemoteAccess() {
		t.Fatal("legacy settings did not parse: want remote access on")
	}
	for _, key := range []string{"remoteAccessAuthKey", "autoUpdate", "devMode", "activeBranch", "chatEnabled", "featureFlags", "featureFlags.chat", "featureFlags.slides"} {
		if _, err := queries.GetSetting(t.Context(), key); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("%s was imported (err=%v); want no row", key, err)
		}
	}

	for _, row := range []db.SetSettingParams{
		{Key: "autoUpdate", Value: "true"},
		{Key: "devMode", Value: "true"},
		{Key: "activeBranch", Value: `"dev"`},
		{Key: "featureFlags.chat", Value: "false"},
	} {
		if err := queries.SetSetting(t.Context(), row); err != nil {
			t.Fatal(err)
		}
	}
	if !store.GetRemoteAccess() {
		t.Error("leftover legacy rows broke reading the settings")
	}
}

// TestImport_BringsInEverySettingOnce checks the upgrade path (#3083): every
// setting in an older build's settings.json is in the database after the
// first start, the file is set aside rather than deleted, and a file that
// turns up later does not overwrite what the database holds.
func TestImport_BringsInEverySettingOnce(t *testing.T) {
	path := settingsFile(t)
	secret := strings.Repeat("ab", 32)
	file := `{"settingsVersion":1,"autoUpdate":true,"remoteAccessEnabled":true,` +
		`"remoteAccessHousehold":"home","remoteAccessHouseholdToken":"tok","devMode":true,` +
		`"activeBranch":"dev","deviceId":"device-1","accessRequestsEnabled":false,` +
		`"featureFlags":{"chat":false,"slides":true},"themeColor":"#aabbcc","authSaltSecret":"` + secret + `"}`
	if err := os.WriteFile(path, []byte(file), 0600); err != nil {
		t.Fatal(err)
	}
	store, _ := openTestStore(t, path)

	off := false
	want := &settingsutil.Settings{
		SettingsVersion: 0, RemoteAccessEnabled: true,
		RemoteAccessHousehold: "home", RemoteAccessHouseholdToken: "tok",
		DeviceID: "device-1", AccessRequestsEnabled: &off,
		ThemeColor: "#aabbcc", AuthSaltSecret: secret,
	}
	got, err := store.Load()
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("imported settings = %+v\nwant %+v", got, want)
	}
	if got, err := store.AuthSaltSecret(); err != nil || hex.EncodeToString(got) != secret {
		t.Errorf("AuthSaltSecret = %x, %v; want the imported %s", got, err, secret)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Errorf("settings.json still in place after the import (err=%v)", err)
	}
	if kept, err := os.ReadFile(path + ".imported"); err != nil || string(kept) != file {
		t.Errorf("settings.json.imported = %q, %v; want the original file", kept, err)
	}

	if err := store.SetThemeColor("ocean"); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(file), 0600); err != nil {
		t.Fatal(err)
	}
	restarted, _ := openTestStore(t, path)
	if got := restarted.GetThemeColor(); got != "ocean" {
		t.Errorf("theme color after a second import = %q; want the database's ocean", got)
	}
}

// TestSet_OneSettingNeverRevertsAnother checks what the settings table is
// for (#3083): two instances on one database each change a different setting,
// and both changes are there for whoever reads next.
func TestSet_OneSettingNeverRevertsAnother(t *testing.T) {
	path := settingsFile(t)
	store1, first := openTestStore(t, path)
	if err := store1.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}

	store2, second := openTestStore(t, path)
	if second == first {
		t.Fatal("the second instance has the first one's handle")
	}
	if !store2.GetRemoteAccess() {
		t.Error("the second instance does not see the first one's change")
	}
	if err := store2.SetThemeColor("ocean"); err != nil {
		t.Fatal(err)
	}
	if err := store2.SetDeviceID("device-2"); err != nil {
		t.Fatal(err)
	}

	store3, _ := openTestStore(t, path)
	if !store3.GetRemoteAccess() || store3.GetThemeColor() != "ocean" || store3.GetDeviceID() != "device-2" {
		t.Errorf("remoteAccess=%v themeColor=%q deviceID=%q; want every change kept",
			store3.GetRemoteAccess(), store3.GetThemeColor(), store3.GetDeviceID())
	}
}

// TestAuthSaltSecret checks the salt secret is made once and survives a
// restart.
func TestAuthSaltSecret(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	first, err := store.AuthSaltSecret()
	if err != nil || len(first) != 32 {
		t.Fatalf("AuthSaltSecret = %d bytes, %v; want 32", len(first), err)
	}
	restarted, _ := openTestStore(t, path)
	second, err := restarted.AuthSaltSecret()
	if err != nil || !bytes.Equal(first, second) {
		t.Errorf("AuthSaltSecret after a restart = %x, %v; want %x", second, err, first)
	}
}

// TestAuthSaltSecret_FirstUsesAgree checks instances that all find a fresh
// install with no secret end up with the same one (#3083): each offers its
// own and reads back the one the database kept.
func TestAuthSaltSecret_FirstUsesAgree(t *testing.T) {
	store, _ := openTestStore(t, settingsFile(t))

	const callers = 16
	secrets := make([][]byte, callers)
	errs := make([]error, callers)
	var wg sync.WaitGroup
	for i := range callers {
		wg.Go(func() { secrets[i], errs[i] = store.AuthSaltSecret() })
	}
	wg.Wait()

	for i := range callers {
		if errs[i] != nil || len(secrets[i]) != 32 || !bytes.Equal(secrets[i], secrets[0]) {
			t.Fatalf("caller %d got %x, %v; caller 0 got %x", i, secrets[i], errs[i], secrets[0])
		}
	}
}

// TestAuthSaltSecret_ReplacesWhatIsNotASecret checks a stored value that is
// not 32 bytes of hex is replaced rather than handed out or left to fail
// every request.
func TestAuthSaltSecret_ReplacesWhatIsNotASecret(t *testing.T) {
	path := settingsFile(t)
	if err := os.WriteFile(path, []byte(`{"authSaltSecret":"not hex"}`), 0600); err != nil {
		t.Fatal(err)
	}
	store, _ := openTestStore(t, path)

	first, err := store.AuthSaltSecret()
	if err != nil || len(first) != 32 {
		t.Fatalf("AuthSaltSecret = %d bytes, %v; want 32", len(first), err)
	}
	if second, err := store.AuthSaltSecret(); err != nil || !bytes.Equal(first, second) {
		t.Errorf("second AuthSaltSecret = %x, %v; want %x", second, err, first)
	}
}

// TestUnbound checks an unbound or nil Store reports ErrNotBound and its
// getters fall back to off rather than panicking.
func TestUnbound(t *testing.T) {
	for _, store := range []*settingsutil.Store{nil, settingsutil.NewStore(nil)} {
		if _, err := store.Load(); !errors.Is(err, settingsutil.ErrNotBound) {
			t.Errorf("Load unbound: %v; want ErrNotBound", err)
		}
		if err := store.SetRemoteAccess(true); !errors.Is(err, settingsutil.ErrNotBound) {
			t.Errorf("SetRemoteAccess unbound: %v; want ErrNotBound", err)
		}
		if _, err := store.AuthSaltSecret(); !errors.Is(err, settingsutil.ErrNotBound) {
			t.Errorf("AuthSaltSecret unbound: %v; want ErrNotBound", err)
		}
		if store.GetRemoteAccess() || store.GetAccessRequestsEnabled() {
			t.Error("an unbound getter answered on")
		}
	}
}

// TestAccessRequests_DefaultOnAndRoundTrip checks requests are on with no
// settings file and with a file written before the setting existed, and that
// turning them off survives a reload.
func TestAccessRequests_DefaultOnAndRoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)
	if !store.GetAccessRequestsEnabled() {
		t.Error("requests should be on with no settings file")
	}

	if err := os.WriteFile(path, []byte(`{"remoteAccessEnabled":true}`), 0600); err != nil {
		t.Fatal(err)
	}
	store, _ = openTestStore(t, path)
	if !store.GetAccessRequestsEnabled() {
		t.Error("requests should be on for a file that predates the setting")
	}

	if err := store.SetAccessRequestsEnabled(false); err != nil {
		t.Fatalf("turn off: %v", err)
	}
	store, queries := openTestStore(t, path)
	if store.GetAccessRequestsEnabled() {
		t.Error("requests should stay off after a reload")
	}
	if !store.GetRemoteAccess() {
		t.Error("turning requests off lost another setting")
	}

	if err := store.SetAccessRequestsEnabled(true); err != nil {
		t.Fatalf("turn on: %v", err)
	}
	value, err := queries.GetSetting(t.Context(), "accessRequestsEnabled")
	if err != nil || value != "true" {
		t.Errorf("stored accessRequestsEnabled = %q, %v; want it recorded as turned on", value, err)
	}
}

// TestAccessRequests_UnreadableSettingsAreOff checks a settings file that
// cannot be parsed keeps requests off rather than opening the sign-in page.
func TestAccessRequests_UnreadableSettingsAreOff(t *testing.T) {
	path := settingsFile(t)
	if err := os.WriteFile(path, []byte("{not json"), 0600); err != nil {
		t.Fatal(err)
	}
	store, _ := openTestStore(t, path)
	if store.GetAccessRequestsEnabled() {
		t.Error("an unparseable settings file turned requests on")
	}
	if _, err := os.Stat(path); err != nil {
		t.Errorf("the file that could not be imported was moved or removed: %v", err)
	}
}

func TestAutoUpdate_DefaultOffAndRoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	got := store.GetAutoUpdate()
	if got.Enabled || got.QuietHour != settingsutil.DefaultAutoUpdateQuietHour {
		t.Fatalf("default GetAutoUpdate = %+v; want disabled at hour %d", got, settingsutil.DefaultAutoUpdateQuietHour)
	}

	if err := store.SetAutoUpdate(settingsutil.AutoUpdateSettings{Enabled: true, QuietHour: 4}); err != nil {
		t.Fatalf("SetAutoUpdate: %v", err)
	}

	reloaded, _ := openTestStore(t, path)
	got = reloaded.GetAutoUpdate()
	if !got.Enabled || got.QuietHour != 4 {
		t.Errorf("reloaded GetAutoUpdate = %+v; want enabled at hour 4", got)
	}

	for _, badHour := range []int{-1, 24, 99} {
		if err := store.SetAutoUpdate(settingsutil.AutoUpdateSettings{Enabled: true, QuietHour: badHour}); !errors.Is(err, settingsutil.ErrInvalidQuietHour) {
			t.Errorf("SetAutoUpdate(hour=%d) err = %v; want ErrInvalidQuietHour", badHour, err)
		}
	}
}

func TestAutoUpdate_TimeZone(t *testing.T) {
	store, _ := openTestStore(t, settingsFile(t))

	if zone := store.GetAutoUpdate().Location(); zone != time.UTC {
		t.Errorf("Location with no zone = %v; want UTC", zone)
	}
	for _, zone := range []string{"America/Los_Angeles", "Etc/GMT+8", "UTC"} {
		if err := store.SetAutoUpdate(settingsutil.AutoUpdateSettings{Enabled: true, QuietHour: 4, TimeZone: zone}); err != nil {
			t.Fatalf("SetAutoUpdate(zone=%q): %v", zone, err)
		}
		if got := store.GetAutoUpdate(); got.TimeZone != zone || got.Location().String() != zone {
			t.Errorf("GetAutoUpdate = %+v in %v; want zone %q", got, got.Location(), zone)
		}
	}
	for _, zone := range []string{"Local", "Mars/Olympus", "../etc/passwd"} {
		if err := store.SetAutoUpdate(settingsutil.AutoUpdateSettings{Enabled: true, QuietHour: 4, TimeZone: zone}); !errors.Is(err, settingsutil.ErrInvalidTimeZone) {
			t.Errorf("SetAutoUpdate(zone=%q) err = %v; want ErrInvalidTimeZone", zone, err)
		}
	}
}

func TestAutoUpdate_UnreadableFailsClosed(t *testing.T) {
	path := settingsFile(t)
	if err := os.WriteFile(path, []byte("{broken json"), 0o600); err != nil {
		t.Fatal(err)
	}
	store, _ := openTestStore(t, path)
	got := store.GetAutoUpdate()
	if got.Enabled || got.QuietHour != settingsutil.DefaultAutoUpdateQuietHour {
		t.Errorf("unreadable store GetAutoUpdate = %+v; want disabled at default hour", got)
	}
}

func TestAutoUpdateState_RoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	now := time.Date(2026, 12, 17, 3, 5, 0, 0, time.UTC)
	nextRetry := now.Add(48 * time.Hour)
	want := settingsutil.AutoUpdateState{
		LastCheckedAt:       &now,
		LastAttemptAt:       &now,
		LastOutcome:         "failed",
		LastError:           "Couldn't install the update right now.",
		ConsecutiveFailures: 2,
		NextRetryAt:         &nextRetry,
		LastScheduledDay:    "2026-12-17",
	}
	if err := store.SetAutoUpdateState(want); err != nil {
		t.Fatalf("SetAutoUpdateState: %v", err)
	}

	got := store.GetAutoUpdateState()
	if got.LastOutcome != want.LastOutcome || got.ConsecutiveFailures != 2 || got.LastScheduledDay != "2026-12-17" {
		t.Errorf("GetAutoUpdateState = %+v; want %+v", got, want)
	}
	if got.NextRetryAt == nil || !got.NextRetryAt.Equal(nextRetry) {
		t.Errorf("NextRetryAt = %v; want %v", got.NextRetryAt, nextRetry)
	}
}

// TestValidateCustomDomain verifies subdomain normalization and strict
// rejection of apex domains, single labels, IPs, reserved suffixes, URLs, and
// malformed DNS labels (#1558).
func TestValidateCustomDomain(t *testing.T) {
	valid := []struct {
		in   string
		want string
	}{
		{"home.example.com", "home.example.com"},
		{"HOME.Example.COM", "home.example.com"},
		{"  home.example.com.  ", "home.example.com"},
		{"quark-1.home.example.co.uk", "quark-1.home.example.co.uk"},
		{"a.b.cd", "a.b.cd"},
		{"123.example.com", "123.example.com"},
		{"xn--cafe-epa.example.com", "xn--cafe-epa.example.com"},
		{"home.example.xn--p1ai", "home.example.xn--p1ai"},
		{strings.Repeat("a", 63) + ".example.com", strings.Repeat("a", 63) + ".example.com"},
	}
	for _, tc := range valid {
		got, err := settingsutil.ValidateCustomDomain(tc.in)
		if err != nil {
			t.Errorf("ValidateCustomDomain(%q) error = %v; want %q", tc.in, err, tc.want)
			continue
		}
		if got != tc.want {
			t.Errorf("ValidateCustomDomain(%q) = %q; want %q", tc.in, got, tc.want)
		}
	}

	invalid := []string{
		"",
		"   ",
		"quark",
		"example.com",
		"example.com.",
		"localhost",
		"home.localhost",
		"quark.local",
		"home.quark.local",
		"ts.net",
		"quark-1234.tailnet.ts.net",
		"100.64.0.1",
		"192.168.1.10",
		"::1",
		"[::1]",
		"https://home.example.com",
		"http://home.example.com",
		"home.example.com:8080",
		"home.example.com/files",
		"home.example.com?foo=bar",
		"home.example.com#section",
		"user@home.example.com",
		"*.example.com",
		"home .example.com",
		"-home.example.com",
		"home-.example.com",
		"home..example.com",
		".home.example.com",
		"home.example.com..",
		"ho_me.example.com",
		"home.example.c",
		"home.example.123",
		strings.Repeat("a", 64) + ".example.com",
		strings.Repeat("a.", 126) + "example.com",
	}
	for _, in := range invalid {
		got, err := settingsutil.ValidateCustomDomain(in)
		if !errors.Is(err, settingsutil.ErrInvalidCustomDomain) {
			t.Errorf("ValidateCustomDomain(%q) = (%q, %v); want ErrInvalidCustomDomain", in, got, err)
		}
	}
}

// TestCustomDomain_RoundTrip verifies custom domain persistence alongside
// existing settings, normalization on write, refusal of invalid input, and
// clearing (#1558).
func TestCustomDomain_RoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)
	if got := store.GetCustomDomain(); got != "" {
		t.Errorf("custom domain initially = %q; want empty", got)
	}
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}

	got, err := store.SetCustomDomain("Home.MyDomain.COM.")
	if err != nil {
		t.Fatalf("SetCustomDomain: %v", err)
	}
	if got != "home.mydomain.com" {
		t.Errorf("SetCustomDomain returned %q; want home.mydomain.com", got)
	}

	store, _ = openTestStore(t, path)
	if got := store.GetCustomDomain(); got != "home.mydomain.com" {
		t.Errorf("GetCustomDomain after reload = %q; want home.mydomain.com", got)
	}
	if !store.GetRemoteAccess() {
		t.Error("setting custom domain lost remoteAccessEnabled")
	}

	if _, err := store.SetCustomDomain("mydomain.com"); !errors.Is(err, settingsutil.ErrInvalidCustomDomain) {
		t.Errorf("SetCustomDomain(apex) = %v; want ErrInvalidCustomDomain", err)
	}
	if got := store.GetCustomDomain(); got != "home.mydomain.com" {
		t.Errorf("refused SetCustomDomain overwrote stored value with %q", got)
	}

	if err := store.ClearCustomDomain(); err != nil {
		t.Fatalf("ClearCustomDomain: %v", err)
	}
	store, _ = openTestStore(t, path)
	if got := store.GetCustomDomain(); got != "" {
		t.Errorf("GetCustomDomain after clear = %q; want empty", got)
	}
}

// TestLyricsLookup_DefaultOffAndRoundTrip checks the lookup starts off, that
// turning it on survives a reload, and that it leaves other settings alone.
func TestLyricsLookup_DefaultOffAndRoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	if got := store.GetLyricsLookup(); got.Enabled {
		t.Fatalf("unset lookup = %+v, want off", got)
	}
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if err := store.SetLyricsLookup(settingsutil.LyricsLookup{Enabled: true}); err != nil {
		t.Fatalf("SetLyricsLookup: %v", err)
	}
	store, _ = openTestStore(t, path)
	if got := store.GetLyricsLookup(); !got.Enabled {
		t.Errorf("after reload = %+v, want on", got)
	}
	if !store.GetRemoteAccess() {
		t.Error("setting the lyrics lookup lost an unrelated setting")
	}
	if err := store.SetLyricsLookup(settingsutil.LyricsLookup{}); err != nil {
		t.Fatal(err)
	}
	if got := store.GetLyricsLookup(); got.Enabled {
		t.Errorf("after turning off = %+v, want off", got)
	}
}

// TestLyricsLookup_FailsClosedWhenUnbound checks a store with no database
// answers off and refuses a write.
func TestLyricsLookup_FailsClosedWhenUnbound(t *testing.T) {
	unbound := &settingsutil.Store{}
	if got := unbound.GetLyricsLookup(); got.Enabled {
		t.Errorf("unbound lookup = %+v, want off", got)
	}
	if err := unbound.SetLyricsLookup(settingsutil.LyricsLookup{Enabled: true}); !errors.Is(err, settingsutil.ErrNotBound) {
		t.Errorf("SetLyricsLookup unbound = %v, want ErrNotBound", err)
	}
}

// TestPhotoMapDefaults_DefaultOnAndRoundTrip checks the defaults start on when
// unset, update both fields atomically in one settings row, survive a reload,
// and leave unrelated settings untouched.
func TestPhotoMapDefaults_DefaultOnAndRoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	wantDefault := settingsutil.PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: true}
	if got := store.GetPhotoMapDefaults(); got != wantDefault {
		t.Fatalf("unset defaults = %+v, want %+v", got, wantDefault)
	}
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}

	first := settingsutil.PhotoMapDefaults{Enabled: false, OpenStreetMapAllowed: true}
	if err := store.SetPhotoMapDefaults(first); err != nil {
		t.Fatalf("SetPhotoMapDefaults(%+v): %v", first, err)
	}
	store, queries := openTestStore(t, path)
	if got := store.GetPhotoMapDefaults(); got != first {
		t.Errorf("after reload = %+v, want %+v", got, first)
	}
	if !store.GetRemoteAccess() {
		t.Error("setting photo map defaults lost an unrelated setting")
	}

	raw, err := queries.GetSetting(t.Context(), "photoMapDefaults")
	if err != nil {
		t.Fatalf("expected photoMapDefaults stored in one row: %v", err)
	}
	var stored settingsutil.PhotoMapDefaults
	if err := json.Unmarshal([]byte(raw), &stored); err != nil || stored != first {
		t.Errorf("stored photoMapDefaults = %q (%+v, err=%v), want %+v", raw, stored, err, first)
	}
	for _, legacyKey := range []string{"photoMapEnabled", "photoMapOpenStreetMapAllowed"} {
		if _, err := queries.GetSetting(t.Context(), legacyKey); !errors.Is(err, sql.ErrNoRows) {
			t.Errorf("separate row %s exists (err=%v); want single atomic photoMapDefaults row", legacyKey, err)
		}
	}

	second := settingsutil.PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: false}
	if err := store.SetPhotoMapDefaults(second); err != nil {
		t.Fatalf("SetPhotoMapDefaults(%+v): %v", second, err)
	}
	store, _ = openTestStore(t, path)
	if got := store.GetPhotoMapDefaults(); got != second {
		t.Errorf("after second reload = %+v, want %+v", got, second)
	}
	if !store.GetRemoteAccess() {
		t.Error("second update lost an unrelated setting")
	}
}

// TestPhotoMapDefaults_FailsClosedWhenUnreadable checks that unbound or
// unreadable settings turn both defaults off so nothing reaches a third party.
func TestPhotoMapDefaults_FailsClosedWhenUnreadable(t *testing.T) {
	wantClosed := settingsutil.PhotoMapDefaults{Enabled: false, OpenStreetMapAllowed: false}
	var unbound *settingsutil.Store
	if got := unbound.GetPhotoMapDefaults(); got != wantClosed {
		t.Errorf("unbound defaults = %+v, want %+v", got, wantClosed)
	}
	if err := unbound.SetPhotoMapDefaults(settingsutil.PhotoMapDefaults{Enabled: true, OpenStreetMapAllowed: true}); !errors.Is(err, settingsutil.ErrNotBound) {
		t.Errorf("SetPhotoMapDefaults unbound = %v, want ErrNotBound", err)
	}

	path := settingsFile(t)
	if err := os.WriteFile(path, []byte("{not json"), 0600); err != nil {
		t.Fatal(err)
	}
	badStore, _ := openTestStore(t, path)
	if got := badStore.GetPhotoMapDefaults(); got != wantClosed {
		t.Errorf("unreadable settings file defaults = %+v, want %+v", got, wantClosed)
	}

	path2 := settingsFile(t)
	corruptStore, queries := openTestStore(t, path2)
	if err := queries.SetSetting(t.Context(), db.SetSettingParams{
		Key:   "photoMapDefaults",
		Value: `"not-an-object"`,
	}); err != nil {
		t.Fatal(err)
	}
	if got := corruptStore.GetPhotoMapDefaults(); got != wantClosed {
		t.Errorf("corrupt photoMapDefaults row = %+v, want %+v", got, wantClosed)
	}
}

// TestValidateThemeColor checks the three shapes a theme color may take and that
// everything else is ErrInvalidThemeColor.
func TestValidateThemeColor(t *testing.T) {
	for _, tc := range []struct {
		themeColor string
		valid      bool
	}{
		{"", true},
		{"teal", true},
		{"a", true},
		{"deep-blue-2", true},
		{"a" + strings.Repeat("b", 31), true},
		{"#0ea5e9", true},
		{"#000000", true},
		{"a" + strings.Repeat("b", 32), false},
		{"Teal", false},
		{"2teal", false},
		{"-teal", false},
		{"teal blue", false},
		{"teal_blue", false},
		{"teal\n", false},
		{" teal", false},
		{"#0EA5E9", false},
		{"#0ea5e", false},
		{"#0ea5e9f", false},
		{"#0ea5e9ff", false},
		{"#ggggggg", false},
		{"#gggggg", false},
		{"0ea5e9#", false},
		{"#", false},
		{"rgb(1,2,3)", false},
		{"../../etc/passwd", false},
		{"<script>", false},
	} {
		err := settingsutil.ValidateThemeColor(tc.themeColor)
		if tc.valid && err != nil {
			t.Errorf("ValidateThemeColor(%q) = %v, want it accepted", tc.themeColor, err)
		}
		if !tc.valid && !errors.Is(err, settingsutil.ErrInvalidThemeColor) {
			t.Errorf("ValidateThemeColor(%q) = %v, want ErrInvalidThemeColor", tc.themeColor, err)
		}
	}
}

// TestThemeColor_RoundTrip checks the theme color is empty until an admin chooses,
// survives a reload beside the other settings, refuses a malformed value
// without storing it, and clears with the empty string.
func TestThemeColor_RoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)
	if got := store.GetThemeColor(); got != "" {
		t.Errorf("theme color with no settings file = %q, want empty", got)
	}
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}

	for _, themeColor := range []string{"teal", "#0ea5e9"} {
		if err := store.SetThemeColor(themeColor); err != nil {
			t.Fatalf("SetThemeColor(%q): %v", themeColor, err)
		}
		store, _ = openTestStore(t, path)
		if got := store.GetThemeColor(); got != themeColor {
			t.Errorf("theme color after a reload = %q, want %q", got, themeColor)
		}
	}
	if !store.GetRemoteAccess() {
		t.Error("setting the theme color lost another setting")
	}

	if err := store.SetThemeColor("Not A Color"); !errors.Is(err, settingsutil.ErrInvalidThemeColor) {
		t.Errorf("SetThemeColor with a malformed value = %v, want ErrInvalidThemeColor", err)
	}
	if got := store.GetThemeColor(); got != "#0ea5e9" {
		t.Errorf("a refused theme color changed the stored one to %q", got)
	}

	if err := store.SetThemeColor(""); err != nil {
		t.Fatalf("clear: %v", err)
	}
	store, _ = openTestStore(t, path)
	if got := store.GetThemeColor(); got != "" {
		t.Errorf("theme color after clearing = %q, want empty", got)
	}
}
