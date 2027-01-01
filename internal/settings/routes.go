package settings

// cspell:ignore webdavs

import (
	"context"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// NetworkDriveAdvertiser publishes or withdraws local _webdavs._tcp mDNS
// discovery when an admin turns the network drive on or off (#5501).
type NetworkDriveAdvertiser interface {
	SetEnabled(ctx context.Context, enabled bool) error
}

// Deps holds the dependencies required by the settings routers.
type Deps struct {
	CNAMEResolver          CNAMEResolver
	Database               *db.DatabaseSqlc
	EventBus               *eventbus.Bus
	NetworkDriveAdvertiser NetworkDriveAdvertiser
	PairDeviceRateLimiter  *ratelimitutil.Limiter
	Remote                 *Manager
	Settings               *settingsutil.Store
	MultiInstance          bool
	// SummaryHealth reads the cached host health snapshot for GET /settings/summary.
	SummaryHealth func(ctx context.Context) *SummaryHealth
	// SummaryProtection computes the overall backup protection level for admins.
	SummaryProtection func(ctx context.Context) (string, error)
	// SummaryUpdates reads the automatic-update state for admins.
	SummaryUpdates func(ctx context.Context) *SummaryUpdates
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// NewAdminRouter returns the routes that change appliance-wide settings and
// turn remote access on and off. Mount it behind middleware.RequireAdmin: they
// affect every account on the Quark and expose it to the network.
func NewAdminRouter(deps Deps) serverutil.Router {
	return &adminRouter{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"PUT /settings/access-requests": {
		Summary:         "Turn account requests on or off",
		Description:     "Sets whether people can request an account from the sign-in page. Requests are on until an admin turns them off. Admin-only.",
		Tags:            []string{"settings"},
		Request:         accessRequestsSetting{},
		RequestRequired: true,
		RequestDesc:     "Whether account requests are on",
		Response:        accessRequestsSetting{},
		Errors:          []int{400, 401, 403, 500},
	},
	"PUT /settings/shared-screens": {
		Summary:         "Let several people share one screen",
		Description:     "Sets whether several people may sign in one screen, such as a photo frame, each from their own phone (#3438). Off until an admin turns it on: a screen then holds one person, and a phone that signs it in signs out whoever was on it before. On, the screen keeps everyone who signed it in, offers a picker of their names, and anyone in front of it can show any of their albums. Turning it off takes effect the next time a screen loads or someone signs one in, when it keeps only the person showing. GET /settings/public reports it as sharedScreens, and a change publishes public_settings_changed. Admin-only.",
		Tags:            []string{"settings"},
		Request:         sharedScreensSetting{},
		RequestRequired: true,
		RequestDesc:     "Whether several people may share one screen",
		Response:        sharedScreensSetting{},
		Errors:          []int{400, 401, 403, 500},
	},
	"PUT /settings/network-drive": {
		Summary:         "Turn the network drive on or off",
		Description:     "Sets whether people may open their files as a network drive over WebDAV at /dav/ (#5438). Off until an admin turns it on, and /dav/ answers 404 while it is off. On, each person signs in to the mount with their username and a device password of scope dav:read or dav:read-write from POST /auth/device-passwords, never their account password. Turning it off takes effect on the next request and leaves the device passwords in place. GET /webdav/info reports it as enabled. Admin-only.",
		Tags:            []string{"settings"},
		Request:         networkDriveSetting{},
		RequestRequired: true,
		RequestDesc:     "Whether the network drive is on",
		Response:        networkDriveSetting{},
		Errors:          []int{400, 401, 403, 500},
	},
	"DELETE /settings/custom-domain": {
		Summary:     "Clear custom domain for remote access",
		Description: "Clears the configured tailnet-only custom subdomain and returns the updated custom domain status. Admin-only.",
		Tags:        []string{"settings"},
		Response:    CustomDomainResponse{},
		Errors:      []int{401, 403, 500},
	},
	"GET /settings/custom-domain": {
		Summary:     "Get custom domain status and verify DNS CNAME",
		Description: "Returns the configured custom subdomain for Tailscale remote access, the Quark's MagicDNS CNAME target when connected, exact CNAME record instructions, and live on-demand DNS CNAME verification status. Admin-only.",
		Tags:        []string{"settings"},
		Response:    CustomDomainResponse{},
		Errors:      []int{401, 403, 500},
	},
	"PUT /settings/custom-domain": {
		Summary:         "Set custom domain for remote access",
		Description:     "Validates and saves a custom subdomain (such as home.example.com) for tailnet-only CNAME remote access, then checks live DNS CNAME propagation and returns the exact CNAME record instructions. Rejects bare apex domains, single-label hostnames, IP addresses, localhost, .local, .ts.net, schemes, ports, paths, and invalid DNS labels. Admin-only.",
		Tags:            []string{"settings"},
		Request:         customDomainSetting{},
		RequestRequired: true,
		RequestDesc:     "The custom subdomain hostname",
		Response:        CustomDomainResponse{},
		Errors:          []int{400, 401, 403, 500},
	},
	"GET /settings/calendar-holidays": {
		Summary:     "Get household public holiday settings",
		Description: "Returns the household's enabled public holiday countries/regions and optional standalone calendars, along with the embedded dataset's firstYear and lastYear (#4887). Open to any signed-in account.",
		Tags:        []string{"settings"},
		Response:    CalendarHolidaysResponse{},
		Errors:      []int{401, 500},
	},
	"PUT /settings/calendar-holidays": {
		Summary:         "Set household public holiday settings",
		Description:     "Validates and saves the household's enabled public holiday countries (at most 5), optional states/provinces/regions, and optional standalone calendars against the embedded holiday catalog, then publishes calendar_changed so every open calendar refreshes (#4887). Admin-only.",
		Tags:            []string{"settings"},
		Request:         settingsutil.CalendarHolidays{},
		RequestRequired: true,
		RequestDesc:     "The household's public holiday selection",
		Response:        CalendarHolidaysResponse{},
		Errors:          []int{400, 401, 403, 500},
	},
	"GET /settings/features": {
		Summary:     "List the beta feature flags",
		Description: "Returns an empty list of beta feature flags for client compatibility. Open to any signed-in user.",
		Tags:        []string{"settings"},
		Response:    ListFeaturesResponse{},
		Errors:      []int{401},
	},
	"PUT /settings/features/{key}": {
		Summary:     "Turn a beta feature flag on or off",
		Description: "No beta feature flags are registered, so every key answers 404 after request validation. Admin-only.",
		Tags:        []string{"settings"},
		Params: []serverutil.ParamSpec{
			{Name: "key", In: "path", Required: true, Description: "Feature flag key"},
		},
		Request:         featureSetting{},
		RequestRequired: true,
		RequestDesc:     "Whether the feature is on",
		Errors:          []int{400, 401, 403, 404},
	},
	"GET /settings/me": {
		Summary:     "Get your own settings",
		Description: "Returns the settings the caller chose for their own account. themeColor overrides the Quark's theme color; the empty string, which is also what an account that has chosen nothing gets, means follow the Quark. disabledNotifications lists the notification types the caller turned off, and is left out when every type is on. notificationQuietHours (enabled, startMinute, endMinute, utcOffsetMinutes) holds the daily window when feed entry notifications are suppressed, left out until set. themeMode (system, light or dark), refreshIntervalSeconds (0, auto-refresh off, through 3600), documentAutoSave, documentDarkPage and photoDownloadFormat (original or compatible, what downloading a HEIC photo saves) are each left out when the account never chose one, and the app then keeps its own. removeDownloadLocation (on when left out) and removeDownloadCamera (off when left out) say what a photo the caller downloads loses. photoFolders, left out until the account chooses, is the folders that feed its Photos: mode exclude (the default) lists everything but folders, include only what is in them; each folder is a device serial (empty for the internal drive) and a path, and covers its subfolders. photoMapEnabled, photoMapTiles (quark, openStreetMap or custom) and photoMapCustomTileUrl are the caller's photo map choices, each left out until the account chooses; GET /settings/photo-map applies the Quark's defaults to them. tripHome (lat, lon, radiusKm) is the point GET /photos/trips measures trips from, left out until set; tripOverrides maps a trip id to the name and hidden flag the caller gave it. subtitles (language, size, color, edge) is how the caller's video player shows subtitles, left out until the account chooses, and each of its fields is left out when unset: no language means subtitles off. hiddenCalendars lists the ids of the followed calendars the caller hid from its calendar (#4885), left out when every calendar shows. hideHolidays hides the household's public holiday layer for this account across all its devices (#4887), left out when false. calendarColor, 0 to 5, is the color the calendar draws the caller's events in (#4838), left out until the account chooses; GET /calendar/people gives every account's color, the one it takes until then included. newEventReminders (timed, allDay) is the reminder the app gives a new event the caller makes (#4850), each in minutes before the start or null for none; left out until the account chooses, and the app then gives a timed event 60 and an all-day event none. readingHistoryEnabled is whether POST /reading/time records daily reading time for this account (#4917), left out until chosen (on by default). readerStyles holds up to 20 saved book reading styles (#4863), left out when none are saved. readingDailyGoalMinutes (1 through 1440) and readingYearlyGoalBooks (1 through 1000) are the caller's optional reading goals (#4919), each left out until set. chatDoNotDisturb is whether the caller's phones show no chat alerts at all, mutedChatChannels lists the ids of the chat channels they show none for (#2427), and mentionsOnlyChatChannels those they alert for only when a message mentions the caller, which the caller's own device finds after decrypting it (#5629); each is left out when off or empty, a channel in both lists is muted, and unread counts ignore all three. chatAlertsHideNames is whether the caller's chat alerts leave out every channel and person name (#5846), left out when off. drawerOrder is the order the caller gave the apps in the drawer (#5264), by drawer row name, left out until set; pinned apps keep their own order in GET /auth/status. A new account starts with a copy of the settings of the admin who created or approved it, all but calendarColor, calendarRemindEveryone, readingHistoryEnabled, readingDailyGoalMinutes, readingYearlyGoalBooks, chatDoNotDisturb, mutedChatChannels, mentionsOnlyChatChannels, chatAlertsHideNames and photoMapEnabled.",
		Tags:        []string{"settings"},
		Response:    usersettingsutil.Settings{},
		Errors:      []int{401, 500},
	},
	"PUT /settings/me": {
		Summary:         "Replace your own settings",
		Description:     "Replaces the settings of the caller's own account with the body. themeColor is a preset name (a lowercase letter, then up to 31 lowercase letters, digits or hyphens) or a custom color as lowercase #rrggbb; the empty string, or leaving it out, means follow the Quark. disabledNotifications lists the notification types (backup_due, backup_stale, camera_card, backup_check_failed, backup_key_unconfirmed, feed_new_entries, calendar_reminder, one_admin, offsite_backup_failed, offsite_backup_stale, photo_comments, account_activity, household_activity) the caller does not want, each at most once; because the body replaces the settings whole, leaving it out turns every type back on. notificationQuietHours holds enabled, startMinute (0 through 1439), endMinute (0 through 1439), and utcOffsetMinutes (-720 through 840); startMinute and endMinute must differ when enabled, and overnight windows (startMinute > endMinute) as well as same-day windows (startMinute < endMinute) are supported. themeMode is system, light or dark; refreshIntervalSeconds is 0 (auto-refresh off) through 3600; documentAutoSave and documentDarkPage are booleans; photoDownloadFormat is original or compatible. Leaving any of those five out stores it as never chosen. removeDownloadLocation and removeDownloadCamera are booleans; leaving either out stores it as never chosen, and a download then removes location and keeps camera details. photoFolders has a mode, exclude or include, and up to 100 folders, each a device serial and a path relative to that device; paths are cleaned, and a folder listed twice is refused. photoMapEnabled is a boolean, photoMapTiles is quark, openStreetMap or custom, and photoMapCustomTileUrl is empty or an http or https URL template of at most 2048 bytes containing {z}, {x} and {y}; leaving any of them out stores it as never chosen, and the Quark's defaults then apply. tripHome needs lat within ±90, lon within ±180 and radiusKm above 0 and at most 2000; tripOverrides holds at most 500 trips, each keyed by the YYYY-MM-DD day it started, with a name of at most 100 bytes and no control characters. subtitles.language is empty (off), und (a track with no language in its name) or a lowercase language tag of at most 35 bytes as GET /playback/subtitles names it; subtitles.size is small, medium or large, subtitles.color white or yellow, and subtitles.edge outline or box, each empty for the player's default. hiddenCalendars holds at most 200 distinct positive calendar ids; leaving it out shows every calendar. hideHolidays is a boolean hiding the household's public holiday layer for this account (#4887); leaving it out shows holidays when the household turned them on. calendarRemindEveryone true reminds the caller of every calendar event's reminder in the notifications bell and on its phone, not only of the events it is for; leaving it out turns it off (#4857). calendarColor is 0 to 5; leaving it out stores it as never chosen, and the account takes a color from the order accounts were made (PUT /calendar/people/{username}/color also sets it, and lets an admin set anyone's). newEventReminders.timed is null, 0, 15, 60 or 1440 and newEventReminders.allDay is null or -540 (9 AM on the day); leaving newEventReminders out stores it as never chosen. readingHistoryEnabled is a boolean; false stops POST /reading/time from storing daily reading time, and leaving it out stores it as never chosen (on by default, #4917). readerStyles holds at most 20 saved book reading styles (#4863), each with a unique id (1 to 64 letters, digits, hyphens or underscores), a unique non-empty name of at most 100 bytes with no control characters, and valid font, textSize, weight, lineHeight, sideMargin, paragraphStyle, textAlign, letterSpacing, wordSpacing, pageColor (empty to match the app, a built-in palette id, or custom with lowercase #rrggbb customPage and customText), and optional dimPictures; leaving it out clears saved styles. readingDailyGoalMinutes is 1 through 1440 and readingYearlyGoalBooks is 1 through 1000; leaving either out or sending null clears that goal back to off (#4919). chatDoNotDisturb is a boolean and mutedChatChannels (#2427) and mentionsOnlyChatChannels (#5629) each hold at most 500 distinct positive chat channel ids; leaving them out turns chat alerts back on. chatAlertsHideNames is a boolean; true keeps every channel and person name out of the caller's chat alerts, and leaving it out turns it off (#5846). drawerOrder holds at most 64 distinct app names, each a lowercase letter then up to 31 lowercase letters, digits, hyphens or underscores (#5264); a name the Quark does not know is kept, and leaving it out goes back to the app's own order. A field the settings do not have, an unknown photo map tile source, a malformed tile URL, an unknown notification type, a repeated one, invalid quiet hours, an unknown theme mode, an unknown photo download format, a new event reminder not on those lists, an invalid reading style, an invalid drawer order, a reading goal out of range and a refresh interval out of range are refused. Publishes no event: the change concerns only the caller.",
		Tags:            []string{"settings"},
		Request:         usersettingsutil.Settings{},
		RequestRequired: true,
		RequestDesc:     "The settings",
		Response:        usersettingsutil.Settings{},
		Errors:          []int{400, 401, 500},
	},
	"GET /settings/photo-map": {
		Summary:     "Get your photo map",
		Description: "Returns the photo map the caller gets (#4277): their own choices from PUT /settings/me (photoMapEnabled, photoMapTiles, photoMapCustomTileUrl) with the Quark's defaults applied. enabled is the account's own on/off, or the admin default when it never chose. tiles is quark (the Quark's own tile pack), openStreetMap or custom; it is quark when the account never chose, when it chose openStreetMap and an admin has not allowed OpenStreetMap, and when it chose custom with no customTileUrl. defaults is what an admin set: enabled, the on/off an account that never chose follows, and openStreetMapAllowed, whether OpenStreetMap may be offered at all.",
		Tags:        []string{"settings"},
		Response:    usersettingsutil.ResolvePhotoMapResult{},
		Errors:      []int{401, 500},
	},
	"PUT /settings/photo-map": {
		Summary:         "Set the photo map's defaults",
		Description:     "Sets the photo map's defaults for the whole Quark (#4277). enabled is whether an account that never chose shows its photos on a map; an account's own choice wins. openStreetMapAllowed is whether OpenStreetMap's public tile servers may be offered at all; off, an account that chose them gets the Quark's own tiles. Both are on until an admin sets them, and both are required. Admin-only.",
		Tags:            []string{"settings"},
		Request:         photoMapDefaultsSetting{},
		RequestRequired: true,
		RequestDesc:     "The photo map defaults",
		Response:        settingsutil.PhotoMapDefaults{},
		Errors:          []int{400, 401, 403, 500},
	},
	"GET /settings/public": {
		Summary:     "Get the Quark's public settings",
		Description: "Returns the Quark's settings that are safe to show before sign-in. Needs no session, so the sign-in page can read them. themeColor is the theme color an admin chose for the Quark, a preset name or a lowercase #rrggbb color, or the empty string when no admin has chosen. sharedScreens is whether several people may sign in one screen, such as a photo frame, at once (#3438); a screen and the phone that signs it in read it before sign-in.",
		Tags:        []string{"settings"},
		Response:    PublicSettingsResponse{},
		Errors:      []int{500},
	},
	"DELETE /settings/remote-access": {
		Summary:     "Disable remote access",
		Description: "Logs the Tailscale node out and brings it down via tailscaled. Its machine key is kept, so re-enabling rejoins as the same node with the same IP. Refused with 409 in multi-instance mode. Admin only.",
		Tags:        []string{"settings"},
		Response:    RemoteAccessResponse{},
		Errors:      []int{403, 409, 500},
	},
	"GET /settings/remote-access": {
		Summary:     "Get remote access status",
		Description: "Returns whether remote access is available (false with reason multi_instance in multi-instance mode), whether remote access is on (which requires that setup enrolled this Quark), whether setup is still required, whether the Tailscale node has actually joined the tailnet, its remote URL and MagicDNS hostname once it has, any configured custom domain, the last start failure, and, once the Quark has enrolled, its household and node name for support. mode (autobutler, custom_headscale or custom_tailnet) and controlUrl are the connection service in effect. authUrl, for admins only, is where to sign the Quark in when its service cannot provision keys. The household token and auth keys are never returned.",
		Tags:        []string{"settings"},
		Response:    RemoteAccessResponse{},
	},
	"POST /settings/remote-access": {
		Summary:     "Enable remote access via Tailscale",
		Description: "Configures and starts tailscaled over its LocalAPI so peers reach the Quark on the tailnet. Every enable presents a fresh pre-auth key from the provisioning service, which authKey overrides. A connection service with no provisioning service and no authKey waits for an admin to sign in at the authUrl GET reports. The node keeps its machine key across disable, so it rejoins the tailnet as the same node with the same IP. The node joins the tailnet asynchronously; poll GET for connected. Refused with 409 in multi-instance mode. Admin only.",
		Tags:        []string{"settings"},
		Request:     RemoteAccessRequest{},
		RequestDesc: "Optional pre-auth key override",
		Response:    RemoteAccessResponse{},
		Errors:      []int{400, 403, 409, 500},
	},
	"PUT /settings/remote-access/config": {
		Summary:         "Switch the remote access connection service",
		Description:     "Chooses whose connection service the Quark joins (#5656), logs it out of the current one, and turns remote access on at the new one. mode is autobutler (the default service, which takes no URLs), custom_headscale (controlUrl required; provisioningUrl is its key service, if it runs one, and is what lets devices pair) or custom_tailnet (the user's own tailnet; controlUrl is Tailscale's when left out). URLs must be https, and provisioningUrl must lead to a public address. authKey joins with that key and is never stored; without it the Quark asks the provisioning service for one, and where there is none GET /settings/remote-access gives an admin an authUrl to sign the Quark in at. The choice survives a restart. Changing service forgets the household, so devices pair again. 409 in multi-instance mode, or when QUARK_HEADSCALE_URL sets the service. On a 500 the choice is stored but the Quark could not join; POST /settings/remote-access retries. Admin only.",
		Tags:            []string{"settings"},
		Request:         RemoteAccessConfigRequest{},
		RequestRequired: true,
		RequestDesc:     "The connection service",
		Response:        RemoteAccessResponse{},
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"POST /settings/remote-access/devices": {
		Summary:     "Pair a device for remote access",
		Description: "Mints a single-use pre-auth key that adds the caller's device, such as a phone, to this Quark's Headscale household, and returns what the device needs to join the tailnet and reach the Quark. Any signed-in user may call it, a few times an hour. 409 in multi-instance mode, when the Quark is on the user's own tailnet, when remote access is off, or when the Quark has no household to add to; 503 while remote access is still connecting.",
		Tags:        []string{"settings"},
		Response:    PairDeviceResponse{},
		Errors:      []int{401, 409, 429, 500, 503},
	},
	"GET /settings/remote-access/diagnostics": {
		Summary:     "Get remote access diagnostics",
		Description: "Admin-only (#3613): the Quark's remote access in detail. available is false with reason multi_instance in multi-instance mode. requested is the stored flag an admin set; enabled is the switch Settings shows, which also needs setUp, whether setup enrolled the Quark; needsSetup is requested without setUp. canPairDevices is whether phones can be given a key to join. connected and state (stopped, starting, connecting, connected or failed) are what the node is doing; problem names the last failure (couldNotGetKey, couldNotStart, keyRejected, serviceUnreachable, needsReconnect or unknown), whose text stays in the Quark's log. addressAssigned says whether the node has a remote address without naming it. lastContact and lastFailure are when the node was last seen connected and last failed since the Quark started. With test=true the Quark also checks that it answers on its remote address, waiting up to 5 seconds, and reports it as test. Holds no keys, tokens, names or addresses.",
		Tags:        []string{"settings"},
		Params: []serverutil.ParamSpec{
			{Name: "test", In: "query", Type: "boolean", Description: "Check that the Quark answers on its remote address"},
		},
		Response: RemoteAccessDiagnostics{},
		Errors:   []int{401, 403},
	},
	"GET /settings/remote-access/measure": {
		Summary:      "Download a payload to time the connection",
		Description:  "Streams bytes random bytes (10485760 when left out, at most 33554432) for the app to time, so it can tell a person how fast its connection to the Quark is on the network it is on (#4469). The payload is random so nothing on the way can compress it, is never cached, and holds nothing of the user's. Any signed-in account may call it. 400 when bytes is not a whole number from 1 to 33554432.",
		Tags:         []string{"settings"},
		ResponseType: "application/octet-stream",
		Params: []serverutil.ParamSpec{
			{Name: "bytes", In: "query", Type: "integer", Description: "How many bytes to send"},
		},
		Errors: []int{400, 401},
	},
	"GET /settings/remote-access/paths": {
		Summary:     "Get remote access paths",
		Description: "Admin-only debugging aid (#3883): for each device on remote access, whether its traffic to the Quark goes direct or through a relay, the relay region, the last handshake and byte counts, plus the Quark's network check (UDP, NAT mapping behavior, router port mapping, preferred relay and its latency). The check is the last one the Quark ran unless refresh is true, which runs a new one and waits up to 10 seconds for it. Refused with 409 in multi-instance mode. Holds no keys, names or addresses.",
		Tags:        []string{"settings"},
		Params: []serverutil.ParamSpec{
			{Name: "refresh", In: "query", Type: "boolean", Description: "Run a new network check before answering"},
		},
		Response: PathReportResult{},
		Errors:   []int{409, 500},
	},
	"GET /settings/summary": {
		Summary:     "Get a lightweight overview for the Settings hub",
		Description: "Returns a single cheap overview for the Settings hub's summary card and live row status lines (#5170). Every signed-in account receives the Quark's cached health status, active alerts, and disk space. Admins additionally receive pending account request counts, active account counts, overall storage protection level, and automatic update status.",
		Tags:        []string{"settings"},
		Response:    SettingsSummaryResponse{},
		Errors:      []int{401},
	},
	"PUT /settings/theme-color": {
		Summary:         "Set the Quark's theme color",
		Description:     "Sets the theme color for everyone on the Quark who has not chosen their own, and publishes public_settings_changed. themeColor is a preset name (a lowercase letter, then up to 31 lowercase letters, digits or hyphens) or a custom color as lowercase #rrggbb; the empty string clears it. Only the shape is checked: the Quark keeps no list of preset names. Admin-only.",
		Tags:            []string{"settings"},
		Request:         themeColorSetting{},
		RequestRequired: true,
		RequestDesc:     "The theme color",
		Response:        PublicSettingsResponse{},
		Errors:          []int{400, 401, 403, 500},
	},
}

// RemoteAccessRequest is the optional body of an enable. An empty body, or an
// empty authKey, means the Quark fetches its own key.
type RemoteAccessRequest struct {
	// AuthKey overrides the provisioned pre-auth key. It is used only when the
	// Quark has no tailnet enrollment to reuse.
	AuthKey string `json:"authKey,omitempty"`
}

// RemoteAccessConfigRequest is the connection service the Quark should join
// (#5656). Its fields are ConfigureParams'.
type RemoteAccessConfigRequest struct {
	// Mode is autobutler, custom_headscale or custom_tailnet.
	Mode settingsutil.RemoteAccessMode `json:"mode" binding:"required"`
	// ControlURL is the control server's HTTPS URL.
	ControlURL string `json:"controlUrl,omitempty"`
	// ProvisioningURL is the custom Headscale server's key service.
	ProvisioningURL string `json:"provisioningUrl,omitempty"`
	// AuthKey is a pre-auth key to join with. It is never stored.
	AuthKey string `json:"authKey,omitempty"`
}

type RemoteAccessResponse struct {
	// Available is whether remote access can be managed on this Quark. False
	// in multi-instance mode, where external traffic enters through a load
	// balancer (#2969).
	Available bool `json:"available"`
	// Reason says why remote access is unavailable, such as multi_instance.
	Reason string `json:"reason,omitempty"`
	// Enabled is true only when an admin turned remote access on and setup
	// enrolled this Quark. A stored flag from before that enrollment is not
	// enough (#3611).
	Enabled bool `json:"enabled"`
	// NeedsSetup is true when that stored flag is on but enrollment never
	// finished. The client offers the setup sheet and does not show remote
	// access as on. Nothing here turns it on.
	NeedsSetup bool `json:"needsSetup,omitempty"`
	// Connected is true only once the node has joined the tailnet.
	Connected bool `json:"connected"`
	// RemoteURL is set only when Connected.
	RemoteURL string `json:"remoteUrl,omitempty"`
	// DNSName is this Quark's MagicDNS hostname on the tailnet (without a
	// trailing dot), set when Connected and reported by tailscaled (#1558).
	DNSName string `json:"dnsName,omitempty"`
	// CustomDomain is the configured vanity subdomain for remote access, or
	// empty when none is set (#1558).
	CustomDomain string `json:"customDomain,omitempty"`
	// Error is the last start failure, a diagnostic for the log reader rather
	// than copy for a user.
	Error string `json:"error,omitempty"`
	// Household is the Headscale user this Quark enrolled into, set whenever
	// it has enrolled, on or off. The household token is never returned (#4543).
	Household string `json:"household,omitempty"`
	// NodeName is this Quark's node on the tailnet, set alongside Household.
	NodeName string `json:"nodeName,omitempty"`
	// Mode and ControlURL are the connection service in effect (#5656). Left
	// out only when remote access is unavailable.
	Mode       settingsutil.RemoteAccessMode `json:"mode,omitempty"`
	ControlURL string                        `json:"controlUrl,omitempty"`
	// AuthURL is where to sign the Quark in, while it waits for that. Only an
	// admin is told: whoever opens it picks the tailnet the Quark joins.
	AuthURL string `json:"authUrl,omitempty"`
	// PhonesNeedPairing is true for a while after the Quark had to join a new
	// household because its connection service no longer knew the old one. Each
	// phone pairs again by itself once it is opened at home (#5903).
	PhonesNeedPairing bool `json:"phonesNeedPairing,omitempty"`
}

// PairDeviceResponse is what a device needs to join the Quark's household
// and reach the Quark (#2359).
type PairDeviceResponse struct {
	// AuthKey is a single-use Headscale pre-auth key in the Quark's household.
	AuthKey string `json:"authKey"`
	// ControlURL is the Headscale server the device registers with.
	ControlURL string `json:"controlUrl"`
	// QuarkAddress is the Quark's URL on the tailnet.
	QuarkAddress string `json:"quarkAddress"`
}

// PublicSettingsResponse is what GET /settings/public tells someone with no
// session. It is an allowlist: a field is added here on purpose, never by
// serializing settingsutil.Settings, which holds the household token and the
// device id.
type PublicSettingsResponse struct {
	// ThemeColor is the Quark's theme color, or empty when no admin has chosen.
	ThemeColor string `json:"themeColor"`
	// SharedScreens is whether several people may sign in one screen at once
	// (#3438).
	SharedScreens bool `json:"sharedScreens"`
}

// CalendarHolidaysResponse is what GET and PUT /settings/calendar-holidays
// return: the household's enabled countries/regions and optional standalone
// calendars, plus the embedded dataset's bundled year range (#4887).
type CalendarHolidaysResponse struct {
	Countries []settingsutil.CalendarHolidayCountry `json:"countries"`
	Calendars []string                              `json:"calendars"`
	FirstYear int                                   `json:"firstYear"`
	LastYear  int                                   `json:"lastYear"`
}

// ListFeaturesResponse is the empty list GET /settings/features answers with
// for client compatibility after all beta feature flags retired (#4596).
type ListFeaturesResponse struct {
	Features []any `json:"features"`
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/settings/remote-access", r.getRemoteAccess),
		serverutil.ApiRoute("POST", "/settings/remote-access/devices", r.pairDevice),
		serverutil.ApiRoute("GET", "/settings/remote-access/measure", r.getRemoteAccessMeasure),
		serverutil.ApiRoute("GET", "/settings/features", r.listFeatures),
		serverutil.ApiRoute("GET", "/settings/public", r.getPublicSettings, serverutil.WithAuthExempt()),
		serverutil.ApiRoute("GET", "/settings/me", r.getMySettings),
		serverutil.ApiRoute("PUT", "/settings/me", r.updateMySettings),
		serverutil.ApiRoute("GET", "/settings/photo-map", r.getPhotoMap),
		serverutil.ApiRoute("GET", "/settings/calendar-holidays", r.getCalendarHolidays),
		serverutil.ApiRoute("GET", "/settings/summary", r.getSummary),
	}, routeOps)
}

// adminRouter holds the routes that change appliance-wide settings or the
// Quark's network exposure.
type adminRouter struct {
	deps Deps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/settings/remote-access", r.enableRemoteAccess),
		serverutil.ApiRoute("DELETE", "/settings/remote-access", r.disableRemoteAccess),
		serverutil.ApiRoute("PUT", "/settings/remote-access/config", r.updateRemoteAccessConfig),
		serverutil.ApiRoute("GET", "/settings/remote-access/paths", r.getRemoteAccessPaths),
		serverutil.ApiRoute("GET", "/settings/remote-access/diagnostics", r.getRemoteAccessDiagnostics),
		serverutil.ApiRoute("PUT", "/settings/access-requests", r.updateAccessRequests),
		serverutil.ApiRoute("PUT", "/settings/shared-screens", r.updateSharedScreens),
		serverutil.ApiRoute("PUT", "/settings/network-drive", r.updateNetworkDrive),
		serverutil.ApiRoute("PUT", "/settings/features/:key", r.updateFeature),
		serverutil.ApiRoute("PUT", "/settings/theme-color", r.updateThemeColor),
		serverutil.ApiRoute("PUT", "/settings/photo-map", r.updatePhotoMapDefaults),
		serverutil.ApiRoute("PUT", "/settings/calendar-holidays", r.updateCalendarHolidays),
		serverutil.ApiRoute("GET", "/settings/custom-domain", r.getCustomDomain),
		serverutil.ApiRoute("PUT", "/settings/custom-domain", r.updateCustomDomain),
		serverutil.ApiRoute("DELETE", "/settings/custom-domain", r.deleteCustomDomain),
	}, routeOps)
}

// accessRequestsSetting is whether the sign-in page takes account requests.
// A pointer, so a body that leaves it out is refused rather than read as off.
type accessRequestsSetting struct {
	Enabled *bool `json:"enabled" binding:"required"`
}

// sharedScreensSetting is whether several people may sign in one screen at
// once (#3438). A pointer, so a body that leaves it out is refused rather than
// read as off.
type sharedScreensSetting struct {
	Enabled *bool `json:"enabled" binding:"required"`
}

// networkDriveSetting is whether the WebDAV network drive at /dav/ is on
// (#5438). A pointer, so a body that leaves it out is refused rather than read
// as off.
type networkDriveSetting struct {
	Enabled *bool `json:"enabled" binding:"required"`
}

// featureSetting is whether a feature flag is on. A pointer, so a body that
// leaves it out is refused rather than read as off.
type featureSetting struct {
	Enabled *bool `json:"enabled" binding:"required"`
}

// themeColorSetting is the Quark's theme color. A pointer, so a body that leaves it
// out is refused rather than read as clearing it.
type themeColorSetting struct {
	ThemeColor *string `json:"themeColor" binding:"required"`
}

// customDomainSetting is the Quark's custom remote-access subdomain (#1558). A
// pointer, so a body that leaves it out is refused rather than read as empty.
type customDomainSetting struct {
	Domain *string `json:"domain" binding:"required"`
}

// photoMapDefaultsSetting is the photo map's admin defaults. Pointers, so a
// body that leaves one out is refused rather than read as off.
type photoMapDefaultsSetting struct {
	Enabled              *bool `json:"enabled" binding:"required"`
	OpenStreetMapAllowed *bool `json:"openStreetMapAllowed" binding:"required"`
}

// remoteAccessResponse pairs the derived on/off state with what tailscaled
// is actually doing, so "on, but not connected" is visible (#1815).
// On requires enrollment. A stored flag without it is needsSetup, and the
// node status is left out so a stale node cannot read as connected (#3611).
// The support identity is there whenever the Quark has enrolled (#4543).
func remoteAccessResponse(remote *Manager, enabled bool, customDomain string) RemoteAccessResponse {
	view := DeriveAccessState(enabled, remote.Enrolled())
	identity := remote.Identity()
	cfg := remote.config()
	response := RemoteAccessResponse{
		Available:    true,
		NeedsSetup:   view.NeedsSetup,
		CustomDomain: customDomain,
		Household:    identity.Household,
		NodeName:     identity.NodeName,
		Mode:         cfg.mode,
		ControlURL:   cfg.controlURL,
	}
	if view.On {
		status := remote.Status()
		response.Enabled = true
		response.Connected = status.Connected
		response.RemoteURL = status.RemoteURL
		response.DNSName = status.DNSName
		response.Error = status.Error
		response.AuthURL = status.AuthURL
		response.PhonesNeedPairing = status.Connected && remote.phonesNeedPairing()
	}
	return response
}
