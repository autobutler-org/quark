package notifications_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/notifications"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// backedUp gives the drive serial the snapshot-backup role and one complete
// run, completed at, scans it into the drive's run cache as an attached
// drive's scan does, confirms the Backup Key, and returns the drive.
func backedUp(t *testing.T, queries db.Querier, serial string, at time.Time) vfs.VFS {
	t.Helper()
	drive := backedUpUnconfirmed(t, queries, serial, at)
	if _, err := backup.ConfirmBackupKey(context.Background(), queries, ""); err != nil {
		t.Fatal(err)
	}
	return drive
}

func backedUpUnconfirmed(t *testing.T, queries db.Querier, serial string, at time.Time) vfs.VFS {
	t.Helper()
	ctx := context.Background()
	fake := backup.NewFakeResticRunner()
	t.Cleanup(backup.SetResticRunner(fake))
	if err := queries.UpsertDeviceRole(ctx, db.UpsertDeviceRoleParams{DeviceSerial: serial, Role: "snapshot-backup"}); err != nil {
		t.Fatal(err)
	}
	drive := vfstest.NewMemVFS(vfs.FilesNamespace(serial))
	if _, err := fake.SeedRun(ctx, drive, backup.SeedRunParams{
		Folder:      "2026-10-01 09.00",
		CompletedAt: at,
		Drives:      []backup.ManifestDrive{{Folder: "Built-in storage", Name: "Pi"}},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := backup.RefreshRunCache(ctx, queries, serial, drive); err != nil {
		t.Fatal(err)
	}
	return drive
}

func list(t *testing.T, queries db.Querier, now time.Time) []notifications.Notification {
	t.Helper()
	result, err := notifications.List(context.Background(), notifications.ListParams{Queries: queries, IsAdmin: true, Now: now})
	if err != nil {
		t.Fatal(err)
	}
	return result.Notifications
}

// Deleting a drive's last run brings the reminder back: the runs are the
// record, and no run is no backup.
func TestList_DueAgainAfterTheLastRunIsDeleted(t *testing.T) {
	ctx := context.Background()
	now := time.Now()
	queries := dbtest.NewDB(t).Queries
	drive := backedUp(t, queries, "BK", now.Add(-time.Hour))
	if got := list(t, queries, now); len(got) != 0 {
		t.Fatalf("notifications with a fresh run = %+v, want none", got)
	}
	reg := vfs.NewRegistry()
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("BK")}, drive); err != nil {
		t.Fatal(err)
	}
	if _, err := backup.DeleteRun(backup.DeleteRunParams{Ctx: ctx, Queries: queries, Registry: reg, DeviceSerial: "BK", Run: "2026-10-01 09.00"}); err != nil {
		t.Fatal(err)
	}
	if got := list(t, queries, now); len(got) != 1 || got[0].Type != notifications.TypeBackupDue {
		t.Fatalf("notifications after the last run was deleted = %+v, want backup_due", got)
	}
}

// The last backup is the newest run on any backup drive, attached or not: a
// drive's run cache answers while it is away. A drive that has lost the
// backup role no longer counts.
func TestList_NewestRunAcrossDrives(t *testing.T) {
	now := time.Now()
	queries := dbtest.NewDB(t).Queries
	older := now.Add(-3 * notifications.BackupStaleAfter)
	newer := now.Add(-2 * notifications.BackupStaleAfter)
	backedUp(t, queries, "", older)
	backedUp(t, queries, "AWAY", newer)
	got := list(t, queries, now)
	if len(got) != 1 || got[0].Type != notifications.TypeBackupStale || got[0].LastBackupAt == nil || !got[0].LastBackupAt.Equal(newer) {
		t.Fatalf("notifications = %+v, want backup_stale at the away drive's run, %v", got, newer)
	}

	backedUp(t, queries, "FRESH", now.Add(-time.Hour))
	if got := list(t, queries, now); len(got) != 0 {
		t.Fatalf("notifications with a fresh run on another drive = %+v, want none", got)
	}
	if err := queries.UpsertDeviceRole(context.Background(), db.UpsertDeviceRoleParams{DeviceSerial: "FRESH", Role: "default-storage"}); err != nil {
		t.Fatal(err)
	}
	if got := list(t, queries, now); len(got) != 1 || got[0].Type != notifications.TypeBackupStale {
		t.Fatalf("notifications once the fresh drive is no backup drive = %+v, want backup_stale", got)
	}
}

func TestList_BackupNotifications(t *testing.T) {
	now := time.Date(2026, 10, 9, 12, 0, 0, 0, time.UTC)
	never := time.Time{}
	fresh := now.Add(-notifications.BackupStaleAfter + time.Second)
	atThreshold := now.Add(-notifications.BackupStaleAfter)
	stale := now.Add(-2 * notifications.BackupStaleAfter)

	tests := []struct {
		name       string
		isAdmin    bool
		lastBackup time.Time
		disabled   []notifications.Type
		want       notifications.Type // empty means no notification
	}{
		{name: "non-admin never backed up", lastBackup: never},
		{name: "non-admin with a stale backup", lastBackup: stale},
		{name: "never backed up", isAdmin: true, lastBackup: never, want: notifications.TypeBackupDue},
		{name: "fresh backup", isAdmin: true, lastBackup: fresh},
		{name: "exactly at the threshold", isAdmin: true, lastBackup: atThreshold, want: notifications.TypeBackupStale},
		{name: "stale backup", isAdmin: true, lastBackup: stale, want: notifications.TypeBackupStale},
		{
			name: "due turned off", isAdmin: true, lastBackup: never,
			disabled: []notifications.Type{notifications.TypeBackupDue},
		},
		{
			name: "stale turned off", isAdmin: true, lastBackup: stale,
			disabled: []notifications.Type{notifications.TypeBackupStale},
		},
		{
			name: "due turned off does not hide stale", isAdmin: true, lastBackup: stale,
			disabled: []notifications.Type{notifications.TypeBackupDue},
			want:     notifications.TypeBackupStale,
		},
		{
			name: "stale turned off does not hide due", isAdmin: true, lastBackup: never,
			disabled: []notifications.Type{notifications.TypeBackupStale},
			want:     notifications.TypeBackupDue,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			ctx := context.Background()
			queries := dbtest.NewDB(t).Queries
			if !tt.lastBackup.IsZero() {
				backedUp(t, queries, "BK", tt.lastBackup)
			}
			result, err := notifications.List(ctx, notifications.ListParams{
				Queries: queries, IsAdmin: tt.isAdmin, Disabled: tt.disabled, Now: now,
			})
			if err != nil {
				t.Fatal(err)
			}
			got := result.Notifications
			if got == nil {
				t.Fatal("Notifications is nil; it must encode as []")
			}
			if tt.want == "" {
				if len(got) != 0 {
					t.Fatalf("Notifications = %+v, want none", got)
				}
				return
			}
			if len(got) != 1 || got[0].Type != tt.want || got[0].Link != notifications.BackupLink {
				t.Fatalf("Notifications = %+v, want one %s linking to %s", got, tt.want, notifications.BackupLink)
			}
			if tt.want == notifications.TypeBackupStale {
				if got[0].LastBackupAt == nil || !got[0].LastBackupAt.Equal(tt.lastBackup) {
					t.Errorf("LastBackupAt = %v, want %v", got[0].LastBackupAt, tt.lastBackup)
				}
			} else if got[0].LastBackupAt != nil {
				t.Errorf("LastBackupAt = %v on %s, want none", got[0].LastBackupAt, tt.want)
			}
		})
	}
}

func TestList_NoNotificationsEncodesAsEmptyArray(t *testing.T) {
	result, err := notifications.List(context.Background(), notifications.ListParams{Queries: dbtest.NewDB(t).Queries, Now: time.Now()})
	if err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(result)
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != `{"notifications":[]}` {
		t.Errorf("encoded = %s, want an empty array", data)
	}
}

func TestType_Valid(t *testing.T) {
	for _, typ := range notifications.Types() {
		if !typ.Valid() {
			t.Errorf("%q is listed by Types but not Valid", typ)
		}
	}
	for _, typ := range []notifications.Type{"", "backup_complete", "BACKUP_DUE"} {
		if typ.Valid() {
			t.Errorf("%q is Valid, want not", typ)
		}
	}
}

// A camera card plugged in is one notification per card for an admin, with
// what it holds, and none once the type is turned off or for anyone else.
func TestList_CameraCards(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	now := time.Now()
	backedUp(t, queries, "BK", now)
	cards := []camera.Offer{{DeviceSerial: "CARD", Photos: 214, Videos: 6}}
	listWith := func(params notifications.ListParams) []notifications.Notification {
		t.Helper()
		params.Queries, params.Now, params.CameraCards = queries, now, cards
		result, err := notifications.List(context.Background(), params)
		if err != nil {
			t.Fatal(err)
		}
		return result.Notifications
	}

	got := listWith(notifications.ListParams{IsAdmin: true})
	want := notifications.Notification{
		Type: notifications.TypeCameraCard, Link: notifications.BackupLink, DeviceSerial: "CARD", Photos: 214, Videos: 6,
	}
	if len(got) != 1 || got[0].Type != want.Type || got[0].DeviceSerial != "CARD" || got[0].Photos != 214 ||
		got[0].Videos != 6 || got[0].Link != want.Link {
		t.Errorf("notifications = %+v, want %+v", got, want)
	}
	if got := listWith(notifications.ListParams{IsAdmin: true, Disabled: []notifications.Type{notifications.TypeCameraCard}}); len(got) != 0 {
		t.Errorf("with camera_card off = %+v, want none", got)
	}
	if got := listWith(notifications.ListParams{}); len(got) != 0 {
		t.Errorf("a member got %+v, want none", got)
	}
}

func TestList_FeedNotifications_BatchingMuteAndQuietHours(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	queries := database.Queries
	hash, err := authutil.HashKey(dbtest.AuthKey("pw"))
	if err != nil {
		t.Fatal(err)
	}
	member, err := queries.CreateUser(ctx, db.CreateUserParams{
		Username: "member", AuthKeyHash: hash, RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	admin, err := queries.CreateUser(ctx, db.CreateUserParams{
		Username: "admin", AuthKeyHash: hash, RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	f1, err := queries.CreateFeed(ctx, db.CreateFeedParams{
		UserID: member.ID, Url: "https://203.0.113.5/secret?tok=1", Title: "Tech Blog",
	})
	if err != nil {
		t.Fatal(err)
	}
	f2, err := queries.CreateFeed(ctx, db.CreateFeedParams{
		UserID: member.ID, Url: "https://203.0.113.6/secret?tok=2", Title: "News Daily",
	})
	if err != nil {
		t.Fatal(err)
	}

	now := time.Date(2026, 7, 1, 23, 0, 0, 0, time.UTC)
	if _, err := queries.CreateFeedNotificationBatch(ctx, db.CreateFeedNotificationBatchParams{
		UserID:     member.ID,
		Mode:       "all",
		EntryCount: 3,
		FeedCount:  1,
		FeedID:     sql.NullInt64{Int64: f1.ID, Valid: true},
		FeedName:   "Tech Blog",
		CreatedAt:  now,
	}); err != nil {
		t.Fatal(err)
	}

	// Single-feed non-admin notification links to /feeds?feedId=<id> and excludes admin backup alerts.
	got, err := notifications.List(ctx, notifications.ListParams{
		Queries: queries,
		UserID:  member.ID,
		IsAdmin: false,
		Now:     now,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Notifications) != 1 {
		t.Fatalf("single-feed member notifications = %+v, want 1", got.Notifications)
	}
	n := got.Notifications[0]
	wantLink := fmt.Sprintf("/feeds?feedId=%d", f1.ID)
	if n.Type != notifications.TypeFeedNewEntries || n.Link != wantLink || n.EntryCount != 3 ||
		n.FeedCount != 1 || n.FeedID != f1.ID || n.FeedName != "Tech Blog" || n.Digest {
		t.Fatalf("single-feed notification = %+v, want link %s", n, wantLink)
	}

	// Admin has no feed batches, gets backup_due without seeing member's feed notifications.
	adminGot, err := notifications.List(ctx, notifications.ListParams{
		Queries: queries,
		UserID:  admin.ID,
		IsAdmin: true,
		Now:     now,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(adminGot.Notifications) != 1 || adminGot.Notifications[0].Type != notifications.TypeBackupDue {
		t.Fatalf("admin notifications = %+v, want only backup_due", adminGot.Notifications)
	}

	// A second 'all' batch for another feed + a 'digest' batch summarizes into 1 'all' (multi-feed /feeds) + 1 'digest'.
	if _, err := queries.CreateFeedNotificationBatch(ctx, db.CreateFeedNotificationBatchParams{
		UserID:     member.ID,
		Mode:       "all",
		EntryCount: 4,
		FeedCount:  1,
		FeedID:     sql.NullInt64{Int64: f2.ID, Valid: true},
		FeedName:   "News Daily",
		CreatedAt:  now.Add(time.Minute),
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := queries.CreateFeedNotificationBatch(ctx, db.CreateFeedNotificationBatchParams{
		UserID:     member.ID,
		Mode:       "digest",
		EntryCount: 5,
		FeedCount:  2,
		CreatedAt:  now.Add(2 * time.Minute),
	}); err != nil {
		t.Fatal(err)
	}

	got, err = notifications.List(ctx, notifications.ListParams{
		Queries: queries,
		UserID:  member.ID,
		IsAdmin: false,
		Now:     now,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Notifications) != 2 {
		t.Fatalf("combined notifications = %+v, want 2 (1 all, 1 digest)", got.Notifications)
	}
	allN, digestN := got.Notifications[0], got.Notifications[1]
	if allN.Digest || allN.EntryCount != 7 || allN.FeedCount != 2 || allN.Link != "/feeds" || allN.FeedID != 0 || allN.FeedName != "" {
		t.Fatalf("multi-feed all notification = %+v", allN)
	}
	if !digestN.Digest || digestN.EntryCount != 5 || digestN.FeedCount != 2 || digestN.Link != "/feeds" {
		t.Fatalf("digest notification = %+v", digestN)
	}

	// Serialized JSON never leaks URLs or secrets.
	encoded, err := json.Marshal(got)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(encoded), "203.0.113") || strings.Contains(string(encoded), "tok=") {
		t.Fatalf("notification JSON leaked feed URL: %s", encoded)
	}

	// Global mute suppresses feed_new_entries.
	muted, err := notifications.List(ctx, notifications.ListParams{
		Queries:  queries,
		UserID:   member.ID,
		Disabled: []notifications.Type{notifications.TypeFeedNewEntries},
		Now:      now,
	})
	if err != nil || len(muted.Notifications) != 0 {
		t.Fatalf("muted notifications = %+v, %v; want empty", muted.Notifications, err)
	}

	// Overnight quiet hours (22:00 - 07:00 UTC) suppresses at 23:00 UTC and delivers at 10:00 UTC.
	qh := &usersettingsutil.QuietHours{Enabled: true, StartMinute: 22 * 60, EndMinute: 7 * 60}
	quiet, err := notifications.List(ctx, notifications.ListParams{
		Queries:    queries,
		UserID:     member.ID,
		QuietHours: qh,
		Now:        now,
	})
	if err != nil || len(quiet.Notifications) != 0 {
		t.Fatalf("quiet hours notifications = %+v, %v; want empty", quiet.Notifications, err)
	}
	awake, err := notifications.List(ctx, notifications.ListParams{
		Queries:    queries,
		UserID:     member.ID,
		QuietHours: qh,
		Now:        time.Date(2026, 7, 2, 10, 0, 0, 0, time.UTC),
	})
	if err != nil || len(awake.Notifications) != 2 {
		t.Fatalf("after quiet hours = %+v, %v; want 2", awake.Notifications, err)
	}
}

// A due calendar reminder is a notification for the account that added the
// event, carrying what the app writes the line from and a link to its day;
// turning the type off removes it and the refresh time with it.
func TestList_CalendarReminders(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	queries := database.Queries
	ada := testkit.CreateUser(t, database, "ada").ID
	sam := testkit.CreateUser(t, database, "sam").ID
	now := time.Date(2026, 3, 8, 12, 0, 0, 0, time.UTC)
	reminder := func(m int) *int { return &m }
	add := func(input calendar.EventInput) {
		t.Helper()
		if _, err := calendar.CreateEvent(ctx, calendar.CreateEventParams{Queries: queries, Input: input, CreatedBy: ada}); err != nil {
			t.Fatal(err)
		}
	}
	add(calendar.EventInput{
		Title: "Dentist", Start: now.Add(15 * time.Minute), End: now.Add(time.Hour), ReminderMinutes: reminder(30),
	})
	add(calendar.EventInput{
		Title: "Ada's recital", Start: time.Date(2026, 3, 8, 0, 0, 0, 0, time.UTC), End: time.Date(2026, 3, 9, 0, 0, 0, 0, time.UTC),
		AllDay: true, TimeZone: "America/New_York", ReminderMinutes: reminder(900),
	})
	listFor := func(user int64, disabled ...notifications.Type) notifications.ListResult {
		t.Helper()
		result, err := notifications.List(ctx, notifications.ListParams{Queries: queries, UserID: user, Now: now, Disabled: disabled})
		if err != nil {
			t.Fatal(err)
		}
		return result
	}

	got := listFor(ada)
	if len(got.Notifications) != 2 {
		t.Fatalf("notifications = %+v, want the recital's and the dentist's", got.Notifications)
	}
	recital, dentist := got.Notifications[0], got.Notifications[1]
	if recital.Type != notifications.TypeCalendarReminder || recital.EventTitle != "Ada's recital" || !recital.AllDay ||
		recital.EventID == 0 || recital.Link != "/calendar?date=2026-03-08" ||
		!recital.StartsAt.Equal(time.Date(2026, 3, 8, 0, 0, 0, 0, time.UTC)) {
		t.Errorf("recital = %+v", recital)
	}
	if dentist.EventTitle != "Dentist" || dentist.AllDay || !dentist.StartsAt.Equal(now.Add(15*time.Minute)) ||
		dentist.Link != "/calendar?date=2026-03-08" {
		t.Errorf("dentist = %+v", dentist)
	}
	if got.RefreshAt == nil || !got.RefreshAt.Equal(now.Add(15*time.Minute)) {
		t.Errorf("RefreshAt = %v, want when the dentist starts", got.RefreshAt)
	}
	data, err := json.Marshal(dentist)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(data), `"eventTitle":"Dentist"`) || !strings.Contains(string(data), `"startsAt":"2026-03-08T12:15:00Z"`) {
		t.Errorf("encoded = %s", data)
	}

	if got := listFor(sam); len(got.Notifications) != 0 {
		t.Errorf("Sam got %+v, want none of Ada's", got.Notifications)
	}
	if got := listFor(ada, notifications.TypeCalendarReminder); len(got.Notifications) != 0 || got.RefreshAt != nil {
		t.Errorf("with calendar_reminder off = %+v, want none and no refresh time", got)
	}
}

// oneAdmin lists only the one_admin notifications an account gets at now.
func oneAdmin(t *testing.T, params notifications.ListParams) []notifications.Notification {
	t.Helper()
	result, err := notifications.List(context.Background(), params)
	if err != nil {
		t.Fatal(err)
	}
	var out []notifications.Notification
	for _, n := range result.Notifications {
		if n.Type == notifications.TypeOneAdmin {
			out = append(out, n)
		}
	}
	return out
}

// An admin is asked to name a second adult while they are this Quark's only
// active admin and another account has been active for OneAdminAfter (#5223).
func TestList_OneAdmin(t *testing.T) {
	// other is an account besides the sole admin: its status, and whether it
	// is an admin too.
	type other struct {
		status string
		admin  bool
	}
	settled := time.Now().Add(notifications.OneAdminAfter + time.Hour)
	tests := []struct {
		name     string
		others   []other
		now      time.Time
		disabled []notifications.Type
		want     bool
	}{
		{name: "a settled member", others: []other{{status: "active"}}, now: settled, want: true},
		{name: "a member under seven days old", others: []other{{status: "active"}}, now: time.Now()},
		{name: "a single account", now: settled},
		{name: "two active admins", others: []other{{status: "active", admin: true}}, now: settled},
		{name: "only a pending request", others: []other{{status: "pending"}}, now: settled},
		{name: "only a disabled account", others: []other{{status: "disabled"}}, now: settled},
		{name: "a disabled second admin", others: []other{{status: "disabled", admin: true}, {status: "active"}}, now: settled, want: true},
		{name: "turned off", others: []other{{status: "active"}}, now: settled, disabled: []notifications.Type{notifications.TypeOneAdmin}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			ctx := context.Background()
			database := dbtest.NewDB(t)
			queries := database.Queries
			admin := testkit.CreateUser(t, database, "admin")
			if _, err := queries.PromoteToAdmin(ctx, admin.Username); err != nil {
				t.Fatal(err)
			}
			for i, other := range tt.others {
				user := testkit.CreateUser(t, database, fmt.Sprintf("other%d", i))
				if other.admin {
					if _, err := queries.PromoteToAdmin(ctx, user.Username); err != nil {
						t.Fatal(err)
					}
				}
				if other.status != "active" {
					if _, err := queries.SetUserStatus(ctx, db.SetUserStatusParams{Username: user.Username, FromStatus: "active", ToStatus: other.status}); err != nil {
						t.Fatal(err)
					}
				}
			}
			got := oneAdmin(t, notifications.ListParams{
				Queries: queries, UserID: admin.ID, IsAdmin: true, Disabled: tt.disabled, Now: tt.now,
			})
			if !tt.want {
				if len(got) != 0 {
					t.Fatalf("notifications = %+v, want no one_admin", got)
				}
				return
			}
			if len(got) != 1 || got[0].Link != notifications.PeopleLink {
				t.Fatalf("notifications = %+v, want one one_admin linking to %s", got, notifications.PeopleLink)
			}
		})
	}
}

// The member the admin should promote is never asked, and losing the second
// admin, to a demotion or a disabled account, brings the reminder back.
func TestList_OneAdminReturnsWithoutASecondAdmin(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	queries := database.Queries
	admin := testkit.CreateUser(t, database, "admin")
	member := testkit.CreateUser(t, database, "member")
	if _, err := queries.PromoteToAdmin(ctx, admin.Username); err != nil {
		t.Fatal(err)
	}
	now := time.Now().Add(notifications.OneAdminAfter + time.Hour)
	asAdmin := notifications.ListParams{Queries: queries, UserID: admin.ID, IsAdmin: true, Now: now}
	if got := oneAdmin(t, asAdmin); len(got) != 1 {
		t.Fatalf("admin's one_admin = %+v, want one", got)
	}
	if got := oneAdmin(t, notifications.ListParams{Queries: queries, UserID: member.ID, Now: now}); len(got) != 0 {
		t.Fatalf("member's one_admin = %+v, want none", got)
	}

	if _, err := queries.PromoteToAdmin(ctx, member.Username); err != nil {
		t.Fatal(err)
	}
	if got := oneAdmin(t, asAdmin); len(got) != 0 {
		t.Fatalf("one_admin with a second admin = %+v, want none", got)
	}
	if _, err := queries.DemoteFromAdmin(ctx, member.Username); err != nil {
		t.Fatal(err)
	}
	if got := oneAdmin(t, asAdmin); len(got) != 1 {
		t.Fatalf("one_admin after the second admin was demoted = %+v, want one", got)
	}

	// A disabled second admin leaves no other active account, so a third,
	// settled member is what brings it back.
	testkit.CreateUser(t, database, "third")
	if _, err := queries.PromoteToAdmin(ctx, member.Username); err != nil {
		t.Fatal(err)
	}
	if got := oneAdmin(t, asAdmin); len(got) != 0 {
		t.Fatalf("one_admin with a second admin = %+v, want none", got)
	}
	if _, err := queries.SetUserStatus(ctx, db.SetUserStatusParams{Username: member.Username, FromStatus: "active", ToStatus: "disabled"}); err != nil {
		t.Fatal(err)
	}
	if got := oneAdmin(t, asAdmin); len(got) != 1 {
		t.Fatalf("one_admin after the second admin was disabled = %+v, want one", got)
	}
}

func TestList_BackupKeyUnconfirmed(t *testing.T) {
	ctx := context.Background()
	now := time.Now()
	queries := dbtest.NewDB(t).Queries
	dataDir := t.TempDir()

	backedUpUnconfirmed(t, queries, "BK", now.Add(-time.Hour))

	res, err := notifications.List(ctx, notifications.ListParams{
		Queries: queries, IsAdmin: true, Now: now, DataDir: dataDir,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Notifications) != 1 || res.Notifications[0].Type != notifications.TypeBackupKeyUnconfirmed || res.Notifications[0].Link != notifications.BackupLink {
		t.Fatalf("notifications = %+v, want backup_key_unconfirmed", res.Notifications)
	}

	if _, err := backup.ConfirmBackupKey(ctx, queries, dataDir); err != nil {
		t.Fatal(err)
	}
	res, err = notifications.List(ctx, notifications.ListParams{
		Queries: queries, IsAdmin: true, Now: now, DataDir: dataDir,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Notifications) != 0 {
		t.Fatalf("notifications after confirm = %+v, want none", res.Notifications)
	}
}
