package notifications_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/notifications"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

// backedUp gives a backup drive one complete run, completed at, scans it
// into the drive's run cache, and confirms the Backup Key so tests of
// backup_due/backup_stale/offsite see only the notification they check.
func (h harness) backedUp(t *testing.T, at time.Time) {
	t.Helper()
	h.backedUpUnconfirmed(t, at)
	if _, err := backup.ConfirmBackupKey(context.Background(), h.queries, ""); err != nil {
		t.Fatal(err)
	}
}

// backedUpUnconfirmed gives a backup drive one complete run without confirming
// the Backup Key.
func (h harness) backedUpUnconfirmed(t *testing.T, at time.Time) {
	t.Helper()
	ctx := context.Background()
	fake := backup.NewFakeResticRunner()
	t.Cleanup(backup.SetResticRunner(fake))
	if err := h.queries.UpsertDeviceRole(ctx, db.UpsertDeviceRoleParams{DeviceSerial: "BK", Role: "snapshot-backup"}); err != nil {
		t.Fatal(err)
	}
	drive := vfstest.NewMemVFS(vfs.FilesNamespace("BK"))
	if _, err := fake.SeedRun(ctx, drive, backup.SeedRunParams{
		Folder:      "2026-10-01 09.00",
		CompletedAt: at,
		Drives:      []backup.ManifestDrive{{Folder: "Built-in storage"}},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := backup.RefreshRunCache(ctx, h.queries, "BK", drive); err != nil {
		t.Fatal(err)
	}
}

// harness is the router on a real database holding an admin and a member.
type harness struct {
	engine            *gin.Engine
	queries           db.Querier
	sqlDB             *sql.DB
	adminID, memberID int64
}

// newHarness serves the router to a caller named by the X-Test-User header:
// "admin", "member", or nobody.
func newHarness(t *testing.T) harness {
	t.Helper()
	database := dbtest.NewDB(t)
	adminID := testkit.CreateUser(t, database, "admin").ID
	memberID := testkit.CreateUser(t, database, "member").ID
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			switch c.GetHeader("X-Test-User") {
			case "admin":
				c = ctxutil.With(c, "principal", accessutil.Principal{UserID: adminID, IsAdmin: true})
			case "member":
				c = ctxutil.With(c, "principal", accessutil.Principal{UserID: memberID})
			}
			c.Next()
		}),
		testkit.WithRouter(notifications.NewRouter(notifications.Deps{Database: database})),
	)
	return harness{engine: engine, queries: database.Queries, sqlDB: database.Db, adminID: adminID, memberID: memberID}
}

// disable turns backup_due off in one account's own settings.
func (h harness) disable(t *testing.T, userID int64) {
	t.Helper()
	if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{
		Queries: h.queries, UserID: userID,
		Settings: usersettingsutil.Settings{DisabledNotifications: []notifications.Type{notifications.TypeBackupDue}},
	}); err != nil {
		t.Fatal(err)
	}
}

func (h harness) list(t *testing.T, user string) []notifications.Notification {
	t.Helper()
	req := httptest.NewRequest(http.MethodGet, "/api/v1/notifications", nil)
	req.Header.Set("X-Test-User", user)
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("GET as %s = %d: %s", user, w.Code, w.Body.String())
	}
	var result notifications.ListResult
	if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	if result.Notifications == nil {
		t.Fatalf("notifications is not an array: %s", w.Body.String())
	}
	return result.Notifications
}

func TestListNotifications_AdminWithNoBackupIsDue(t *testing.T) {
	h := newHarness(t)
	got := h.list(t, "admin")
	if len(got) != 1 || got[0].Type != notifications.TypeBackupDue || got[0].Link != "/settings/storage" {
		t.Fatalf("notifications = %+v, want one backup_due linking to /settings/storage", got)
	}
}

func TestListNotifications_ClearsAfterSnapshot(t *testing.T) {
	h := newHarness(t)
	h.backedUp(t, time.Now())
	if got := h.list(t, "admin"); len(got) != 0 {
		t.Fatalf("notifications after a snapshot = %+v, want none", got)
	}
}

func TestListNotifications_AdminWithOldBackupIsStale(t *testing.T) {
	h := newHarness(t)
	last := time.Now().Add(-notifications.BackupStaleAfter - time.Hour)
	h.backedUp(t, last)
	got := h.list(t, "admin")
	if len(got) != 1 || got[0].Type != notifications.TypeBackupStale || got[0].LastBackupAt == nil {
		t.Fatalf("notifications = %+v, want one backup_stale with lastBackupAt", got)
	}
}

func TestListNotifications_NonAdminGetsNone(t *testing.T) {
	h := newHarness(t)
	if got := h.list(t, "member"); len(got) != 0 {
		t.Fatalf("a member's notifications = %+v, want none", got)
	}
}

// TestListNotifications_DisabledTypeIsOmitted checks the caller's own setting
// is the one read: another account turning backup_due off changes nothing for
// the admin, and the admin turning it off leaves them with none.
func TestListNotifications_DisabledTypeIsOmitted(t *testing.T) {
	h := newHarness(t)
	h.disable(t, h.memberID)
	if got := h.list(t, "admin"); len(got) != 1 {
		t.Fatalf("notifications after another account turned backup_due off = %+v, want one", got)
	}
	h.disable(t, h.adminID)
	if got := h.list(t, "admin"); len(got) != 0 {
		t.Fatalf("notifications with backup_due turned off = %+v, want none", got)
	}
}

// TestListNotifications_OneAdminDisabledPerAccount checks one_admin reaches
// the only admin once the member is a week old, and that the member turning it
// off changes nothing for the admin while the admin turning it off hides it.
func TestListNotifications_OneAdminDisabledPerAccount(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	if _, err := h.queries.PromoteToAdmin(ctx, "admin"); err != nil {
		t.Fatal(err)
	}
	if _, err := h.sqlDB.ExecContext(ctx, `UPDATE users SET created_at = $1 WHERE id = $2`,
		time.Now().Add(-notifications.OneAdminAfter), h.memberID); err != nil {
		t.Fatal(err)
	}
	hasOneAdmin := func(user string) bool {
		return slices.ContainsFunc(h.list(t, user), func(n notifications.Notification) bool {
			return n.Type == notifications.TypeOneAdmin
		})
	}
	if !hasOneAdmin("admin") {
		t.Fatal("the only admin has no one_admin")
	}
	if hasOneAdmin("member") {
		t.Fatal("the member got one_admin")
	}
	turnOff := func(userID int64) {
		t.Helper()
		if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
			Queries: h.queries, UserID: userID,
			Settings: usersettingsutil.Settings{DisabledNotifications: []notifications.Type{notifications.TypeOneAdmin}},
		}); err != nil {
			t.Fatal(err)
		}
	}
	turnOff(h.memberID)
	if !hasOneAdmin("admin") {
		t.Fatal("the member turning one_admin off hid it from the admin")
	}
	turnOff(h.adminID)
	if hasOneAdmin("admin") {
		t.Fatal("one_admin turned off is still listed")
	}
}

func TestListNotifications_RequiresSignIn(t *testing.T) {
	h := newHarness(t)
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/api/v1/notifications", nil))
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("GET with no caller = %d, want 401: %s", w.Code, w.Body.String())
	}
}

// A backup drive whose check by the Quark failed raises backup_check_failed
// for admins, naming the drive and when it was checked; members get none.
func TestListNotifications_FailedCheckNotifiesAdmins(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	fake := backup.NewFakeResticRunner()
	t.Cleanup(backup.SetResticRunner(fake))
	if err := h.queries.UpsertDeviceRole(ctx, db.UpsertDeviceRoleParams{DeviceSerial: "BK", Role: "snapshot-backup"}); err != nil {
		t.Fatal(err)
	}
	drive := vfstest.NewMemVFS(vfs.FilesNamespace("BK"))
	run, err := fake.SeedRun(ctx, drive, backup.SeedRunParams{
		Folder:      "2026-12-01 09.00",
		CompletedAt: time.Now().Add(-time.Hour),
		Drives:      []backup.ManifestDrive{{Folder: "Built-in storage"}},
		Files:       map[string]string{"Built-in storage/a.txt": "a"},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := drive.Delete(ctx, backup.ResticRepoDir+"/data/"+run.SnapshotID, vfs.DeleteOptions{Recursive: true}); err != nil {
		t.Fatal(err)
	}
	reg := vfs.NewRegistry()
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("BK")}, drive); err != nil {
		t.Fatal(err)
	}
	if _, err := backup.CheckDueBackups(backup.CheckDueBackupsParams{Ctx: ctx, Queries: h.queries, Registry: reg}); err != nil {
		t.Fatal(err)
	}
	if _, err := backup.ConfirmBackupKey(ctx, h.queries, ""); err != nil {
		t.Fatal(err)
	}

	got := h.list(t, "admin")
	if len(got) != 1 || got[0].Type != notifications.TypeBackupCheckFailed || got[0].DeviceSerial != "BK" ||
		got[0].CheckedAt == nil || got[0].Link != notifications.BackupLink {
		t.Fatalf("notifications = %+v, want one backup_check_failed for BK", got)
	}
	if got := h.list(t, "member"); len(got) != 0 {
		t.Errorf("a member's notifications = %+v, want none", got)
	}
}

func TestListNotifications_MemberGetsFeedWithoutAdminBackupsAndHonorsMute(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	feed, err := h.queries.CreateFeed(ctx, db.CreateFeedParams{
		UserID: h.memberID,
		Url:    "https://203.0.113.5/feed.xml?token=secret",
		Title:  "Member Tech",
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.queries.CreateFeedNotificationBatch(ctx, db.CreateFeedNotificationBatchParams{
		UserID:     h.memberID,
		Mode:       "all",
		EntryCount: 4,
		FeedCount:  1,
		FeedID:     sql.NullInt64{Int64: feed.ID, Valid: true},
		FeedName:   "Member Tech",
		CreatedAt:  time.Now().UTC(),
	}); err != nil {
		t.Fatal(err)
	}

	got := h.list(t, "member")
	if len(got) != 1 || got[0].Type != notifications.TypeFeedNewEntries || got[0].EntryCount != 4 || got[0].FeedID != feed.ID {
		t.Fatalf("member notifications = %+v, want 1 feed_new_entries without backup alerts", got)
	}
	raw, _ := json.Marshal(got)
	if strings.Contains(string(raw), "secret") || strings.Contains(string(raw), "203.0.113.5") {
		t.Fatalf("response leaked feed URL: %s", raw)
	}

	// Admin does not see member's feed notification, only backup_due.
	adminGot := h.list(t, "admin")
	if len(adminGot) != 1 || adminGot[0].Type != notifications.TypeBackupDue {
		t.Fatalf("admin notifications = %+v, want only backup_due", adminGot)
	}

	// Member muting feed_new_entries omits it.
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries: h.queries,
		UserID:  h.memberID,
		Settings: usersettingsutil.Settings{
			DisabledNotifications: []notifications.Type{notifications.TypeFeedNewEntries},
		},
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.list(t, "member"); len(got) != 0 {
		t.Fatalf("member notifications when muted = %+v, want none", got)
	}
}

// TestListNotifications_CalendarReminderGoesToWhoTheEventIsFor checks the
// bell reminds the person an event is for, not the account that added it,
// until that account turns on calendarRemindEveryone in its own settings
// (#4857).
func TestListNotifications_CalendarReminderGoesToWhoTheEventIsFor(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	start := time.Now().Add(10 * time.Minute)
	reminder := 30
	if _, err := calendar.CreateEvent(ctx, calendar.CreateEventParams{
		Queries: h.queries, CreatedBy: h.adminID,
		Input: calendar.EventInput{
			Title: "Member's dentist", Start: start, End: start.Add(time.Hour), ReminderMinutes: &reminder,
			People: &calendar.People{Usernames: []string{"member"}},
		},
	}); err != nil {
		t.Fatal(err)
	}
	reminders := func(user string) []string {
		t.Helper()
		var titles []string
		for _, n := range h.list(t, user) {
			if n.Type == notifications.TypeCalendarReminder {
				titles = append(titles, n.EventTitle)
			}
		}
		return titles
	}
	if got := reminders("member"); len(got) != 1 {
		t.Errorf("member's reminders = %v, want the dentist", got)
	}
	if got := reminders("admin"); len(got) != 0 {
		t.Errorf("admin's reminders = %v, want none: the event is not theirs", got)
	}
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries: h.queries, UserID: h.adminID,
		Settings: usersettingsutil.Settings{CalendarRemindEveryone: true},
	}); err != nil {
		t.Fatal(err)
	}
	if got := reminders("admin"); len(got) != 1 {
		t.Errorf("admin's reminders with everyone's on = %v, want the dentist", got)
	}
}

// TestListNotifications_BirthdayAndAnniversaryAgeTitle checks that due
// birthday and anniversary reminders format the occurrence age or year count
// when a starting year was given, and keep the plain title when omitted (#4820).
func TestListNotifications_BirthdayAndAnniversaryAgeTitle(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	today := time.Now().UTC()
	// Reminder at 00:00 UTC on the day itself so it is due all day today.
	atMidnight := 0
	add := func(title string, year int, kind calendar.EventKind) {
		t.Helper()
		day := time.Date(year, today.Month(), today.Day(), 0, 0, 0, 0, time.UTC)
		if today.Month() == time.February && today.Day() == 29 && day.Month() != time.February {
			day = time.Date(year, time.February, 28, 0, 0, 0, 0, time.UTC)
		}
		if _, err := calendar.CreateEvent(ctx, calendar.CreateEventParams{
			Queries: h.queries, CreatedBy: h.memberID,
			Input: calendar.EventInput{
				Title: title, Start: day, End: day.AddDate(0, 0, 1),
				AllDay: true, Repeat: calendar.RepeatYearly,
				ReminderMinutes: &atMidnight, Kind: kind,
			},
		}); err != nil {
			t.Fatal(err)
		}
	}
	add("Ada's birthday", today.Year()-8, calendar.KindBirthday)
	add("Sam and Lee's anniversary", today.Year()-40, calendar.KindAnniversary)
	add("Robin's birthday", calendar.NoBirthYear, calendar.KindBirthday)

	var titles []string
	for _, n := range h.list(t, "member") {
		if n.Type == notifications.TypeCalendarReminder {
			titles = append(titles, n.EventTitle)
		}
	}
	want := []string{"Ada turns 8", "Robin's birthday", "Sam and Lee, 40 years"}
	slices.Sort(titles)
	if !slices.Equal(titles, want) {
		t.Errorf("reminder titles = %v, want %v", titles, want)
	}
}

// TestListNotifications_PrivateEventRemindsOnlyOwner checks that a private
// calendar event never appears in another account's notifications — including
// an admin with calendarRemindEveryone enabled (#4840).
func TestListNotifications_PrivateEventRemindsOnlyOwner(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	start := time.Now().Add(10 * time.Minute)
	reminder := 30
	truth := true
	if _, err := calendar.CreateEvent(ctx, calendar.CreateEventParams{
		Queries: h.queries, CreatedBy: h.memberID,
		Input: calendar.EventInput{
			Title: "Secret interview", Start: start, End: start.Add(time.Hour),
			ReminderMinutes: &reminder, Private: &truth,
		},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries: h.queries, UserID: h.adminID,
		Settings: usersettingsutil.Settings{CalendarRemindEveryone: true},
	}); err != nil {
		t.Fatal(err)
	}
	reminders := func(user string) []string {
		t.Helper()
		var titles []string
		for _, n := range h.list(t, user) {
			if n.Type == notifications.TypeCalendarReminder {
				titles = append(titles, n.EventTitle)
			}
		}
		return titles
	}
	if got := reminders("member"); len(got) != 1 || got[0] != "Secret interview" {
		t.Errorf("member reminders = %v, want Secret interview", got)
	}
	if got := reminders("admin"); len(got) != 0 {
		t.Errorf("admin reminders = %v, want none for member's private event", got)
	}
}

// offsite writes the off-site copy's settings rows as pkg/backup stores them.
func (h harness) offsite(t *testing.T, state string) {
	t.Helper()
	for key, value := range map[string]string{
		"offsiteTarget:cloud": `{"provider":"s3","endpoint":"https://s3.example.com","bucket":"family","schedule":"overnight","speed":"faster","timeZone":"UTC"}`,
		"offsiteState:cloud":  state,
	} {
		if err := h.queries.SetSetting(context.Background(), db.SetSettingParams{Key: key, Value: value}); err != nil {
			t.Fatal(err)
		}
	}
}

// An admin is told when the off-site copy needs someone or is out of date,
// with why and since when and never the bucket; a member is not, and the
// type can be turned off.
func TestListNotifications_OffsiteBackup(t *testing.T) {
	h := newHarness(t)
	h.backedUp(t, time.Now())
	stamp := func(at time.Time) string { return at.UTC().Format(time.RFC3339) }

	h.offsite(t, `{"lastSuccessAt":"`+stamp(time.Now().Add(-time.Hour))+`"}`)
	if got := h.list(t, "admin"); len(got) != 0 {
		t.Fatalf("with a fresh off-site copy = %+v, want none", got)
	}

	failedAt := time.Now().Add(-2 * time.Hour).Truncate(time.Second)
	h.offsite(t, `{"failures":1,"failure":"sign-in","lastFailureAt":"`+stamp(failedAt)+`"}`)
	got := h.list(t, "admin")
	if len(got) != 1 || got[0].Type != notifications.TypeOffsiteBackupFailed || got[0].Failure != "sign-in" ||
		got[0].CheckedAt == nil || !got[0].CheckedAt.Equal(failedAt) || got[0].Link != notifications.BackupLink {
		t.Fatalf("with refused keys = %+v, want one offsite_backup_failed", got)
	}
	if raw, _ := json.Marshal(got[0]); strings.Contains(string(raw), "family") || strings.Contains(string(raw), "s3.example.com") {
		t.Errorf("the notification names the bucket: %s", raw)
	}
	if got := h.list(t, "member"); len(got) != 0 {
		t.Errorf("a member got %+v, want none", got)
	}

	h.offsite(t, `{"failures":1,"failure":"unreachable","lastFailureAt":"`+stamp(failedAt)+`"}`)
	if got := h.list(t, "admin"); len(got) != 0 {
		t.Errorf("after one unreachable night = %+v, want none yet", got)
	}

	last := time.Now().Add(-15 * 24 * time.Hour).Truncate(time.Second)
	h.offsite(t, `{"lastSuccessAt":"`+stamp(last)+`"}`)
	got = h.list(t, "admin")
	if len(got) != 1 || got[0].Type != notifications.TypeOffsiteBackupStale || got[0].LastBackupAt == nil || !got[0].LastBackupAt.Equal(last) {
		t.Fatalf("with a 15-day-old off-site copy = %+v, want one offsite_backup_stale", got)
	}
	if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{
		Queries: h.queries, UserID: h.adminID,
		Settings: usersettingsutil.Settings{DisabledNotifications: []notifications.Type{notifications.TypeOffsiteBackupStale}},
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.list(t, "admin"); len(got) != 0 {
		t.Errorf("with the type turned off = %+v, want none", got)
	}
}

// TestListNotifications_RevokedAppsAreOmitted checks that an account without
// Feeds, Calendar, or Photos never receives notifications linking to apps it
// cannot open (#5469).
func TestListNotifications_RevokedAppsAreOmitted(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()

	// Seed a feed notification batch for member.
	feed, err := h.queries.CreateFeed(ctx, db.CreateFeedParams{
		UserID: h.memberID,
		Url:    "https://203.0.113.10/feed.xml",
		Title:  "Member Feed",
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.queries.CreateFeedNotificationBatch(ctx, db.CreateFeedNotificationBatchParams{
		UserID:     h.memberID,
		Mode:       "all",
		EntryCount: 2,
		FeedCount:  1,
		FeedID:     sql.NullInt64{Int64: feed.ID, Valid: true},
		FeedName:   "Member Feed",
		CreatedAt:  time.Now().UTC(),
	}); err != nil {
		t.Fatal(err)
	}

	// Seed a due calendar reminder for member.
	start := time.Now().Add(10 * time.Minute)
	reminder := 30
	if _, err := calendar.CreateEvent(ctx, calendar.CreateEventParams{
		Queries: h.queries, CreatedBy: h.memberID,
		Input: calendar.EventInput{
			Title: "Checkup", Start: start, End: start.Add(time.Hour), ReminderMinutes: &reminder,
		},
	}); err != nil {
		t.Fatal(err)
	}

	// Seed an unseen photo comment from admin on member's album.
	album, err := h.queries.CreateAlbum(ctx, db.CreateAlbumParams{
		Name:   "Trip",
		UserID: h.memberID,
	})
	if err != nil {
		t.Fatal(err)
	}
	item, err := h.queries.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{
		AlbumID:      album.ID,
		DeviceSerial: "DEV",
		RelPath:      "trip/a.jpg",
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.queries.CreatePhotoComment(ctx, db.CreatePhotoCommentParams{
		AlbumItemID: item.ID,
		UserID:      h.adminID,
		Body:        "Great shot",
	}); err != nil {
		t.Fatal(err)
	}

	typesOf := func(list []notifications.Notification) []notifications.Type {
		out := make([]notifications.Type, 0, len(list))
		for _, n := range list {
			out = append(out, n.Type)
		}
		slices.Sort(out)
		return out
	}

	// With default grants (all apps), member sees all three.
	got := typesOf(h.list(t, "member"))
	wantAll := []notifications.Type{
		notifications.TypeCalendarReminder,
		notifications.TypeFeedNewEntries,
		notifications.TypePhotoComments,
	}
	if !slices.Equal(got, wantAll) {
		t.Fatalf("with all apps granted = %v, want %v", got, wantAll)
	}

	// Revoking all apps removes all three notifications.
	if err := h.queries.DeleteUserAppGrants(ctx, h.memberID); err != nil {
		t.Fatal(err)
	}
	if got := h.list(t, "member"); len(got) != 0 {
		t.Fatalf("with no apps granted = %+v, want none", got)
	}

	// Re-granting only Photos returns only photo_comments.
	if err := h.queries.InsertUserAppGrant(ctx, db.InsertUserAppGrantParams{
		UserID: h.memberID,
		AppID:  "photos",
	}); err != nil {
		t.Fatal(err)
	}
	got = typesOf(h.list(t, "member"))
	if !slices.Equal(got, []notifications.Type{notifications.TypePhotoComments}) {
		t.Fatalf("with only photos granted = %v, want [photo_comments]", got)
	}
}

// TestListNotifications_BackupKeyUnconfirmed checks that admins receive
// backup_key_unconfirmed once a backup exists until confirmed, members do not,
// and disabling it suppresses it (#6086).
func TestListNotifications_BackupKeyUnconfirmed(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()

	// Before any backup, only backup_due appears — not backup_key_unconfirmed.
	got := h.list(t, "admin")
	if len(got) != 1 || got[0].Type != notifications.TypeBackupDue {
		t.Fatalf("before backup = %+v, want only backup_due", got)
	}

	// After first backup completes without confirming the Backup Key.
	h.backedUpUnconfirmed(t, time.Now())
	got = h.list(t, "admin")
	if len(got) != 1 || got[0].Type != notifications.TypeBackupKeyUnconfirmed || got[0].Link != notifications.BackupLink {
		t.Fatalf("after unconfirmed backup = %+v, want backup_key_unconfirmed", got)
	}
	if memberGot := h.list(t, "member"); len(memberGot) != 0 {
		t.Fatalf("member notifications = %+v, want none", memberGot)
	}

	// Turning it off in user settings suppresses it.
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries: h.queries, UserID: h.adminID,
		Settings: usersettingsutil.Settings{DisabledNotifications: []notifications.Type{notifications.TypeBackupKeyUnconfirmed}},
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.list(t, "admin"); len(got) != 0 {
		t.Fatalf("with backup_key_unconfirmed disabled = %+v, want none", got)
	}

	// Re-enable and confirm the Backup Key: notification goes away.
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries: h.queries, UserID: h.adminID,
		Settings: usersettingsutil.Settings{},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := backup.ConfirmBackupKey(ctx, h.queries, ""); err != nil {
		t.Fatal(err)
	}
	if got := h.list(t, "admin"); len(got) != 0 {
		t.Fatalf("after confirming Backup Key = %+v, want none", got)
	}
}
