package audit_test

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
)

var noon = time.Date(2026, 12, 24, 12, 0, 0, 0, time.UTC)

// accounts is a database with an admin, alex, and a member, mom.
func accounts(t *testing.T) (database *db.DatabaseSqlc, alex, mom audit.Account) {
	t.Helper()
	database = dbtest.NewDB(t)
	alex = audit.Account{ID: testkit.CreateUser(t, database, "alex").ID, Username: "alex"}
	mom = audit.Account{ID: testkit.CreateUser(t, database, "mom").ID, Username: "mom"}
	return database, alex, mom
}

func appendEntry(t *testing.T, queries db.Querier, entry audit.Entry) int64 {
	t.Helper()
	id, err := audit.Append(context.Background(), queries, entry)
	if err != nil {
		t.Fatalf("Append(%+v): %v", entry, err)
	}
	return id
}

// TestAppendAndList checks an event comes back as it was written, that an
// account lists only what was done to it while the admin list has everything,
// and that both page newest first by id.
func TestAppendAndList(t *testing.T) {
	database, alex, mom := accounts(t)
	queries := database.Queries
	ctx := context.Background()

	if events, err := audit.List(ctx, queries, audit.ListParams{}); err != nil || events == nil || len(events) != 0 {
		t.Fatalf("List on an empty log = %#v, %v; want an empty slice", events, err)
	}

	first := appendEntry(t, queries, audit.Entry{
		Actor: alex, Target: mom, Action: audit.ActionAccountDisabled, Scope: "users/mom", Reason: "asked to",
		Metadata: map[string]any{"fileCount": 12}, OccurredAt: noon,
	})
	second := appendEntry(t, queries, audit.Entry{Actor: alex, Target: alex, Action: audit.ActionPasswordChanged})
	third := appendEntry(t, queries, audit.Entry{Actor: alex, Target: mom, Action: audit.ActionAccountEnabled})
	// Nobody as actor or target is the Quark itself.
	fourth := appendEntry(t, queries, audit.Entry{Action: "quark.reset"})

	all, err := audit.List(ctx, queries, audit.ListParams{})
	if err != nil {
		t.Fatal(err)
	}
	if got := ids(all); len(got) != 4 || got[0] != fourth || got[3] != first {
		t.Fatalf("List ids = %v, want newest first from %d to %d", got, fourth, first)
	}
	got := all[3]
	if got.Actor != alex || got.Target != mom || got.Action != audit.ActionAccountDisabled || got.Scope != "users/mom" ||
		got.Reason != "asked to" || !got.OccurredAt.Equal(noon) || got.Metadata["fileCount"] != float64(12) {
		t.Errorf("first event = %+v", got)
	}
	if all[0].Actor != (audit.Account{}) || all[0].Target != (audit.Account{}) || all[0].Metadata == nil {
		t.Errorf("event with no accounts = %+v, want zero accounts and empty metadata", all[0])
	}

	moms, err := audit.ListForAccount(ctx, queries, mom.ID, audit.ListParams{})
	if err != nil {
		t.Fatal(err)
	}
	if got := ids(moms); len(got) != 2 || got[0] != third || got[1] != first {
		t.Errorf("mom's events = %v, want [%d %d]", got, third, first)
	}

	page, err := audit.List(ctx, queries, audit.ListParams{Limit: 2})
	if err != nil {
		t.Fatal(err)
	}
	next, err := audit.List(ctx, queries, audit.ListParams{Limit: 2, BeforeID: page[len(page)-1].ID})
	if err != nil {
		t.Fatal(err)
	}
	if got := append(ids(page), ids(next)...); len(got) != 4 || got[1] != third || got[2] != second {
		t.Errorf("two pages of two = %v, want all four in order", got)
	}
	older, err := audit.ListForAccount(ctx, queries, mom.ID, audit.ListParams{BeforeID: third})
	if err != nil {
		t.Fatal(err)
	}
	if got := ids(older); len(got) != 1 || got[0] != first {
		t.Errorf("mom's events before %d = %v, want [%d]", third, got, first)
	}
}

// TestAppend_Refusals checks an entry with no action or too long a reason is
// refused and writes nothing.
func TestAppend_Refusals(t *testing.T) {
	database, alex, mom := accounts(t)
	ctx := context.Background()
	if _, err := audit.Append(ctx, database.Queries, audit.Entry{Actor: alex, Target: mom}); !errors.Is(err, audit.ErrActionRequired) {
		t.Errorf("no action = %v, want ErrActionRequired", err)
	}
	long := strings.Repeat("é", audit.MaxReasonLength+1)
	if _, err := audit.Append(ctx, database.Queries, audit.Entry{Actor: alex, Target: mom, Action: "x.y", Reason: long}); !errors.Is(err, audit.ErrReasonTooLong) {
		t.Errorf("long reason = %v, want ErrReasonTooLong", err)
	}
	appendEntry(t, database.Queries, audit.Entry{Actor: alex, Target: mom, Action: "x.y", Reason: long[:len(long)-len("é")]})
	if events, _ := audit.List(ctx, database.Queries, audit.ListParams{}); len(events) != 1 {
		t.Errorf("log holds %d events, want only the one with a reason at the limit", len(events))
	}
	// Log swallows the refusal: the action it describes already happened.
	audit.Log(ctx, database.Queries, audit.Entry{})
}

// TestEventsOutliveTheirAccounts checks deleting an account keeps the events
// that name it, by the username they recorded.
func TestEventsOutliveTheirAccounts(t *testing.T) {
	database, alex, mom := accounts(t)
	ctx := context.Background()
	appendEntry(t, database.Queries, audit.Entry{Actor: alex, Target: mom, Action: audit.ActionAccountDisabled})
	appendEntry(t, database.Queries, audit.Entry{Actor: mom, Target: alex, Action: audit.ActionAccountDisabled})
	if _, err := database.Db.ExecContext(ctx, "DELETE FROM users WHERE id = $1", mom.ID); err != nil {
		t.Fatal(err)
	}
	events, err := audit.List(ctx, database.Queries, audit.ListParams{})
	if err != nil || len(events) != 2 {
		t.Fatalf("List after the delete = %d events, %v; want 2", len(events), err)
	}
	gone := audit.Account{Username: "mom"}
	if events[0].Actor != gone || events[1].Target != gone {
		t.Errorf("events name %+v and %+v, want mom with no id", events[0].Actor, events[1].Target)
	}
}

// TestAppendRead_Coalesces checks reads of one folder inside the window count
// into one event, and that a later read, another folder or another reader
// starts its own.
func TestAppendRead_Coalesces(t *testing.T) {
	database, alex, mom := accounts(t)
	queries := database.Queries
	ctx := context.Background()
	read := func(actor audit.Account, scope string, at time.Time, items int64) {
		t.Helper()
		entry := audit.Entry{Actor: actor, Target: mom, Action: "support_access.folder_opened", Scope: scope, OccurredAt: at}
		if err := audit.AppendRead(ctx, queries, entry, items); err != nil {
			t.Fatal(err)
		}
	}

	read(alex, "users/mom/Taxes", noon, 30)
	read(alex, "users/mom/Taxes", noon.Add(3*time.Minute), 12)
	read(alex, "users/mom/Photos", noon.Add(3*time.Minute), 1)
	read(mom, "users/mom/Taxes", noon.Add(3*time.Minute), 1)
	read(alex, "users/mom/Taxes", noon.Add(6*time.Minute), 5)

	events, err := audit.List(ctx, queries, audit.ListParams{})
	if err != nil {
		t.Fatal(err)
	}
	if len(events) != 4 {
		t.Fatalf("5 reads made %d events, want 4", len(events))
	}
	first := events[3]
	if first.Metadata["itemCount"] != float64(42) || first.Metadata["lastAt"] != noon.Add(3*time.Minute).Format(time.RFC3339) || !first.OccurredAt.Equal(noon) {
		t.Errorf("coalesced event = %+v, want 42 items from noon to 12:03", first)
	}
	if late := events[0]; late.Metadata["itemCount"] != float64(5) || late.Scope != "users/mom/Taxes" {
		t.Errorf("read past the window = %+v, want an event of its own with 5 items", late)
	}

	if err := audit.AppendRead(ctx, queries, audit.Entry{Actor: alex, Action: "x.y"}, 1); !errors.Is(err, audit.ErrReadAccounts) {
		t.Errorf("read with no target = %v, want ErrReadAccounts", err)
	}
}

// TestSweep checks the retention sweep removes events older than a year only
// once the log holds more than RetentionKeep newer ones.
func TestSweep(t *testing.T) {
	database, alex, mom := accounts(t)
	queries := database.Queries
	ctx := context.Background()
	old := noon.Add(-audit.Retention - time.Hour)
	for range 2 {
		appendEntry(t, queries, audit.Entry{Actor: alex, Target: mom, Action: "x.old", OccurredAt: old})
	}
	appendEntry(t, queries, audit.Entry{Actor: alex, Target: mom, Action: "x.new", OccurredAt: noon})

	if n, err := audit.Sweep(ctx, queries, noon); err != nil || n != 0 {
		t.Fatalf("Sweep of a short log = %d, %v; want nothing removed", n, err)
	}

	// Fill the log so the two old events fall just past the ones always kept.
	if _, err := database.Db.ExecContext(ctx,
		`INSERT INTO audit_events (occurred_at, actor_username, action)
		 SELECT $1, 'alex', 'x.fill' FROM generate_series(1, $2)`, noon, audit.RetentionKeep-1); err != nil {
		t.Fatal(err)
	}
	if n, err := audit.Sweep(ctx, queries, noon); err != nil || n != 2 {
		t.Fatalf("Sweep = %d, %v; want the 2 old events removed", n, err)
	}
	if n, err := audit.Sweep(ctx, queries, noon); err != nil || n != 0 {
		t.Errorf("second Sweep = %d, %v; want nothing left to remove", n, err)
	}
	moms, err := audit.ListForAccount(ctx, queries, mom.ID, audit.ListParams{})
	if err != nil || len(moms) != 1 || moms[0].Action != "x.new" {
		t.Errorf("mom's events after the sweep = %+v, %v; want only the new one", moms, err)
	}
}

func ids(events []audit.Event) []int64 {
	out := make([]int64, 0, len(events))
	for _, event := range events {
		out = append(out, event.ID)
	}
	return out
}
