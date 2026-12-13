package settingsutil_test

import (
	"bytes"
	"database/sql"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"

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

func TestGetRemoteAccess_PersistsAcrossReset(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatalf("SetRemoteAccess: %v", err)
	}

	// A restart: a new handle on the same database.
	restarted, _ := openTestStore(t, path)
	if !restarted.GetRemoteAccess() {
		t.Error("expected enabled=true after a restart")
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
