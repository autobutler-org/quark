package calendar

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
	"net/http"
	"net/url"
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
	if err != nil {
		return eventError(err)
	}
	r.publishChanged(result.Event.ID)
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(toEventJSON(result.Event, caller))
}

func (r *router) deleteEvent(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}

	if err := DeleteEvent(c.Request.Context(), DeleteEventParams{
		Queries: r.deps.Database.Queries,
		ID:      id,
	}); err != nil {
		return eventError(err)
	}
	r.publishChanged(id)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) exportICal(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	c.Header("Content-Type", "text/calendar; charset=utf-8")
	c.Header("Content-Disposition", `attachment; filename="quark.ics"`)
	_, err := ExportICal(c.Request.Context(), ExportICalParams{
		Queries: r.deps.Database.Queries,
		Writer:  c.Writer,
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

	result, err := GetEvent(c.Request.Context(), GetEventParams{
		Queries: r.deps.Database.Queries,
		ID:      id,
	})
	if err != nil {
		return eventError(err)
	}
	return serverutil.Ok().WithData(toEventJSON(result.Event, apiutil.OptionalCallerID(c)))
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
		url.URL{Scheme: scheme, Host: c.Request.Host, Path: "/api/v0/calendar/ical"})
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
	return serverutil.Ok().WithData(ImportICalJSON(result))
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

	result, err := ListEvents(c.Request.Context(), ListEventsParams{
		Queries: r.deps.Database.Queries,
		From:    from,
		To:      to,
	})
	if err != nil {
		return eventError(err)
	}

	caller := apiutil.OptionalCallerID(c)
	display := apiutil.IsDisplaySession(c)
	events := make([]EventJSON, 0, len(result.Events))
	for _, e := range result.Events {
		event := toEventJSON(e, caller)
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

func (r *router) listPeople(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	rows, err := r.deps.Database.Queries.ListActiveUsers(c.Request.Context())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	dataDir := storageutil.GetDataDir()
	people := make([]PersonJSON, 0, len(rows))
	for _, row := range rows {
		person := PersonJSON{ID: row.ID, Username: row.Username}
		if stat, err := avatarutil.Stat(avatarutil.StatParams{DataDir: dataDir, UserID: row.ID}); err == nil && stat.Exists {
			person.AvatarUpdatedAt = stat.UpdatedAt.UnixMilli()
		}
		people = append(people, person)
	}
	return serverutil.Ok().WithData(PeopleJSON{People: people})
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

	result, err := MoveEvent(c.Request.Context(), MoveEventParams{
		Database:        r.deps.Database,
		ID:              id,
		Scope:           req.Scope,
		OccurrenceStart: occurrence,
		Start:           start,
		End:             end,
	})
	if err != nil {
		return eventError(err)
	}
	r.publishChanged(id)
	caller := apiutil.OptionalCallerID(c)
	body := MoveJSON{Series: toEventJSON(result.Series, caller)}
	if result.Created != nil {
		created := toEventJSON(*result.Created, caller)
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

	var result UpdateEventResult
	err = db.InTx(c.Request.Context(), r.deps.Database.Db, func(q db.Querier) error {
		var err error
		result, err = UpdateEvent(c.Request.Context(), UpdateEventParams{Queries: q, ID: id, Input: input})
		return err
	})
	if err != nil {
		return eventError(err)
	}
	r.publishChanged(id)
	return serverutil.Ok().WithData(toEventJSON(result.Event, apiutil.OptionalCallerID(c)))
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
