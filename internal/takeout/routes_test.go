package takeout_test

import (
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/takeout"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/gin-gonic/gin"
)

// A Takeout zip queues one import of every zip of its export, into a
// "Google Photos" folder beside them (#4446). What is not a zip, a zip that
// is not there, and one beside which the caller cannot add files are refused.
func TestStartImportRoute(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	storage := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)
	user := testkit.CreateUser(t, database, "bob")
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: eventbus.New()})
	// The queue is not run: the import's own tests cover what the job does.
	queue.Register(jobutil.RegisterParams{Kind: takeout.Kind, Handler: takeout.NewHandler(takeout.NewHandlerParams{
		Database: database, Storage: storage.Service, Registry: storage.Registry,
	})})
	principal := accessutil.System
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return principal }),
		testkit.WithRouter(takeout.NewRouter(takeout.Deps{
			Database: database, JobQueue: queue, Storage: storage.Service, VFSRegistry: storage.Registry,
		})),
	)

	shared := filepath.Join(storage.FilesPath, "shared")
	if err := os.MkdirAll(shared, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"takeout-20241201T101010Z-001.zip", "takeout-20241201T101010Z-002.zip", "takeout-20230101T000000Z-001.zip", "a.jpg"} {
		if err := os.WriteFile(filepath.Join(shared, name), []byte("PK"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	start := func(archive string) (int, map[string]any) {
		w := testkit.DoJSON(engine, http.MethodPost, "/api/v0/photos/takeout-imports", map[string]string{"archivePath": archive})
		var body map[string]any
		if w.Code == http.StatusAccepted {
			body = testkit.DecodeJSON[map[string]any](t, w)
		}
		return w.Code, body
	}

	code, body := start("shared/takeout-20241201T101010Z-002.zip")
	if code != http.StatusAccepted {
		t.Fatalf("start = %d", code)
	}
	wantArchives := []any{"shared/takeout-20241201T101010Z-001.zip", "shared/takeout-20241201T101010Z-002.zip"}
	if body["relPath"] != "shared/Google Photos" || !reflect.DeepEqual(body["archives"], wantArchives) || body["jobId"] == nil {
		t.Errorf("start answered %v, want the export's two zips into shared/Google Photos", body)
	}

	for archive, want := range map[string]int{
		"shared/a.jpg":       http.StatusBadRequest,
		"shared/missing.zip": http.StatusNotFound,
	} {
		if code, _ := start(archive); code != want {
			t.Errorf("start %s = %d, want %d", archive, code, want)
		}
	}

	principal = accessutil.Principal{UserID: user.ID}
	testkit.GrantPathAccess(t, database, user.ID, "shared", accessutil.Read)
	if code, _ := start("shared/takeout-20241201T101010Z-001.zip"); code != http.StatusForbidden {
		t.Errorf("start with read access = %d, want 403", code)
	}
}
