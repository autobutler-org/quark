package calendar

import (
	"context"
	"fmt"
	"net/http"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// PersonColor is an account an event can name, with its calendar color
// (#4838): the one it chose, or, until it chooses, the one its place in the
// order accounts were made gives it.
type PersonColor struct {
	ID       int64
	Username string
	// Active is false for a disabled account, which events may still name
	// but which is not offered for new ones.
	Active bool
	// ColorIndex is 0 to ColorCount-1.
	ColorIndex int
	// Chosen is true when the account picked ColorIndex itself.
	Chosen bool
}

// ListPersonColorsParams reads every account's calendar color.
type ListPersonColorsParams struct {
	Queries db.Querier
}

// ListPersonColorsResult is every account an event can name, oldest first.
type ListPersonColorsResult struct {
	People []PersonColor
}

// ByID maps each account to its calendar color.
func (r ListPersonColorsResult) ByID() map[int64]int {
	colors := make(map[int64]int, len(r.People))
	for _, person := range r.People {
		colors[person.ID] = person.ColorIndex
	}
	return colors
}

// ListPersonColors returns every account that is not pending with its
// calendar color. An account that never chose takes the colors in turn, in
// the order accounts were made, so the first six get six different colors and
// a larger household shares them; a stored color out of range counts as
// never chosen.
func ListPersonColors(ctx context.Context, params ListPersonColorsParams) (ListPersonColorsResult, error) {
	rows, err := params.Queries.ListCalendarPersonColors(ctx)
	if err != nil {
		return ListPersonColorsResult{}, fmt.Errorf("list calendar colors: %w", err)
	}
	people := make([]PersonColor, 0, len(rows))
	for i, row := range rows {
		person := PersonColor{ID: row.ID, Username: row.Username, Active: row.Status == "active", ColorIndex: i % ColorCount}
		if row.CalendarColor >= 0 && row.CalendarColor < ColorCount {
			person.ColorIndex, person.Chosen = int(row.CalendarColor), true
		}
		people = append(people, person)
	}
	return ListPersonColorsResult{People: people}, nil
}

// DisplayColor is the color the event is drawn in, given each account's
// calendar color: the one someone gave it, or under Automatic the color of
// the one person it is for. An event naming nobody is its creator's. Nil is
// the household's neutral color: an event for several people or for
// everyone, or for an account that is gone.
func (e Event) DisplayColor(colors map[int64]int) *int {
	if e.ColorIndex != nil || e.Household {
		return e.ColorIndex
	}
	person := e.OwnerID
	switch len(e.People) {
	case 0:
	case 1:
		person = e.People[0].ID
	default:
		return nil
	}
	if color, ok := colors[person]; ok {
		return &color
	}
	return nil
}

// ErrPersonNotFound answers a color change for an account that does not exist
// or is still pending.
var ErrPersonNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no such person")

// ErrColorNotYours refuses a color change for another account by someone who
// is not an admin.
var ErrColorNotYours error = serverutil.NewHttpError(http.StatusForbidden, "only an admin can change someone else's calendar color")

// SetPersonColorParams changes one account's calendar color.
type SetPersonColorParams struct {
	Queries  db.Querier
	Username string
	// ColorIndex is 0 to ColorCount-1.
	ColorIndex int
	// CallerID is the account asking; CallerIsAdmin lets it change anyone's.
	CallerID      int64
	CallerIsAdmin bool
}

// SetPersonColorResult is the account with its new color.
type SetPersonColorResult struct {
	Person PersonColor
}

// SetPersonColor stores an account's calendar color in its settings
// (calendarColor in /settings/me). A caller may change its own; an admin may
// change anyone's.
func SetPersonColor(ctx context.Context, params SetPersonColorParams) (SetPersonColorResult, error) {
	if params.ColorIndex < 0 || params.ColorIndex >= ColorCount {
		return SetPersonColorResult{}, ErrInvalidCalendarColor
	}
	people, err := ListPersonColors(ctx, ListPersonColorsParams{Queries: params.Queries})
	if err != nil {
		return SetPersonColorResult{}, err
	}
	var target *PersonColor
	for i := range people.People {
		if people.People[i].Username == params.Username {
			target = &people.People[i]
		}
	}
	if target == nil {
		return SetPersonColorResult{}, ErrPersonNotFound
	}
	if target.ID != params.CallerID && !params.CallerIsAdmin {
		return SetPersonColorResult{}, ErrColorNotYours
	}
	loaded, err := usersettingsutil.Load(ctx, usersettingsutil.LoadParams{Queries: params.Queries, UserID: target.ID})
	if err != nil {
		return SetPersonColorResult{}, err
	}
	settings := loaded.Settings
	color := params.ColorIndex
	settings.CalendarColor = &color
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{Queries: params.Queries, UserID: target.ID, Settings: settings}); err != nil {
		return SetPersonColorResult{}, fmt.Errorf("save calendar color: %w", err)
	}
	target.ColorIndex, target.Chosen = color, true
	return SetPersonColorResult{Person: *target}, nil
}
