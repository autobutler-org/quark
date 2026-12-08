package v0_photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	v0_photos "github.com/autobutler-org/quark/internal/server/api/v0/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// newTimelineEngine serves the photos router over three photos taken in two
// months, the last of them at 23:30 UTC on the last day of February.
func newTimelineEngine(t *testing.T) *gin.Engine {
	t.Helper()
	reg := vfs.NewRegistry()
	mem := vfs.NewMemVFS("files")
	if err := reg.Register(vfs.Namespace{ID: "files", Description: "files"}, mem); err != nil {
		t.Fatalf("Register: %v", err)
	}
	database := dbtest.NewDB(t)
	deps := deputil.NewDependencies().WithVFSRegistry(reg).WithDatabase(database)
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	engine.Use(func(c *gin.Context) {
		c = ctxutil.With(c, "deps", deps)
		c = ctxutil.With(c, "principal", accessutil.System)
		c.Next()
	})
	serverutil.RegisterRouterWithGroup(engine.Group("/api/v0"), v0_photos.NewRouter())

	ctx := context.Background()
	for name, at := range map[string]time.Time{
		"jan.jpg":     time.Date(2024, 1, 10, 12, 0, 0, 0, time.UTC),
		"feb.jpg":     time.Date(2024, 2, 10, 12, 0, 0, 0, time.UTC),
		"feb-end.jpg": time.Date(2024, 2, 29, 23, 30, 0, 0, time.UTC),
	} {
		if err := mem.Write(ctx, "/"+name, strings.NewReader("img"), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
			t.Fatalf("seed %s: %v", name, err)
		}
		if err := database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath: name, TakenAt: sql.NullTime{Time: at, Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	return engine
}

func getTimeline(t *testing.T, engine *gin.Engine, query string) v0_photos.PhotoTimelineResponse {
	t.Helper()
	w := doPhotosReq(engine, http.MethodGet, "/api/v0/photos/timeline?"+query, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("timeline returned %d: %s", w.Code, w.Body.String())
	}
	var resp v0_photos.PhotoTimelineResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	return resp
}

// TestGetPhotoTimeline_CountsPerMonth: GET /photos/timeline answers the
// library's months in the listing's order, cut in the caller's calendar
// (#4494).
func TestGetPhotoTimeline_CountsPerMonth(t *testing.T) {
	engine := newTimelineEngine(t)

	resp := getTimeline(t, engine, "sort=taken&order=asc")
	if got, want := fmt.Sprint(resp.Months), "[{2024 1 1} {2024 2 2}]"; got != want {
		t.Errorf("months = %s, want %s", got, want)
	}
	if resp.Total != 3 {
		t.Errorf("total = %d, want 3", resp.Total)
	}

	// An hour east of UTC, the end of February is the first of March.
	resp = getTimeline(t, engine, "sort=taken&order=desc&utcOffset=60")
	if got, want := fmt.Sprint(resp.Months), "[{2024 3 1} {2024 2 1} {2024 1 1}]"; got != want {
		t.Errorf("months = %s, want %s", got, want)
	}

	resp = getTimeline(t, engine, "sort=taken&q=feb")
	if got, want := fmt.Sprint(resp.Months), "[{2024 2 2}]"; got != want {
		t.Errorf("searched months = %s, want %s", got, want)
	}
}

// TestGetPhotoTimeline_RefusesWhatHasNoMonths: a sort without dates, an
// offset no time zone uses, and an unknown collection are the caller's
// mistakes.
func TestGetPhotoTimeline_RefusesWhatHasNoMonths(t *testing.T) {
	engine := newTimelineEngine(t)
	for _, query := range []string{
		"sort=name", "sort=size", "utcOffset=900", "utcOffset=east", "collection=nope",
	} {
		w := doPhotosReq(engine, http.MethodGet, "/api/v0/photos/timeline?"+query, nil)
		if w.Code != http.StatusBadRequest {
			t.Errorf("%s: status %d, want 400: %s", query, w.Code, w.Body.String())
		}
	}
}
