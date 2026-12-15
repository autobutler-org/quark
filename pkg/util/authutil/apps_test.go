package authutil_test

import (
	"context"
	"errors"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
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

type stubAppGrantQuerier struct {
	db.Querier
	apps   []string
	err    error
	called bool
}

func (s *stubAppGrantQuerier) ListUserAppGrants(_ context.Context, _ int64) ([]string, error) {
	s.called = true
	return s.apps, s.err
}

func TestHasAnyApp(t *testing.T) {
	dbErr := errors.New("connection lost")
	cases := []struct {
		name       string
		granted    []string
		err        error
		required   []string
		want       bool
		wantErr    error
		wantCalled bool
	}{
		{
			name:       "matches single required app",
			granted:    []string{authutil.AppFiles, authutil.AppPhotos},
			required:   []string{authutil.AppFiles},
			want:       true,
			wantCalled: true,
		},
		{
			name:       "matches one of multiple required apps",
			granted:    []string{authutil.AppPhotos},
			required:   []string{authutil.AppFiles, authutil.AppPhotos},
			want:       true,
			wantCalled: true,
		},
		{
			name:       "lacks required app",
			granted:    []string{authutil.AppChat},
			required:   []string{authutil.AppFiles, authutil.AppPhotos},
			want:       false,
			wantCalled: true,
		},
		{
			name:       "empty granted set",
			granted:    []string{},
			required:   []string{authutil.AppVault},
			want:       false,
			wantCalled: true,
		},
		{
			name:       "empty required slice skips db",
			granted:    []string{authutil.AppFiles},
			required:   nil,
			want:       false,
			wantCalled: false,
		},
		{
			name:       "propagates db error",
			err:        dbErr,
			required:   []string{authutil.AppFiles},
			wantErr:    dbErr,
			wantCalled: true,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			stub := &stubAppGrantQuerier{apps: tc.granted, err: tc.err}
			got, err := authutil.HasAnyApp(context.Background(), stub, 42, tc.required...)
			if stub.called != tc.wantCalled {
				t.Fatalf("ListUserAppGrants called = %v, want %v", stub.called, tc.wantCalled)
			}
			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) {
					t.Fatalf("HasAnyApp err = %v, want %v", err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("HasAnyApp unexpected err: %v", err)
			}
			if got != tc.want {
				t.Errorf("HasAnyApp = %v, want %v", got, tc.want)
			}
		})
	}
}

func TestValidateLandingApp(t *testing.T) {
	strPtr := func(s string) *string { return &s }
	cases := []struct {
		name    string
		in      *string
		granted []string
		want    *string
		wantErr error
	}{
		{name: "nil clears", in: nil, granted: []string{}, want: nil},
		{name: "empty string clears", in: strPtr(""), granted: []string{}, want: nil},
		{name: "granted app succeeds", in: strPtr(authutil.AppChat), granted: []string{authutil.AppFiles, authutil.AppChat}, want: strPtr(authutil.AppChat)},
		{name: "known but not granted returns ErrLandingAppNotGranted", in: strPtr(authutil.AppPhotos), granted: []string{authutil.AppFiles, authutil.AppChat}, wantErr: authutil.ErrLandingAppNotGranted},
		{name: "known with empty grants returns ErrLandingAppNotGranted", in: strPtr(authutil.AppFiles), granted: []string{}, wantErr: authutil.ErrLandingAppNotGranted},
		{name: "unknown app returns ErrInvalidApp", in: strPtr("music"), granted: authutil.AllApps(), wantErr: authutil.ErrInvalidApp},
		{name: "case mismatch returns ErrInvalidApp", in: strPtr("Files"), granted: authutil.AllApps(), wantErr: authutil.ErrInvalidApp},
		{name: "non-grantable settings returns ErrInvalidApp", in: strPtr("settings"), granted: authutil.AllApps(), wantErr: authutil.ErrInvalidApp},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := authutil.ValidateLandingApp(tc.in, tc.granted)
			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) {
					t.Fatalf("ValidateLandingApp(%v, %v) err = %v, want %v", tc.in, tc.granted, err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("ValidateLandingApp unexpected err: %v", err)
			}
			if tc.want == nil {
				if got != nil {
					t.Fatalf("ValidateLandingApp = %q, want nil", *got)
				}
				return
			}
			if got == nil || *got != *tc.want {
				t.Fatalf("ValidateLandingApp = %v, want %q", got, *tc.want)
			}
		})
	}
}
