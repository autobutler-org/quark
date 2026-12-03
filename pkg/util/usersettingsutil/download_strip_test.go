package usersettingsutil_test

import (
	"context"
	"errors"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// TestResolveDownloadStrip checks who decides what a download strips: the
// request when it chooses, the account when the copy is leaving, and nobody
// (the stored bytes) otherwise.
func TestResolveDownloadStrip(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	fresh := addUser(t, queries, "fresh")
	keeps := addUser(t, queries, "keeps")
	save(t, queries, keeps, usersettingsutil.Settings{RemoveDownloadLocation: ptr(false), RemoveDownloadCamera: ptr(true)})

	for _, tc := range []struct {
		name          string
		user          int64
		location, cam string
		leaving       bool
		want          photoutil.StripOptions
	}{
		{name: "an account that never chose removes location when leaving", user: fresh, leaving: true, want: photoutil.StripOptions{Location: true}},
		{name: "the app reading a file strips nothing", user: fresh, want: photoutil.StripOptions{}},
		{name: "the account's choice stands in when leaving", user: keeps, leaving: true, want: photoutil.StripOptions{Camera: true}},
		{name: "the request overrides the account", user: keeps, location: "true", cam: "false", leaving: true, want: photoutil.StripOptions{Location: true}},
		{name: "the request alone decides outside a leaving copy", user: fresh, location: "true", want: photoutil.StripOptions{Location: true}},
		{name: "one choice in the request, the other from the account", user: keeps, location: "true", leaving: true, want: photoutil.StripOptions{Location: true, Camera: true}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := usersettingsutil.ResolveDownloadStrip(usersettingsutil.ResolveDownloadStripParams{
				Ctx: context.Background(), Queries: queries, UserID: tc.user,
				StripLocation: tc.location, StripCamera: tc.cam, Leaving: tc.leaving,
			})
			if err != nil {
				t.Fatal(err)
			}
			if got.Options != tc.want {
				t.Errorf("got %+v, want %+v", got.Options, tc.want)
			}
		})
	}

	_, err := usersettingsutil.ResolveDownloadStrip(usersettingsutil.ResolveDownloadStripParams{
		Ctx: context.Background(), Queries: queries, UserID: fresh, StripLocation: "1",
	})
	if !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("stripLocation=1: err = %v, want ErrInvalid", err)
	}
}
