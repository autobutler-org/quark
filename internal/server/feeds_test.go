package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/feeds"
	"github.com/autobutler-org/quark/internal/notifications"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

func TestFeeds_ReadStarredSyncRoutes(t *testing.T) {
	t.Setenv("HOME", t.TempDir())

	database := dbtest.NewDB(t)
	settings := settingsutil.NewStore(database.Queries)
	ctx := context.Background()

	_, err := authutil.Setup(ctx, authutil.SetupParams{
		Database:   database,
		Files:      vfstest.NewMemVFS("files"),
		Username:   "admin",
		AuthKey:    dbtest.AuthKey("admin-password"),
		SaltSecret: dbtest.SaltSecret,
	})
	if err != nil {
		t.Fatalf("authutil.Setup: %v", err)
	}
	hash, err := authutil.HashKey(dbtest.AuthKey("member-password"))
	if err != nil {
		t.Fatal(err)
	}
	memberUser, err := database.Queries.CreateUser(ctx, db.CreateUserParams{
		Username: "member", AuthKeyHash: hash,
	})
	if err != nil {
		t.Fatalf("CreateUser member: %v", err)
	}
	if err := database.Queries.InsertUserAppGrant(ctx, db.InsertUserAppGrantParams{UserID: memberUser.ID, AppID: authutil.AppFeeds}); err != nil {
		t.Fatalf("grant member Feeds: %v", err)
	}
	member, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
		Username: "member",
		AuthKey:  dbtest.AuthKey("member-password"),
	})
	if err != nil {
		t.Fatalf("Login member: %v", err)
	}

	deps := NewDeps()
	deps.Database = database
	deps.Settings = settings
	deps.EventBus = eventbus.New()

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, deps.MiddlewareConfig(policies))
	setupRouters(engine, nil, deps, policies)
	t.Cleanup(deps.Background.Wait)

	req := func(method, path, token, body string) *httptest.ResponseRecorder {
		var r io.Reader
		if body != "" {
			r = strings.NewReader(body)
		}
		httpReq := httptest.NewRequest(method, path, r)
		if token != "" {
			httpReq.Header.Set("Authorization", "Bearer "+token)
		}
		if body != "" {
			httpReq.Header.Set("Content-Type", "application/json")
		}
		rec := httptest.NewRecorder()
		engine.ServeHTTP(rec, httpReq)
		return rec
	}

	// Unauthenticated requests fail with 401 across the mounted feeds routes.
	if w := req(http.MethodGet, "/api/v1/feeds/entries", "", ""); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth GET /feeds/entries = %d, want 401", w.Code)
	}
	if w := req(http.MethodPost, "/api/v1/feeds/mark-read", "", "{}"); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth POST /feeds/mark-read = %d, want 401", w.Code)
	}
	if w := req(http.MethodGet, "/api/v1/feeds/entries/1/images/imgKey1", "", ""); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth GET entry image = %d, want 401", w.Code)
	}
	if w := req(http.MethodGet, "/api/v1/feeds/opml", "", ""); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth GET /feeds/opml = %d, want 401", w.Code)
	}
	if w := req(http.MethodPost, "/api/v1/feeds/opml/preview", "", `<opml version="2.0"><body/></opml>`); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth POST /feeds/opml/preview = %d, want 401", w.Code)
	}
	if w := req(http.MethodPost, "/api/v1/feeds/opml/import", "", `<opml version="2.0"><body/></opml>`); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth POST /feeds/opml/import = %d, want 401", w.Code)
	}

	// Seed a feed owned by member.
	feedRow, err := database.Queries.CreateFeed(ctx, db.CreateFeedParams{
		UserID: memberUser.ID,
		Url:    "https://203.0.113.5/feed.xml",
		Title:  "Member Feed",
		Folder: "Tech",
	})
	if err != nil {
		t.Fatal(err)
	}

	// Cross-router flow: PATCH /feeds/{id} sets notifyMode, GET /notifications surfaces member's feed batches
	// (respecting quiet hours), and POST /feeds/notifications/dismiss clears them.
	if w := req(http.MethodPatch, fmt.Sprintf("/api/v1/feeds/%d", feedRow.ID), member.SessionToken, `{"notifyMode":"all"}`); w.Code != http.StatusOK {
		t.Fatalf("PATCH notifyMode = %d %s", w.Code, w.Body.String())
	} else {
		var updated feeds.Feed
		if err := json.Unmarshal(w.Body.Bytes(), &updated); err != nil {
			t.Fatal(err)
		}
		if updated.NotifyMode != feeds.NotifyModeAll {
			t.Fatalf("updated feed = %+v, want notifyMode=all", updated)
		}
	}

	if _, err := database.Queries.CreateFeedNotificationBatch(ctx, db.CreateFeedNotificationBatchParams{
		UserID:     memberUser.ID,
		Mode:       feeds.NotifyModeAll,
		EntryCount: 3,
		FeedCount:  1,
		FeedID:     sql.NullInt64{Int64: feedRow.ID, Valid: true},
		FeedName:   "Member Feed",
		CreatedAt:  time.Now().UTC(),
	}); err != nil {
		t.Fatal(err)
	}

	w := req(http.MethodGet, "/api/v1/notifications", member.SessionToken, "")
	if w.Code != http.StatusOK {
		t.Fatalf("member GET /notifications = %d %s", w.Code, w.Body.String())
	}
	var notificationRes notifications.ListResult
	if err := json.Unmarshal(w.Body.Bytes(), &notificationRes); err != nil {
		t.Fatal(err)
	}
	if len(notificationRes.Notifications) != 1 ||
		notificationRes.Notifications[0].Type != notifications.TypeFeedNewEntries ||
		notificationRes.Notifications[0].Link != fmt.Sprintf("/feeds?feedId=%d", feedRow.ID) ||
		notificationRes.Notifications[0].EntryCount != 3 {
		t.Fatalf("member notifications = %+v", notificationRes)
	}

	// Dismiss via POST /api/v1/feeds/notifications/dismiss clears active batch.
	if w := req(http.MethodPost, "/api/v1/feeds/notifications/dismiss", member.SessionToken, fmt.Sprintf(`{"feedId":%d}`, feedRow.ID)); w.Code != http.StatusOK {
		t.Fatalf("POST /feeds/notifications/dismiss = %d %s", w.Code, w.Body.String())
	}
	w = req(http.MethodGet, "/api/v1/notifications", member.SessionToken, "")
	if w.Code != http.StatusOK {
		t.Fatalf("member GET /notifications after dismiss = %d %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &notificationRes); err != nil {
		t.Fatal(err)
	}
	if len(notificationRes.Notifications) != 0 {
		t.Fatalf("member notifications after dismiss = %+v, want none", notificationRes)
	}
}
