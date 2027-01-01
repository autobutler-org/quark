package notifications

import (
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"slices"
	"time"
)

// Deps holds the dependencies required by the notifications router.
type Deps struct {
	Database *db.DatabaseSqlc
	// JobQueue holds the camera imports, which say whether a card was
	// imported already. Nil reads as none.
	JobQueue *jobutil.Queue
	// VFSRegistry finds the camera cards plugged in. Nil finds none.
	VFSRegistry vfs.Registry
	// DataDir overrides where the Backup Key lives on disk.
	DataDir string
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /notifications": {
		Summary:     "List your notifications",
		Description: "Returns the caller's current notifications. Backup and camera notifications are derived on each request for admins only: an admin gets backup_due while no snapshot-backup drive holds a complete backup run, backup_stale (with lastBackupAt) once the newest run is 30 days old, backup_key_unconfirmed while a backup drive holds a complete run and no admin has confirmed writing down the Backup Key (#6086), one camera_card per plugged-in USB drive with new DCIM photos or videos (#4186), and one backup_check_failed per backup drive whose last check found damaged data (#4447). An admin also gets offsite_backup_failed (with failure, one of sign-in, bucket, full, unreachable, key or other, and checkedAt as when it failed) once the copy to the off-site bucket has failed twice in a row or once in a way trying again cannot fix, or offsite_backup_stale (with lastBackupAt) once the newest whole off-site copy is 14 days old, 35 on a weekly schedule (#4448); a copy that succeeds clears either. An admin also gets one_admin, linking to Settings > People, while this Quark has exactly one active admin and at least one other active account created 7 or more days ago (#5223); a second active admin clears it. Any account holding the Feeds app with opted-in feeds also receives batched feed_new_entries notifications (at most one immediate and one digest summary carrying entryCount, feedCount, optional feedId/feedName, and digest, never article titles or feed URLs) unless disabled or suppressed during notificationQuietHours (#3717). Any account holding the Calendar app also gets one calendar_reminder per calendar reminder due now, for the events it is reminded of (#4857): those it is for (the household's, those naming it, and those naming nobody that it added), those naming nobody that nobody added, and with its calendarRemindEveryone setting every non-private event (private events remind only their owner, admins included, #4840); followed calendars listed in its hiddenCalendars setting are left out (#4843): from the reminder's time until a timed occurrence starts or an all-day one's last date ends. It carries eventId, eventTitle, startsAt (an all-day occurrence's is midnight UTC on its first date) and allDay, and its link opens the calendar on the occurrence's date. refreshAt, set while calendar reminders are on, is when the list next changes with no event published: refetch then. Any account holding the Photos app also gets one photo_comments per album it owns or is a member of in which other people wrote comments it has not looked at (#4182), carrying albumId, albumName and commentCount and never comment text or authors; its link opens that album, PUT /albums/{id}/items/{itemId}/comments/seen clears a photo's comments from the count, and notificationQuietHours hold it back as they do feed_new_entries. Any signed-in account also gets account_activity, linking to Settings > Account, while audit events done to it wait unread (#5448): an admin changed its role, turned it off or on, changed its sharing or removed its link, or its password or recovery key changed; it carries activityCount and the newest event's activityAction and activityActor, never a path or a reason, and PUT /account/activity/seen clears it. An admin also gets household_activity, linking to Settings > People, while another admin made or unmade an admin, or turned off or deleted an account other than the caller's; it adds activityTarget, and PUT /admin/activity/seen clears it. A type listed in the caller's disabledNotifications setting (PUT /settings/me) is left out. link is the app route to open. Refetch on backup_completed, backup_deleted, backup_checked, backup_key_confirmed, job_completed, devices_changed, feed_synced, feed_state_changed, calendar_changed, photo_comments_changed and albums_changed, after changing your own settings, and when the app comes back to the foreground.",
		Tags:        []string{"notifications"},
		Response:    ListResult{},
		Errors:      []int{401, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/notifications", r.listNotifications),
	}, routeOps)
}

func (r *router) listNotifications(c *gin.Context) *serverutil.Response {
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	queries := r.deps.Database.Queries
	settings, err := usersettingsutil.Load(c.Request.Context(), usersettingsutil.LoadParams{Queries: queries, UserID: principal.UserID})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	var cards []camera.Offer
	if principal.IsAdmin {
		cards, err = camera.Offers(c.Request.Context(), r.deps.VFSRegistry, r.deps.JobQueue)
		if err != nil {
			return serverutil.InternalServerError(err)
		}
	}
	// An account without an app cannot open what its notifications link to (#5325, #5469).
	disabled := slices.Clone(settings.Settings.DisabledNotifications)
	grantedApps, err := authutil.ListUserApps(c.Request.Context(), queries, principal.UserID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	for _, gate := range []struct {
		app string
		typ Type
	}{
		{authutil.AppFeeds, TypeFeedNewEntries},
		{authutil.AppCalendar, TypeCalendarReminder},
		{authutil.AppPhotos, TypePhotoComments},
	} {
		if !slices.Contains(grantedApps, gate.app) {
			disabled = append(disabled, gate.typ)
		}
	}
	dataDir := r.deps.DataDir
	if dataDir == "" {
		dataDir = storageutil.GetDataDir()
	}
	result, err := List(c.Request.Context(), ListParams{
		Queries:         queries,
		UserID:          principal.UserID,
		IsAdmin:         principal.IsAdmin,
		Disabled:        disabled,
		QuietHours:      settings.Settings.NotificationQuietHours,
		HiddenCalendars: settings.Settings.HiddenCalendars,
		RemindEveryone:  settings.Settings.CalendarRemindEveryone,
		Now:             time.Now(),
		CameraCards:     cards,
		DataDir:         dataDir,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}
