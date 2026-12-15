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

	admin, err := authutil.Setup(ctx, authutil.SetupParams{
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

	// Unauthenticated requests fail with 401.
	if w := req(http.MethodGet, "/api/v0/feeds/entries", "", ""); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth GET /feeds/entries = %d, want 401", w.Code)
	}
	if w := req(http.MethodPost, "/api/v0/feeds/mark-read", "", "{}"); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth POST /feeds/mark-read = %d, want 401", w.Code)
	}

	// Seed a feed and two entries owned by member.
	feedRow, err := database.Queries.CreateFeed(ctx, db.CreateFeedParams{
		UserID: memberUser.ID,
		Url:    "https://203.0.113.5/feed.xml",
		Title:  "Member Feed",
		Folder: "Tech",
	})
	if err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 6, 15, 10, 0, 0, 0, time.UTC)
	e1ID, err := database.Queries.InsertFeedEntryIfAbsent(ctx, db.InsertFeedEntryIfAbsentParams{
		FeedID:      feedRow.ID,
		Guid:        "m1",
		Url:         "https://203.0.113.5/1",
		Title:       "First",
		PublishedAt: sql.NullTime{Time: now, Valid: true},
		FetchedAt:   now,
		Content:     "<p>One</p>",
		ContentHash: "h1",
	})
	if err != nil {
		t.Fatal(err)
	}
	e2ID, err := database.Queries.InsertFeedEntryIfAbsent(ctx, db.InsertFeedEntryIfAbsentParams{
		FeedID:      feedRow.ID,
		Guid:        "m2",
		Url:         "https://203.0.113.5/2",
		Title:       "Second",
		PublishedAt: sql.NullTime{Time: now.Add(time.Minute), Valid: true},
		FetchedAt:   now,
		Content:     "<p>Two</p>",
		ContentHash: "h2",
	})
	if err != nil {
		t.Fatal(err)
	}

	// Admin cannot read or mutate member's feed or entries (404).
	if w := req(http.MethodGet, fmt.Sprintf("/api/v0/feeds/entries/%d", e1ID), admin.SessionToken, ""); w.Code != http.StatusNotFound {
		t.Fatalf("admin GET member entry = %d, want 404", w.Code)
	}
	if w := req(http.MethodPatch, fmt.Sprintf("/api/v0/feeds/entries/%d/state", e1ID), admin.SessionToken, `{"read":true}`); w.Code != http.StatusNotFound {
		t.Fatalf("admin PATCH member entry state = %d, want 404", w.Code)
	}
	if w := req(http.MethodPost, "/api/v0/feeds/mark-read", admin.SessionToken, fmt.Sprintf(`{"feedId":%d}`, feedRow.ID)); w.Code != http.StatusNotFound {
		t.Fatalf("admin POST mark-read member feed = %d, want 404", w.Code)
	}

	// Member sees unreadCount == 2 on GET /feeds.
	w := req(http.MethodGet, "/api/v0/feeds", member.SessionToken, "")
	if w.Code != http.StatusOK {
		t.Fatalf("member GET /feeds = %d %s", w.Code, w.Body.String())
	}
	var listed []feeds.Feed
	if err := json.Unmarshal(w.Body.Bytes(), &listed); err != nil {
		t.Fatal(err)
	}
	if len(listed) != 1 || listed[0].UnreadCount != 2 {
		t.Fatalf("member feeds = %+v, want unreadCount=2", listed)
	}

	// Member marks e1 read & starred online, then reconciles an offline read:false/starred:false (conflict rule preserves true).
	if w := req(http.MethodPatch, fmt.Sprintf("/api/v0/feeds/entries/%d/state", e1ID), member.SessionToken, `{"read":true,"starred":true}`); w.Code != http.StatusOK {
		t.Fatalf("PATCH state = %d %s", w.Code, w.Body.String())
	}
	w = req(http.MethodPost, "/api/v0/feeds/entries/state/reconcile", member.SessionToken, fmt.Sprintf(`{"items":[{"entryId":%d,"read":false,"starred":false}]}`, e1ID))
	if w.Code != http.StatusOK {
		t.Fatalf("POST reconcile = %d %s", w.Code, w.Body.String())
	}
	var rec feeds.ReconcileResult
	if err := json.Unmarshal(w.Body.Bytes(), &rec); err != nil {
		t.Fatal(err)
	}
	if rec.Changed != 0 || len(rec.States) != 1 || !rec.States[0].Read || !rec.States[0].Starred {
		t.Fatalf("reconcile = %+v", rec)
	}

	// Member marks remaining entry e2 read via mark-read.
	w = req(http.MethodPost, "/api/v0/feeds/mark-read", member.SessionToken, `{"folder":"Tech"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("POST mark-read = %d %s", w.Code, w.Body.String())
	}
	var markRes feeds.MarkAllReadResult
	if err := json.Unmarshal(w.Body.Bytes(), &markRes); err != nil {
		t.Fatal(err)
	}
	if markRes.MarkedCount != 1 {
		t.Fatalf("mark-read = %+v, want markedCount=1", markRes)
	}
	w = req(http.MethodGet, fmt.Sprintf("/api/v0/feeds/entries/%d", e2ID), member.SessionToken, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET e2 = %d", w.Code)
	}
	var gotE2 feeds.FeedEntry
	if err := json.Unmarshal(w.Body.Bytes(), &gotE2); err != nil {
		t.Fatal(err)
	}
	if !gotE2.Read {
		t.Fatalf("e2 should be read: %+v", gotE2)
	}

	// Image proxy route requires authentication, enforces per-account isolation
	// even for admins, and returns 404 for unknown image keys.
	if err := database.Queries.InsertFeedEntryImage(ctx, db.InsertFeedEntryImageParams{
		EntryID:     e1ID,
		ImageKey:    "imgKey1",
		OriginalUrl: "https://203.0.113.5/photo.png",
	}); err != nil {
		t.Fatal(err)
	}
	if w := req(http.MethodGet, fmt.Sprintf("/api/v0/feeds/entries/%d/images/imgKey1", e1ID), "", ""); w.Code != http.StatusUnauthorized {
		t.Fatalf("unauth GET entry image = %d, want 401", w.Code)
	}
	if w := req(http.MethodGet, fmt.Sprintf("/api/v0/feeds/entries/%d/images/imgKey1", e1ID), admin.SessionToken, ""); w.Code != http.StatusNotFound {
		t.Fatalf("admin GET member entry image = %d, want 404", w.Code)
	}
	if w := req(http.MethodGet, fmt.Sprintf("/api/v0/feeds/entries/%d/images/missing", e1ID), member.SessionToken, ""); w.Code != http.StatusNotFound {
		t.Fatalf("member GET missing entry image = %d, want 404", w.Code)
	}
}
