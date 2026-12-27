// Package settings owns Quark-wide settings, per-user settings endpoints, remote access, and device provisioning.
package settings

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/calendar/holidaysdata"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
	"io"
	"log"
	"net/http"
	"time"
)

const remoteAccessUnavailableReasonMultiInstance = "multi_instance"

// ErrMultiInstanceRemoteAccess is returned when remote-access mutations,
// device pairing, or path inspection are requested in multi-instance mode.
var ErrMultiInstanceRemoteAccess = errors.New("remote access is unavailable in multi-instance mode; route external traffic through your load balancer")

func (r *adminRouter) disableRemoteAccess(c *gin.Context) *serverutil.Response {
	if r.deps.MultiInstance {
		return serverutil.Conflict(ErrMultiInstanceRemoteAccess)
	}
	if err := r.deps.Remote.Disconnect(); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(remoteAccessResponse(r.deps.Remote, false, r.deps.Settings.GetCustomDomain()))
}

// errRemoteAccessStart is what the client reads when the node fails to start.
// The Go error is a diagnostic: it goes to the log, and GET reports it as the
// status's error field.
var errRemoteAccessStart = errors.New("remote access could not start, the Quark's log has the details")

func (r *adminRouter) enableRemoteAccess(c *gin.Context) *serverutil.Response {
	if r.deps.MultiInstance {
		return serverutil.Conflict(ErrMultiInstanceRemoteAccess)
	}
	var req RemoteAccessRequest
	if err := c.ShouldBindJSON(&req); err != nil && !errors.Is(err, io.EOF) {
		return serverutil.BadRequest(err)
	}
	if err := r.deps.Remote.Connect(req.AuthKey); err != nil {
		log.Printf("[remote] failed to enable: %v", err)
		return serverutil.InternalServerError(errRemoteAccessStart)
	}
	return serverutil.Ok().WithData(remoteAccessResponse(r.deps.Remote, true, r.deps.Settings.GetCustomDomain()))
}

func (r *adminRouter) updateRemoteAccessConfig(c *gin.Context) *serverutil.Response {
	if r.deps.MultiInstance {
		return serverutil.Conflict(ErrMultiInstanceRemoteAccess)
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes)
	var req RemoteAccessConfigRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	err := r.deps.Remote.Configure(c.Request.Context(), ConfigureParams(req))
	switch {
	case errors.Is(err, ErrInvalidRemoteConfig):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrControlURLManaged):
		return serverutil.Conflict(err)
	case err != nil:
		log.Printf("[remote] failed to switch connection service: %v", err)
		return serverutil.InternalServerError(errRemoteAccessStart)
	}
	return serverutil.Ok().WithData(remoteAccessResponse(r.deps.Remote, true, r.deps.Settings.GetCustomDomain()))
}

func (r *router) getMySettings(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := usersettingsutil.Load(c.Request.Context(), usersettingsutil.LoadParams{Queries: r.deps.Database.Queries, UserID: userID})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Settings)
}

func (r *router) getPhotoMap(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := usersettingsutil.ResolvePhotoMap(usersettingsutil.ResolvePhotoMapParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		UserID:   userID,
		Settings: r.deps.Settings,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) getCalendarHolidays(c *gin.Context) *serverutil.Response {
	if _, resp := apiutil.CallerID(c); resp != nil {
		return resp
	}
	cat, err := holidaysdata.LoadCatalog()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	sel := r.deps.Settings.GetCalendarHolidays()
	return serverutil.Ok().WithData(calendarHolidaysResponse(sel, cat))
}

func (r *adminRouter) updateCalendarHolidays(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes)
	var body settingsutil.CalendarHolidays
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	normalized, err := holidaysdata.ValidateSelection(body)
	if errors.Is(err, holidaysdata.ErrInvalidSelection) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if err := r.deps.Settings.SetCalendarHolidays(normalized); err != nil {
		return serverutil.InternalServerError(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventCalendarChanged, Data: int64(0)})
	}
	cat, err := holidaysdata.LoadCatalog()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(calendarHolidaysResponse(normalized, cat))
}

func calendarHolidaysResponse(sel settingsutil.CalendarHolidays, cat holidaysdata.Catalog) CalendarHolidaysResponse {
	countries := sel.Countries
	if countries == nil {
		countries = []settingsutil.CalendarHolidayCountry{}
	}
	calendars := sel.Calendars
	if calendars == nil {
		calendars = []string{}
	}
	return CalendarHolidaysResponse{
		Countries: countries,
		Calendars: calendars,
		FirstYear: cat.FirstYear,
		LastYear:  cat.LastYear,
	}
}

func (r *router) getPublicSettings(_ *gin.Context) *serverutil.Response {
	s, err := r.deps.Settings.Load()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(PublicSettingsResponse{ThemeColor: s.ThemeColor, SharedScreens: s.SharedScreens})
}

func (r *router) getRemoteAccess(c *gin.Context) *serverutil.Response {
	if r.deps.MultiInstance {
		return serverutil.Ok().WithData(RemoteAccessResponse{
			Available: false,
			Reason:    remoteAccessUnavailableReasonMultiInstance,
		})
	}
	response := remoteAccessResponse(
		r.deps.Remote,
		r.deps.Settings.GetRemoteAccess(),
		r.deps.Settings.GetCustomDomain(),
	)
	if principal, _ := apiutil.Principal(c); !principal.IsAdmin {
		response.AuthURL = ""
	}
	return serverutil.Ok().WithData(response)
}

func (r *adminRouter) getRemoteAccessPaths(c *gin.Context) *serverutil.Response {
	if r.deps.MultiInstance {
		return serverutil.Conflict(ErrMultiInstanceRemoteAccess)
	}
	report, err := r.deps.Remote.PathReport(PathReportParams{
		RefreshNetwork: c.Query("refresh") == "true",
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(report)
}

func (r *adminRouter) getRemoteAccessDiagnostics(c *gin.Context) *serverutil.Response {
	if r.deps.MultiInstance {
		return serverutil.Ok().WithData(RemoteAccessDiagnostics{
			Available: false,
			Reason:    remoteAccessUnavailableReasonMultiInstance,
			State:     NodeStopped,
			CheckedAt: time.Now(),
		})
	}
	return serverutil.Ok().WithData(Diagnose(c.Request.Context(), DiagnoseParams{
		Requested: r.deps.Settings.GetRemoteAccess(),
		Remote:    r.deps.Remote,
		Test:      c.Query("test") == "true",
	}))
}

func (r *router) listFeatures(_ *gin.Context) *serverutil.Response {
	return serverutil.Ok().WithData(ListFeaturesResponse{Features: []any{}})
}

// errPairDevice is what the client reads when the provisioning service could
// not mint a key. The Go error goes to the log.
var errPairDevice = errors.New("the Quark could not get a key for this device, the Quark's log has the details")

func (r *router) pairDevice(c *gin.Context) *serverutil.Response {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}
	if r.deps.MultiInstance {
		return serverutil.Conflict(ErrMultiInstanceRemoteAccess)
	}
	result, err := r.deps.Remote.PairDevice(PairDeviceParams{
		Account: username,
		Limiter: r.deps.PairDeviceRateLimiter,
	})
	switch {
	case errors.Is(err, ErrCustomTailnet),
		errors.Is(err, ErrRemoteAccessOff),
		errors.Is(err, ErrNoHousehold):
		return serverutil.Conflict(err)
	case errors.Is(err, ErrNotConnected):
		return serverutil.ServiceUnavailable(err)
	case errors.Is(err, ErrTooManyPairs):
		return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(err)
	case err != nil:
		log.Printf("[remote] failed to pair a device: %v", err)
		return serverutil.InternalServerError(errPairDevice)
	}
	return serverutil.Ok().WithData(PairDeviceResponse(result))
}

func (r *adminRouter) updateAccessRequests(c *gin.Context) *serverutil.Response {
	var body accessRequestsSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	if err := r.deps.Settings.SetAccessRequestsEnabled(*body.Enabled); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(body)
}

func (r *adminRouter) updateSharedScreens(c *gin.Context) *serverutil.Response {
	var body sharedScreensSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	if err := r.deps.Settings.SetSharedScreens(*body.Enabled); err != nil {
		return serverutil.InternalServerError(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventPublicSettingsChanged})
	}
	return serverutil.Ok().WithData(body)
}

func (r *adminRouter) updateNetworkDrive(c *gin.Context) *serverutil.Response {
	var body networkDriveSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	if err := r.deps.Settings.SetNetworkDriveEnabled(*body.Enabled); err != nil {
		return serverutil.InternalServerError(err)
	}
	if !r.deps.MultiInstance && r.deps.NetworkDriveAdvertiser != nil {
		_ = r.deps.NetworkDriveAdvertiser.SetEnabled(c.Request.Context(), *body.Enabled)
	}
	return serverutil.Ok().WithData(body)
}

func (r *adminRouter) updateFeature(c *gin.Context) *serverutil.Response {
	var body featureSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	return serverutil.NotFound(errors.New("unknown feature flag"))
}

func (r *router) updateMySettings(c *gin.Context) *serverutil.Response {
	userID, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	settings, err := usersettingsutil.Decode(http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes))
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := usersettingsutil.Save(c.Request.Context(), usersettingsutil.SaveParams{
		Queries:  r.deps.Database.Queries,
		UserID:   userID,
		Settings: settings,
	})
	if errors.Is(err, usersettingsutil.ErrInvalid) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Settings)
}

func (r *adminRouter) updatePhotoMapDefaults(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes)
	var body photoMapDefaultsSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	defaults := settingsutil.PhotoMapDefaults{Enabled: *body.Enabled, OpenStreetMapAllowed: *body.OpenStreetMapAllowed}
	if err := r.deps.Settings.SetPhotoMapDefaults(defaults); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(defaults)
}

func (r *adminRouter) updateThemeColor(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes)
	var body themeColorSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	err := r.deps.Settings.SetThemeColor(*body.ThemeColor)
	if errors.Is(err, settingsutil.ErrInvalidThemeColor) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventPublicSettingsChanged})
	}
	return serverutil.Ok().WithData(PublicSettingsResponse{ThemeColor: *body.ThemeColor, SharedScreens: r.deps.Settings.GetSharedScreens()})
}

func (r *adminRouter) customDomainTarget() string {
	view := DeriveAccessState(r.deps.Settings.GetRemoteAccess(), r.deps.Remote.Enrolled())
	if !view.On {
		return ""
	}
	status := r.deps.Remote.Status()
	if !status.Connected {
		return ""
	}
	return status.DNSName
}

func (r *adminRouter) getCustomDomain(c *gin.Context) *serverutil.Response {
	domain := r.deps.Settings.GetCustomDomain()
	return serverutil.Ok().WithData(InspectCustomDomain(
		c.Request.Context(),
		domain,
		r.customDomainTarget(),
		r.deps.CNAMEResolver,
	))
}

func (r *adminRouter) updateCustomDomain(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes)
	var body customDomainSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	normalized, err := r.deps.Settings.SetCustomDomain(*body.Domain)
	if errors.Is(err, settingsutil.ErrInvalidCustomDomain) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(InspectCustomDomain(
		c.Request.Context(),
		normalized,
		r.customDomainTarget(),
		r.deps.CNAMEResolver,
	))
}

func (r *adminRouter) deleteCustomDomain(c *gin.Context) *serverutil.Response {
	if err := r.deps.Settings.ClearCustomDomain(); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(InspectCustomDomain(
		c.Request.Context(),
		"",
		r.customDomainTarget(),
		r.deps.CNAMEResolver,
	))
}
