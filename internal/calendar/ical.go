package calendar

import (
	"bufio"
	"context"
	"database/sql"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"io"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// The iCalendar date and date-time forms (RFC 5545 §3.3.4, §3.3.5).
const (
	icalDate  = "20060102"
	icalLocal = "20060102T150405"
	icalUTC   = "20060102T150405Z"
)

// maxICalCount is the largest COUNT read as an end date; a longer series is
// read as repeating forever rather than stepped occurrence by occurrence.
const maxICalCount = 10000

// icalProperty is one content line's parameters, names upper-cased, and its
// raw value.
type icalProperty struct {
	params map[string]string
	value  string
}

// icalEvent is one VEVENT read as an event. ok is false for one skipped;
// cancelled says the file marks it STATUS:CANCELLED.
type icalEvent struct {
	uid          string
	recurrenceID *time.Time
	sequence     int
	input        EventInput
	ok           bool
	cancelled    bool
}

// icalText escapes a TEXT value (RFC 5545 §3.3.11).
var icalText = strings.NewReplacer(`\`, `\\`, ";", `\;`, ",", `\,`, "\r\n", `\n`, "\n", `\n`)

// icalUntext undoes icalText.
var icalUntext = strings.NewReplacer(`\\`, `\`, `\n`, "\n", `\N`, "\n", `\,`, ",", `\;`, ";")

// writeICal writes the calendar named name, holding rows, to out.
func writeICal(out io.Writer, name string, rows []db.ListCalendarEventsRow) error {
	w := bufio.NewWriter(out)
	for _, line := range []string{
		"BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Quark//Calendar//EN", "CALSCALE:GREGORIAN",
		"METHOD:PUBLISH", "X-WR-CALNAME:" + icalText.Replace(name),
	} {
		writeICalLine(w, line)
	}
	events := make([]Event, len(rows))
	masters := map[string]Event{}
	for i, row := range rows {
		event, err := fromRow(row.CalendarEvent, row.OwnerName, row.People)
		if err != nil {
			return err
		}
		events[i] = event
		if event.ICalUID != "" && event.ICalRecurrenceID == nil {
			masters[event.ICalUID] = event
		}
	}
	// A changed occurrence goes back out under its series' UID with its
	// RECURRENCE-ID, and the series lists its start as replaced rather than
	// skipped. One whose series is gone has no series to replace a start of.
	overridden := map[string][]time.Time{}
	for _, event := range events {
		if _, ok := masters[event.ICalUID]; ok && event.ICalRecurrenceID != nil {
			overridden[event.ICalUID] = append(overridden[event.ICalUID], *event.ICalRecurrenceID)
		}
	}
	for _, event := range events {
		var lines []string
		master, ok := masters[event.ICalUID]
		switch {
		case event.ICalRecurrenceID == nil:
			event.ExcludedStarts = slices.DeleteFunc(event.ExcludedStarts, func(start time.Time) bool {
				return slices.ContainsFunc(overridden[event.ICalUID], start.Equal)
			})
			lines = eventICalLines(event)
		case ok:
			lines = eventICalLines(event)
			lines = slices.Insert(lines, 2, icalTime("RECURRENCE-ID", master, *event.ICalRecurrenceID))
		default:
			event.ICalUID = ""
			lines = eventICalLines(event)
		}
		for _, line := range lines {
			writeICalLine(w, line)
		}
	}
	writeICalLine(w, "END:VCALENDAR")
	// bufio keeps the first write error, so Flush reports it.
	return w.Flush()
}

// writeICalLine writes line ending in CRLF, folded at 75 octets without
// splitting a UTF-8 sequence; each continuation begins with a space. A write
// error is left to w, which keeps it for writeICal's Flush.
func writeICalLine(w *bufio.Writer, line string) {
	for limit := 75; len(line) > limit; limit = 74 {
		n := limit
		for !utf8.RuneStart(line[n]) {
			n--
		}
		_, _ = w.WriteString(line[:n] + "\r\n ")
		line = line[n:]
	}
	_, _ = w.WriteString(line + "\r\n")
}

// eventICalLines is e as a VEVENT, under the UID it was imported with or,
// made in Quark, one of Quark's. The UID is the second line. An imported UID
// is written as read: it came off a content line, so it holds no line break.
func eventICalLines(e Event) []string {
	uid := fmt.Sprintf("quark-event-%d@quark", e.ID)
	if e.ICalUID != "" {
		uid = e.ICalUID
	}
	lines := []string{
		"BEGIN:VEVENT",
		"UID:" + uid,
		"DTSTAMP:" + e.UpdatedAt.UTC().Format(icalUTC),
		"CREATED:" + e.CreatedAt.UTC().Format(icalUTC),
		"LAST-MODIFIED:" + e.UpdatedAt.UTC().Format(icalUTC),
		icalTime("DTSTART", e, e.Start),
		icalTime("DTEND", e, e.End),
		"SUMMARY:" + icalText.Replace(e.Title),
	}
	if e.Notes != "" {
		lines = append(lines, "DESCRIPTION:"+icalText.Replace(e.Notes))
	}
	if e.Location != "" {
		lines = append(lines, "LOCATION:"+icalText.Replace(e.Location))
	}
	if e.Repeat != RepeatNone {
		rule := "RRULE:FREQ=" + strings.ToUpper(string(e.Repeat))
		if u := e.RepeatUntil; u != nil && e.AllDay {
			rule += ";UNTIL=" + u.Format(icalDate)
		} else if u != nil {
			// With a TZID on DTSTART, UNTIL must be UTC: the end of the
			// last date in the event's zone.
			rule += ";UNTIL=" + time.Date(u.Year(), u.Month(), u.Day(), 23, 59, 59, 0, eventZone(e.TimeZone)).UTC().Format(icalUTC)
		}
		lines = append(lines, rule)
	}
	for _, start := range e.ExcludedStarts {
		lines = append(lines, icalTime("EXDATE", e, start))
	}
	if m := e.ReminderMinutes; m != nil {
		lines = append(lines, "BEGIN:VALARM", "ACTION:DISPLAY", icalTrigger(*m),
			"DESCRIPTION:"+icalText.Replace(e.Title), "END:VALARM")
	}
	return append(lines, "END:VEVENT")
}

// icalTrigger is a TRIGGER minutes before the start (RFC 5545 §3.8.6.3). An
// all-day event's start is midnight on its date, so a negative reminder, one
// on the day itself, is a trigger that many minutes after it: -540 is 9 AM
// that day in whatever zone the reading app shows the date.
func icalTrigger(minutes int) string {
	if minutes < 0 {
		return fmt.Sprintf("TRIGGER:PT%dM", -minutes)
	}
	return fmt.Sprintf("TRIGGER:-PT%dM", minutes)
}

// icalTime is the property name for t in e's form: a date for an all-day
// event, wall-clock time with a TZID for a timed one in a known zone, else
// UTC. No VTIMEZONE is written: Apple Calendar, Google Calendar and
// Thunderbird resolve an IANA TZID themselves.
func icalTime(name string, e Event, t time.Time) string {
	switch {
	case e.AllDay:
		return name + ";VALUE=DATE:" + t.UTC().Format(icalDate)
	case e.TimeZone != "" && isIANAZone(e.TimeZone):
		return name + ";TZID=" + e.TimeZone + ":" + t.In(eventZone(e.TimeZone)).Format(icalLocal)
	default:
		return name + ":" + t.UTC().Format(icalUTC)
	}
}

// icalCalendar is a parsed iCalendar: its events, and the calendar-level
// properties a followed calendar uses (#4882).
type icalCalendar struct {
	events []icalEvent
	// name is X-WR-CALNAME, or empty.
	name string
	// refresh is how often the calendar asks to be read again
	// (REFRESH-INTERVAL, RFC 7986, or X-PUBLISHED-TTL), or zero.
	refresh time.Duration
}

// parseICal reads the VEVENTs of the iCalendar on r. Components nested in a
// VEVENT, a VALARM say, and everything outside one but X-WR-TIMEZONE are
// ignored.
func parseICal(r io.Reader) ([]icalEvent, error) {
	parsed, err := parseICalCalendar(r)
	return parsed.events, err
}

// parseICalCalendar is parseICal plus the calendar's name and refresh
// interval. It reads r line by line as it arrives.
func parseICalCalendar(r io.Reader) (icalCalendar, error) {
	var stack []string
	var raws []map[string][]icalProperty
	var parsed icalCalendar
	calendarZone := ""
	seen := false
	handle := func(line string) {
		name, prop, ok := parseContentLine(line)
		switch {
		case !ok:
		case name == "BEGIN":
			component := strings.ToUpper(prop.value)
			stack = append(stack, component)
			seen = seen || component == "VCALENDAR"
			if component == "VEVENT" && len(stack) == 2 {
				raws = append(raws, map[string][]icalProperty{})
			}
		case name == "END":
			stack = stack[:max(len(stack)-1, 0)]
		case len(stack) == 2 && stack[1] == "VEVENT":
			raws[len(raws)-1][name] = append(raws[len(raws)-1][name], prop)
		case len(stack) == 1 && name == "X-WR-TIMEZONE":
			calendarZone = prop.value
		case len(stack) == 1 && name == "X-WR-CALNAME":
			parsed.name = icalUntext.Replace(prop.value)
		case len(stack) == 1 && (name == "REFRESH-INTERVAL" || name == "X-PUBLISHED-TTL"):
			if d, ok := parseICalDuration(prop.value); ok {
				parsed.refresh = d
			}
		}
	}

	br := bufio.NewReader(r)
	var current strings.Builder
	for {
		line, err := br.ReadString('\n')
		line = strings.TrimRight(line, "\r\n")
		if line != "" && (line[0] == ' ' || line[0] == '\t') {
			current.WriteString(line[1:])
		} else {
			handle(current.String())
			current.Reset()
			current.WriteString(line)
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return icalCalendar{}, fmt.Errorf("read iCalendar: %w", err)
		}
	}
	handle(current.String())
	if !seen {
		return icalCalendar{}, ErrInvalidICal
	}

	if !isIANAZone(calendarZone) {
		calendarZone = ""
	}
	// A file can carry an event more than once, revised: the highest
	// SEQUENCE is the current copy, and of equals the later one.
	events := make([]icalEvent, 0, len(raws))
	at := map[string]int{}
	for _, raw := range raws {
		event := toICalEvent(raw, calendarZone)
		key, ok := event.key()
		if i, seen := at[key]; ok && seen {
			if event.sequence >= events[i].sequence {
				events[i] = event
			}
			continue
		}
		if ok {
			at[key] = len(events)
		}
		events = append(events, event)
	}
	masters := map[string]int{}
	for i, e := range events {
		if e.recurrenceID == nil && e.uid != "" {
			masters[e.uid] = i
		}
	}
	// A modified occurrence replaces its start in the series.
	for _, e := range events {
		if i, ok := masters[e.uid]; ok && e.recurrenceID != nil {
			events[i].input.ExcludedStarts = append(events[i].input.ExcludedStarts, *e.recurrenceID)
		}
	}
	parsed.events = events
	return parsed, nil
}

// key is e's identity on its calendar, stored as external_uid in the form a
// followed calendar's refresh uses (externalUID): its UID, plus the
// occurrence it replaces for a changed occurrence. False when it has no UID.
func (e icalEvent) key() (string, bool) {
	if strings.TrimSpace(e.uid) == "" {
		return "", false
	}
	return externalUID(e, EventInput{}), true
}

// splitExternalUID reads a stored external_uid back as the event's UID and,
// for a changed occurrence, the occurrence it replaces. A hashed key, made
// for an event with no UID or one too long to keep, is no UID.
func splitExternalUID(key string) (string, *time.Time) {
	if key == "" || strings.HasPrefix(key, "hash:") {
		return "", nil
	}
	if i := strings.LastIndexByte(key, '|'); i > 0 {
		if t, err := time.Parse(storedTimeLayout, key[i+1:]); err == nil {
			return key[:i], &t
		}
	}
	return key, nil
}

// parseContentLine splits NAME;PARAM=VALUE...:VALUE, where a parameter value
// may be double-quoted.
func parseContentLine(line string) (string, icalProperty, bool) {
	var fields []string
	quoted, from := false, 0
	for i := 0; i < len(line); i++ {
		switch c := line[i]; {
		case c == '"':
			quoted = !quoted
		case quoted:
		case c == ';':
			fields = append(fields, line[from:i])
			from = i + 1
		case c == ':':
			fields = append(fields, line[from:i])
			prop := icalProperty{params: map[string]string{}, value: line[i+1:]}
			for _, field := range fields[1:] {
				key, value, _ := strings.Cut(field, "=")
				prop.params[strings.ToUpper(key)] = strings.Trim(value, `"`)
			}
			return strings.ToUpper(fields[0]), prop, true
		}
	}
	return "", icalProperty{}, false
}

// toICalEvent reads one VEVENT's properties. calendarZone is X-WR-TIMEZONE,
// or empty, and places a floating time.
func toICalEvent(props map[string][]icalProperty, calendarZone string) icalEvent {
	first := func(name string) (icalProperty, bool) {
		if p := props[name]; len(p) > 0 {
			return p[0], true
		}
		return icalProperty{}, false
	}
	text := func(name string, limit int) string {
		p, _ := first(name)
		return truncateRunes(icalUntext.Replace(p.value), limit)
	}
	fallback := eventZone(calendarZone)
	uid, _ := first("UID")
	event := icalEvent{uid: uid.value}
	if p, ok := first("RECURRENCE-ID"); ok {
		if t, _, err := parseICalTime(p, fallback); err == nil {
			event.recurrenceID = &t
		}
	}
	if p, ok := first("SEQUENCE"); ok {
		event.sequence, _ = strconv.Atoi(strings.TrimSpace(p.value))
	}
	status, _ := first("STATUS")
	event.cancelled = strings.EqualFold(strings.TrimSpace(status.value), "CANCELLED")
	dtstart, hasStart := first("DTSTART")
	if !hasStart || event.cancelled {
		return event
	}
	start, allDay, err := parseICalTime(dtstart, fallback)
	if err != nil {
		return event
	}
	zoneName := calendarZone
	if tz := dtstart.params["TZID"]; tz != "" && isIANAZone(tz) {
		zoneName = tz
	}

	// An all-day event lasts a day unless it says otherwise; a timed one
	// with no length ends as it starts, which validate refuses.
	end := start
	if allDay {
		end = start.AddDate(0, 0, 1)
	}
	if p, ok := first("DTEND"); ok {
		if t, _, err := parseICalTime(p, fallback); err == nil {
			end = t
		}
	} else if p, ok := first("DURATION"); ok {
		if d, ok := parseICalDuration(p.value); ok {
			end = start.Add(d)
		}
	}

	input := EventInput{
		Title:    text("SUMMARY", MaxTitleLength),
		Notes:    text("DESCRIPTION", MaxNotesLength),
		Location: text("LOCATION", MaxLocationLength),
		Start:    start,
		End:      end,
		AllDay:   allDay,
		TimeZone: zoneName,
		Repeat:   RepeatNone,
	}
	if p, ok := first("RRULE"); ok && event.recurrenceID == nil {
		zone := eventZone(zoneName)
		firstStart := start.In(zone)
		if allDay {
			firstStart = time.Date(start.Year(), start.Month(), start.Day(), 0, 0, 0, 0, zone)
		}
		repeat, until, ok := parseRRule(p.value, firstStart)
		if !ok {
			return event
		}
		input.Repeat, input.RepeatUntil = repeat, until
	}
	for _, p := range props["EXDATE"] {
		for _, value := range strings.Split(p.value, ",") {
			if t, _, err := parseICalTime(icalProperty{params: p.params, value: value}, fallback); err == nil {
				input.ExcludedStarts = append(input.ExcludedStarts, t)
			}
		}
	}
	event.input, event.ok = input, true
	return event
}

// parseICalTime reads a DATE or DATE-TIME value. A date is its midnight UTC
// and true; a time ending in Z is UTC; one with a TZID the zone database
// knows is in that zone; anything else is in fallback.
func parseICalTime(p icalProperty, fallback *time.Location) (time.Time, bool, error) {
	value := strings.TrimSpace(p.value)
	if strings.EqualFold(p.params["VALUE"], "DATE") || len(value) == len(icalDate) {
		t, err := time.Parse(icalDate, value)
		return t, true, err
	}
	if strings.HasSuffix(value, "Z") {
		t, err := time.Parse(icalUTC, value)
		return t, false, err
	}
	zone := fallback
	if tz := p.params["TZID"]; tz != "" && isIANAZone(tz) {
		zone = eventZone(tz)
	}
	t, err := time.ParseInLocation(icalLocal, value, zone)
	return t.UTC(), false, err
}

// parseICalDuration reads a positive DURATION: P[n]W, P[n]D and T[n]H[n]M[n]S.
func parseICalDuration(value string) (time.Duration, bool) {
	rest, ok := strings.CutPrefix(strings.TrimPrefix(strings.ToUpper(value), "+"), "P")
	if !ok || rest == "" {
		return 0, false
	}
	var d time.Duration
	n, digits, inTime := 0, false, false
	for i := 0; i < len(rest); i++ {
		c := rest[i]
		var unit time.Duration
		switch {
		case c >= '0' && c <= '9':
			n, digits = n*10+int(c-'0'), true
			continue
		case c == 'T':
			inTime = true
			continue
		case !inTime && c == 'W':
			unit = 7 * 24 * time.Hour
		case !inTime && c == 'D':
			unit = 24 * time.Hour
		case inTime && c == 'H':
			unit = time.Hour
		case inTime && c == 'M':
			unit = time.Minute
		case inTime && c == 'S':
			unit = time.Second
		default:
			return 0, false
		}
		if !digits {
			return 0, false
		}
		d += time.Duration(n) * unit
		n, digits = 0, false
	}
	return d, !digits && d > 0
}

// parseRRule maps an RRULE onto a preset, and its UNTIL or COUNT onto the
// last date, for the series whose first occurrence starts at first, in the
// event's zone. A rule the presets cannot express is false.
func parseRRule(rule string, first time.Time) (Repeat, *time.Time, bool) {
	parts := map[string]string{}
	for _, part := range strings.Split(strings.ToUpper(rule), ";") {
		key, value, _ := strings.Cut(part, "=")
		parts[key] = value
	}
	repeat := map[string]Repeat{"DAILY": RepeatDaily, "WEEKLY": RepeatWeekly, "MONTHLY": RepeatMonthly}[parts["FREQ"]]
	if repeat == "" {
		return "", nil, false
	}
	weekday := strings.ToUpper(first.Weekday().String()[:2])
	for key, value := range parts {
		switch {
		case key == "FREQ", key == "WKST", key == "UNTIL", key == "COUNT":
		case key == "INTERVAL" && value == "1":
		case key == "BYDAY" && repeat == RepeatWeekly && value == weekday:
		case key == "BYMONTHDAY" && repeat == RepeatMonthly && value == strconv.Itoa(first.Day()):
		default:
			return "", nil, false
		}
	}
	zone := first.Location()
	if value, ok := parts["UNTIL"]; ok {
		t, isDate, err := parseICalTime(icalProperty{value: value}, zone)
		if err != nil {
			return "", nil, false
		}
		if !isDate {
			t = calendarDate(t, zone)
		}
		return repeat, &t, true
	}
	if value, ok := parts["COUNT"]; ok {
		count, err := strconv.Atoi(value)
		if err != nil || count < 1 {
			return "", nil, false
		}
		if count > maxICalCount {
			return repeat, nil, true
		}
		// COUNT counts occurrences that exist: a monthly series skips a
		// month without its day.
		for k := 0; ; k++ {
			if start, exists := occurrenceStart(repeat, first, k); exists {
				if count--; count == 0 {
					last := calendarDate(start, zone)
					return repeat, &last, true
				}
			}
		}
	}
	return repeat, nil, true
}

// truncateRunes cuts s to at most limit runes.
func truncateRunes(s string, limit int) string {
	if runes := []rune(s); len(runes) > limit {
		return string(runes[:limit])
	}
	return s
}

// icalContent is what an import writes of an event, compared to tell an
// update from an event already as the file has it.
type icalContent struct {
	title, notes, location, startsAt, endsAt, timeZone, repeat string
	allDay                                                     int64
	repeatUntil, excludedStarts                                sql.NullString
}

// icalStored is an event already on the calendar, as an import sees it.
type icalStored struct {
	id      int64
	key     string
	content icalContent
}

// legacyKey is how an event without a UID is matched: its title, start, end
// and all-day flag.
type legacyKey struct {
	title, start, end string
	allDay            int64
}

// storeICalEvents stores the parsed events on the default calendar. An event
// whose key is on the calendar is updated or, cancelled, deleted; one with no
// key match that matches an event without a UID by legacyKey is that event;
// the rest are added. The ones parseICal or validate refused are skipped. A
// stored changed occurrence of a series in the file that the file does not
// carry is deleted.
func storeICalEvents(ctx context.Context, q db.Querier, events []icalEvent, createdBy int64) (ImportICalResult, error) {
	var result ImportICalResult
	calendar, err := q.GetDefaultCalendar(ctx)
	if err != nil {
		return result, err
	}
	rows, err := q.ListCalendarEvents(ctx, calendar.ID)
	if err != nil {
		return result, err
	}
	byKey := map[string]icalStored{}
	byLegacy := map[legacyKey]icalStored{}
	remember := func(stored icalStored) {
		if stored.key != "" {
			byKey[stored.key] = stored
			return
		}
		c := stored.content
		byLegacy[legacyKey{c.title, c.startsAt, c.endsAt, c.allDay}] = stored
	}
	for _, row := range rows {
		e := row.CalendarEvent
		remember(icalStored{
			id:  e.ID,
			key: e.ExternalUid,
			content: icalContent{
				title: e.Title, notes: e.Notes, location: e.Location, startsAt: e.StartsAt, endsAt: e.EndsAt,
				timeZone: e.TimeZone, repeat: e.Repeat, allDay: e.AllDay, repeatUntil: e.RepeatUntil,
				excludedStarts: e.ExcludedStarts,
			},
		})
	}

	inFile := map[string]bool{}
	series := map[string]bool{}
	for _, event := range events {
		key, hasKey := event.key()
		if hasKey {
			inFile[key] = true
			uid := strings.TrimSpace(event.uid)
			series[uid] = series[uid] || event.recurrenceID == nil
		}
		stored, found := byKey[key]
		found = found && hasKey
		if event.cancelled && found {
			if _, err := q.DeleteCalendarEvent(ctx, stored.id); err != nil {
				return result, err
			}
			delete(byKey, key)
			result.Removed++
			continue
		}
		input, err := validate(event.input)
		if !event.ok || err != nil {
			result.Skipped++
			continue
		}
		insert := createParams(calendar.ID, input)
		insert.ExternalUid = key
		content := icalContent{
			title: insert.Title, notes: insert.Notes, location: insert.Location, startsAt: insert.StartsAt,
			endsAt: insert.EndsAt, timeZone: insert.TimeZone, repeat: insert.Repeat, allDay: insert.AllDay,
			repeatUntil: insert.RepeatUntil, excludedStarts: insert.ExcludedStarts,
		}
		legacy := legacyKey{insert.Title, insert.StartsAt, insert.EndsAt, insert.AllDay}
		if !found {
			stored, found = byLegacy[legacy]
			if found && hasKey {
				delete(byLegacy, legacy)
			}
		}

		switch {
		case !found:
			if createdBy != 0 {
				insert.CreatedBy = sql.NullInt64{Int64: createdBy, Valid: true}
			}
			created, err := q.CreateCalendarEvent(ctx, insert)
			if err != nil {
				return result, err
			}
			stored.id = created.ID
			result.Imported++
		case stored.key == key && stored.content == content:
			result.Unchanged++
			continue
		default:
			if err := q.UpdateCalendarEventFromICal(ctx, db.UpdateCalendarEventFromICalParams{
				ID: stored.id, Title: insert.Title, Notes: insert.Notes, Location: insert.Location,
				StartsAt: insert.StartsAt, EndsAt: insert.EndsAt, AllDay: insert.AllDay, TimeZone: insert.TimeZone,
				Repeat: insert.Repeat, RepeatUntil: insert.RepeatUntil, ExcludedStarts: insert.ExcludedStarts,
				ExternalUid: key,
			}); err != nil {
				return result, err
			}
			// Taking a UID alone leaves the event as it was.
			if stored.content == content {
				result.Unchanged++
			} else {
				result.Updated++
			}
		}
		// A file that repeats an event stores it once too.
		remember(icalStored{id: stored.id, key: key, content: content})
	}
	// A file that carries a series carries all its changed occurrences: one
	// stored that the file no longer has, say because the series moved and
	// its RECURRENCE-IDs with it, is gone.
	for key, stored := range byKey {
		uid, recurrenceID := splitExternalUID(key)
		if recurrenceID == nil || !series[uid] || inFile[key] {
			continue
		}
		if _, err := q.DeleteCalendarEvent(ctx, stored.id); err != nil {
			return result, err
		}
		result.Removed++
	}
	return result, nil
}
