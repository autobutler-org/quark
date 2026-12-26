package calendar

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"time"
)

func (r *router) createEvent(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req eventRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(bindError(err))
	}
	input, err := toInput(req)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	caller := apiutil.OptionalCallerID(c)
	var result CreateEventResult
	// The event and the people it names are stored together.
	err = db.InTx(c.Request.Context(), r.deps.Database.Db, func(q db.Querier) error {
		var err error
		result, err = CreateEvent(c.Request.Context(), CreateEventParams{Queries: q, Input: input, CreatedBy: caller})
		return err
	})
	if err != nil && input.ClientUID != "" && sqlutil.IsUniqueConstraintErr(err) {
		// Concurrent duplicate retry won the unique index race; read back the
		// committed event outside the aborted transaction (#4890).
		if cal, calErr := r.deps.Database.Queries.GetDefaultCalendar(c.Request.Context()); calErr == nil {
			if existing, found, findErr := findEventByClientUID(c.Request.Context(), r.deps.Database.Queries, cal.ID, caller, strings.TrimSpace(input.ClientUID)); findErr == nil && found {
				result = CreateEventResult{Event: existing, Deduplicated: true}
				err = nil
			}
		}
	}
	if err != nil {
		return eventError(err)
	}
	if !result.Deduplicated {
		r.publishEventChanged(result.Event.ID, result.Event.Private)
	}
	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	status := http.StatusCreated
	if result.Deduplicated {
		status = http.StatusOK
	}
	return serverutil.Ok().WithStatusCode(status).WithData(toEventJSON(result.Event, caller, colors))
}

func (r *router) deleteEvent(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}

	caller := apiutil.OptionalCallerID(c)
	var wasPrivate bool
	if err := db.InTx(c.Request.Context(), r.deps.Database.Db, func(q db.Querier) error {
		got, err := GetEvent(c.Request.Context(), GetEventParams{Queries: q, ID: id, ViewerID: caller})
		if err != nil {
			return err
		}
		wasPrivate = got.Event.Private
		return DeleteEvent(c.Request.Context(), DeleteEventParams{
			Queries:   q,
			ID:        id,
			CallerID:  caller,
			DeletedBy: caller,
		})
	}); err != nil {
		return eventError(err)
	}
	r.publishEventChanged(id, wasPrivate)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) deleteEventOccurrence(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}
	scope, occurrence, err := parseOccurrenceQuery(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := DeleteEventOccurrence(c.Request.Context(), DeleteEventOccurrenceParams{
		Database:        r.deps.Database,
		ID:              id,
		CallerID:        apiutil.OptionalCallerID(c),
		Scope:           scope,
		OccurrenceStart: occurrence,
		DeletedBy:       apiutil.OptionalCallerID(c),
	})
	if err != nil {
		return eventError(err)
	}
	return r.occurrenceChangeResponse(c, id, result)
}

func (r *router) listDeletedEvents(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	caller := apiutil.OptionalCallerID(c)
	result, err := ListDeletedEvents(c.Request.Context(), ListDeletedEventsParams{
		Queries:  r.deps.Database.Queries,
		ViewerID: caller,
	})
	if err != nil {
		return eventError(err)
	}
	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	events := make([]DeletedEventJSON, 0, len(result.Events))
	for _, e := range result.Events {
		events = append(events, toDeletedEventJSON(e, caller, colors))
	}
	return serverutil.Ok().WithData(DeletedEventListJSON{Events: events})
}

func (r *router) restoreEvent(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}
	caller := apiutil.OptionalCallerID(c)
	result, err := RestoreEvent(c.Request.Context(), RestoreEventParams{
		Queries:  r.deps.Database.Queries,
		ID:       id,
		ViewerID: caller,
	})
	if err != nil {
		return eventError(err)
	}
	r.publishEventChanged(id, result.Event.Private)
	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(toEventJSON(result.Event, caller, colors))
}

func (r *router) exportICal(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	c.Header("Content-Type", "text/calendar; charset=utf-8")
	c.Header("Content-Disposition", `attachment; filename="quark.ics"`)
	_, err := ExportICal(c.Request.Context(), ExportICalParams{
		Queries:  r.deps.Database.Queries,
		Writer:   c.Writer,
		ViewerID: apiutil.OptionalCallerID(c),
	})
	if err != nil && !c.Writer.Written() {
		c.Writer.Header().Del("Content-Disposition")
		c.Writer.Header().Del("Content-Type")
		return serverutil.InternalServerError(err)
	}
	// Once the body has begun, an error can only cut it short.
	return nil
}

func (r *router) getEvent(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}

	caller := apiutil.OptionalCallerID(c)
	result, err := GetEvent(c.Request.Context(), GetEventParams{
		Queries:  r.deps.Database.Queries,
		ID:       id,
		ViewerID: caller,
	})
	if err != nil {
		return eventError(err)
	}
	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(toEventJSON(result.Event, caller, colors))
}

func (r *router) getCalendarLink(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	caller, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	link, err := GetCalendarLink(c.Request.Context(), r.deps.Database.Queries, caller)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(link)
}

func (r *router) makeCalendarLink(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	caller, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	scheme := "http"
	if c.Request.TLS != nil || c.GetHeader("X-Forwarded-Proto") == "https" {
		scheme = "https"
	}
	link, err := MakeCalendarLink(c.Request.Context(), r.deps.Database.Queries, caller,
		url.URL{Scheme: scheme, Host: c.Request.Host, Path: "/api/v1/calendar/ical"})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(link)
}

func (r *router) turnOffCalendarLink(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	caller, resp := apiutil.CallerID(c)
	if resp != nil {
		return resp
	}
	if err := r.deps.Database.Queries.DeleteCalendarLinkKey(c.Request.Context(), caller); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// maxICalBytes bounds an imported .ics file.
const maxICalBytes = 8 << 20

func (r *router) importICal(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := ImportICal(c.Request.Context(), ImportICalParams{
		Database:  r.deps.Database,
		Reader:    http.MaxBytesReader(c.Writer, c.Request.Body, maxICalBytes),
		CreatedBy: apiutil.OptionalCallerID(c),
	})
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errors.New("the file can be at most 8 MiB"))
	}
	if errors.Is(err, ErrInvalidICal) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if result.Changed() {
		r.publishChanged(0)
	}
	return serverutil.Ok().WithData(importICalJSON(result))
}

func (r *router) listEvents(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	from, err := parseInstant("from", c.Query("from"))
	if err != nil {
		return serverutil.BadRequest(err)
	}
	to, err := parseInstant("to", c.Query("to"))
	if err != nil {
		return serverutil.BadRequest(err)
	}

	caller := apiutil.OptionalCallerID(c)
	result, err := ListEvents(c.Request.Context(), ListEventsParams{
		Queries:  r.deps.Database.Queries,
		From:     from,
		To:       to,
		ViewerID: caller,
	})
	if err != nil {
		return eventError(err)
	}

	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	display := apiutil.IsDisplaySession(c)
	events := make([]EventJSON, 0, len(result.Events))
	for _, e := range result.Events {
		event := toEventJSON(e, caller, colors)
		if display {
			// A photo frame shows one person's own events, never a housemate's, even on a shared
			// screen (#3438), and it shows no notes, so it is not sent them (#4719). Its own are
			// those it created and those it is for (#4833).
			if !event.Mine && !event.ForMe {
				continue
			}
			event.Notes = ""
		}
		events = append(events, event)
	}
	return serverutil.Ok().WithData(EventListJSON{Events: events})
}

func (r *router) searchEvents(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	now := time.Now().UTC()
	caller := apiutil.OptionalCallerID(c)
	result, err := SearchEvents(c.Request.Context(), SearchEventsParams{
		Queries:  r.deps.Database.Queries,
		Query:    c.Query("q"),
		ViewerID: caller,
		Now:      now,
	})
	if err != nil {
		return eventError(err)
	}
	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	out := make([]SearchResultJSON, 0, len(result.Results))
	for _, item := range result.Results {
		entry := SearchResultJSON{
			Event: toEventJSON(item.Event, caller, colors),
		}
		if item.NextOccurrence != nil {
			s := item.NextOccurrence.UTC().Format(time.RFC3339)
			entry.NextOccurrence = &s
		}
		if item.PreviousOccurrence != nil {
			s := item.PreviousOccurrence.UTC().Format(time.RFC3339)
			entry.PreviousOccurrence = &s
		}
		out = append(out, entry)
	}

	var holidayOut []HolidaySearchResultJSON
	if r.deps.Holidays != nil {
		sel := r.holidaySelection()
		if sel.Enabled() && !r.callerHidesHolidays(c, caller) {
			matches := r.deps.Holidays.SearchHolidays(sel, c.Query("q"), now, MaxHolidaySearchResults)
			if len(matches) > 0 {
				holidayOut = make([]HolidaySearchResultJSON, 0, len(matches))
				for _, m := range matches {
					holidayOut = append(holidayOut, HolidaySearchResultJSON(m))
				}
			}
		}
	}
	return serverutil.Ok().WithData(SearchResultsJSON{
		Results:  out,
		Holidays: holidayOut,
	})
}

func (r *router) holidayCatalog(_ *gin.Context) *serverutil.Response {
	cat, err := r.deps.Holidays.Catalog()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(HolidayCatalogJSON{
		FirstYear: cat.FirstYear,
		LastYear:  cat.LastYear,
		Countries: cat.Countries,
		Calendars: cat.Calendars,
	})
}

func (r *router) listHolidays(c *gin.Context) *serverutil.Response {
	from, err := parseHolidayBound("from", c.Query("from"))
	if err != nil {
		return serverutil.BadRequest(err)
	}
	to, err := parseHolidayBound("to", c.Query("to"))
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if err := checkRange(from, to); err != nil {
		return eventError(err)
	}
	sel := r.holidaySelection()
	items := r.deps.Holidays.HolidaysInRange(sel, from, to)
	out := make([]HolidayJSON, 0, len(items))
	for _, h := range items {
		out = append(out, HolidayJSON(h))
	}
	return serverutil.Ok().WithData(HolidayListJSON{Holidays: out})
}

// parseHolidayBound reads an RFC 3339 instant or a YYYY-MM-DD calendar date.
func parseHolidayBound(field, raw string) (time.Time, error) {
	if t, err := time.Parse("2006-01-02", raw); err == nil {
		return t.UTC(), nil
	}
	return parseInstant(field, raw)
}

func (r *router) holidaySelection() settingsutil.CalendarHolidays {
	if r.deps.Settings != nil {
		return r.deps.Settings.GetCalendarHolidays()
	}
	if r.deps.Database != nil && r.deps.Database.Queries != nil {
		return settingsutil.NewStore(r.deps.Database.Queries).GetCalendarHolidays()
	}
	return settingsutil.CalendarHolidays{}
}

func (r *router) callerHidesHolidays(c *gin.Context, caller int64) bool {
	if caller == 0 || r.deps.Database == nil || r.deps.Database.Queries == nil {
		return false
	}
	loaded, err := usersettingsutil.Load(c.Request.Context(), usersettingsutil.LoadParams{
		Queries: r.deps.Database.Queries,
		UserID:  caller,
	})
	if err != nil {
		return false
	}
	return loaded.Settings.HideHolidays
}

func (r *router) listPeople(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := ListPersonColors(c.Request.Context(), ListPersonColorsParams{Queries: r.deps.Database.Queries})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	people := make([]PersonJSON, 0, len(result.People))
	for _, person := range result.People {
		if person.Active {
			people = append(people, toPersonJSON(person))
		}
	}
	slices.SortFunc(people, func(a, b PersonJSON) int { return strings.Compare(a.Username, b.Username) })
	return serverutil.Ok().WithData(PeopleJSON{People: people})
}

func (r *router) setPersonColor(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	var req personColorRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("the body must be JSON with a colorIndex"))
	}
	result, err := SetPersonColor(c.Request.Context(), SetPersonColorParams{
		Queries:       r.deps.Database.Queries,
		Username:      c.Param("username"),
		ColorIndex:    *req.ColorIndex,
		CallerID:      principal.UserID,
		CallerIsAdmin: principal.IsAdmin,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publishChanged(0)
	return serverutil.Ok().WithData(toPersonJSON(result.Person))
}

// personColors reads every account's calendar color for the events a
// response draws.
func (r *router) personColors(c *gin.Context) (map[int64]int, error) {
	result, err := ListPersonColors(c.Request.Context(), ListPersonColorsParams{Queries: r.deps.Database.Queries})
	if err != nil {
		return nil, err
	}
	return result.ByID(), nil
}

// toPersonJSON converts an account for the people list, with its profile
// picture's version when it has one.
func toPersonJSON(person PersonColor) PersonJSON {
	out := PersonJSON{ID: person.ID, Username: person.Username, ColorIndex: person.ColorIndex, ColorChosen: person.Chosen}
	if stat, err := avatarutil.Stat(avatarutil.StatParams{DataDir: storageutil.GetDataDir(), UserID: person.ID}); err == nil && stat.Exists {
		out.AvatarUpdatedAt = stat.UpdatedAt.UnixMilli()
	}
	return out
}

func (r *router) moveEvent(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}
	var req moveRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("the body must be JSON"))
	}
	occurrence, err := parseInstant("occurrenceStart", req.OccurrenceStart)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	start, err := parseInstant("start", req.Start)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	end, err := parseInstant("end", req.End)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	caller := apiutil.OptionalCallerID(c)
	result, err := MoveEvent(c.Request.Context(), MoveEventParams{
		Database:        r.deps.Database,
		ID:              id,
		CallerID:        caller,
		Scope:           req.Scope,
		OccurrenceStart: occurrence,
		Start:           start,
		End:             end,
	})
	if err != nil {
		return eventError(err)
	}
	r.publishEventChanged(id, result.Series.Private)
	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	body := MoveJSON{Series: toEventJSON(result.Series, caller, colors)}
	if result.Created != nil {
		created := toEventJSON(*result.Created, caller, colors)
		body.Created = &created
	}
	return serverutil.Ok().WithData(body)
}

func (r *router) updateEvent(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}
	var req eventRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(bindError(err))
	}
	input, err := toInput(req)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	caller := apiutil.OptionalCallerID(c)
	var result UpdateEventResult
	err = db.InTx(c.Request.Context(), r.deps.Database.Db, func(q db.Querier) error {
		var err error
		result, err = UpdateEvent(c.Request.Context(), UpdateEventParams{
			Queries:             q,
			ID:                  id,
			CallerID:            caller,
			Input:               input,
			ExpectedSyncVersion: req.ExpectedSyncVersion,
		})
		return err
	})
	if err != nil {
		if conflict, ok := errors.AsType[*SyncConflictError](err); ok {
			return r.syncConflictResponse(c, caller, conflict)
		}
		return eventError(err)
	}
	r.publishEventChanged(id, result.Event.Private || result.WasPrivate)
	colors, err := r.personColors(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(toEventJSON(result.Event, caller, colors))
}

func (r *router) updateEventOccurrence(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}
	scope, occurrence, err := parseOccurrenceQuery(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	var req eventRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(bindError(err))
	}
	input, err := toInput(req)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	caller := apiutil.OptionalCallerID(c)
	result, err := UpdateEventOccurrence(c.Request.Context(), UpdateEventOccurrenceParams{
		Database:            r.deps.Database,
		ID:                  id,
		CallerID:            caller,
		Scope:               scope,
		OccurrenceStart:     occurrence,
		Input:               input,
		ExpectedSyncVersion: req.ExpectedSyncVersion,
	})
	if err != nil {
		if conflict, ok := errors.AsType[*SyncConflictError](err); ok {
			return r.syncConflictResponse(c, caller, conflict)
		}
		return eventError(err)
	}
	return r.occurrenceChangeResponse(c, id, result)
}

func parseOccurrenceQuery(c *gin.Context) (string, time.Time, error) {
	scope := c.Query("scope")
	var occurrence time.Time
	if raw := c.Query("occurrenceStart"); raw != "" {
		var err error
		occurrence, err = parseInstant("occurrenceStart", raw)
		if err != nil {
			return "", time.Time{}, err
		}
	}
	return scope, occurrence, nil
}

func (r *router) occurrenceChangeResponse(c *gin.Context, id int64, result OccurrenceChangeResult) *serverutil.Response {
	isPrivate := result.WasPrivate ||
		(result.Series != nil && result.Series.Private) ||
		(result.Created != nil && result.Created.Private)
	r.publishEventChanged(id, isPrivate)
	var body OccurrenceChangeJSON
	if result.Series != nil || result.Created != nil {
		colors, err := r.personColors(c)
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		caller := apiutil.OptionalCallerID(c)
		if result.Series != nil {
			series := toEventJSON(*result.Series, caller, colors)
			body.Series = &series
		}
		if result.Created != nil {
			created := toEventJSON(*result.Created, caller, colors)
			body.Created = &created
		}
	}
	return serverutil.Ok().WithData(body)
}

// errBadFollowBody answers a follow body that is not JSON or has no url.
var errBadFollowBody = errors.New("the body must be JSON with a url")

// errBadCalendarID answers a followed calendar id that is not a number.
var errBadCalendarID = errors.New("calendar id must be a number")

func (r *router) follow(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req followRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errBadFollowBody)
	}
	caller := apiutil.OptionalCallerID(c)
	followed, err := r.deps.Follower.Follow(c.Request.Context(), caller, req.Name, req.URL, req.ColorIndex)
	if err != nil {
		return followError(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(toFollowedJSON(followed, caller))
}

func (r *router) listFollowed(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	list, err := ListFollowedCalendars(c.Request.Context(), r.deps.Database.Queries)
	if err != nil {
		return followError(err)
	}
	caller := apiutil.OptionalCallerID(c)
	out := make([]FollowedCalendarJSON, len(list))
	for i, followed := range list {
		out[i] = toFollowedJSON(followed, caller)
	}
	return serverutil.Ok().WithData(FollowedListJSON{Calendars: out})
}

func (r *router) updateFollowed(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadCalendarID)
	}
	var req followUpdateRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("the body must be JSON"))
	}
	followed, err := r.deps.Follower.UpdateFollowed(c.Request.Context(), id, req.Name, req.ColorIndex)
	if err != nil {
		return followError(err)
	}
	return serverutil.Ok().WithData(toFollowedJSON(followed, apiutil.OptionalCallerID(c)))
}

func (r *router) unfollow(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadCalendarID)
	}
	if err := r.deps.Follower.Unfollow(c.Request.Context(), id); err != nil {
		return followError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// followError answers a followed calendar's error. The domain's own errors
// carry their status and copy, none of which repeats the address; anything
// else is a 500 whose cause is not sent, since a database error could quote
// the address.
func followError(err error) *serverutil.Response {
	if serverutil.HTTPStatusOf(err) != 0 {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.InternalServerError(errors.New("could not save the calendar"))
}
