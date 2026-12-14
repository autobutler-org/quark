package authutil_test

import (
	"errors"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/authutil"
)

func TestAllApps(t *testing.T) {
	want := []string{"files", "photos", "calendar", "docs", "sheets", "slides", "books", "chat", "vault"}
	got := authutil.AllApps()
	if !slices.Equal(got, want) {
		t.Fatalf("AllApps() = %v, want %v", got, want)
	}
	// Mutating the returned slice must not alter future calls.
	got[0] = "tampered"
	if again := authutil.AllApps(); !slices.Equal(again, want) {
		t.Errorf("AllApps() mutated to %v, want %v", again, want)
	}
}

func TestValidateApps(t *testing.T) {
	cases := []struct {
		name    string
		in      []string
		want    []string
		wantErr error
	}{
		{name: "empty slice", in: []string{}, want: []string{}},
		{name: "nil slice", in: nil, want: []string{}},
		{name: "deduplicates and canonicalizes order", in: []string{"vault", "chat", "files", "chat"}, want: []string{"files", "chat", "vault"}},
		{name: "all valid ids", in: []string{"books", "slides", "sheets", "docs", "calendar", "photos", "files", "vault", "chat"}, want: authutil.AllApps()},
		{name: "unknown id", in: []string{"files", "music"}, wantErr: authutil.ErrInvalidApp},
		{name: "empty string id", in: []string{""}, wantErr: authutil.ErrInvalidApp},
		{name: "case mismatch", in: []string{"Files"}, wantErr: authutil.ErrInvalidApp},
		{name: "non-grantable settings id", in: []string{"settings"}, wantErr: authutil.ErrInvalidApp},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := authutil.ValidateApps(tc.in)
			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) {
					t.Fatalf("ValidateApps(%v) err = %v, want %v", tc.in, err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("ValidateApps(%v) unexpected err: %v", tc.in, err)
			}
			if got == nil {
				t.Fatalf("ValidateApps(%v) returned nil slice, want non-nil", tc.in)
			}
			if !slices.Equal(got, tc.want) {
				t.Errorf("ValidateApps(%v) = %v, want %v", tc.in, got, tc.want)
			}
		})
	}
}
