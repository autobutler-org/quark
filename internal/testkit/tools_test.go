package testkit_test

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/testkit"
)

// fatalRecorder keeps the message of a Fatalf instead of failing the test.
type fatalRecorder struct {
	testing.TB
	fatal string
}

func (r *fatalRecorder) Fatalf(format string, args ...any) { r.fatal = fmt.Sprintf(format, args...) }

func TestLookTool(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	present := filepath.Join(dir, "present")
	if err := os.WriteFile(present, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, tool, required, want string
		wantFatal                  bool
	}{
		{name: "installed", tool: "present", required: "true", want: present},
		{name: "missing", tool: "absent"},
		{name: "missing and required", tool: "absent", required: "true", wantFatal: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv(testkit.RequireToolsEnv, tc.required)
			rec := &fatalRecorder{TB: t}
			if got := testkit.LookTool(rec, tc.tool, "make setup/it"); got != tc.want {
				t.Errorf("LookTool = %q, want %q", got, tc.want)
			}
			if (rec.fatal != "") != tc.wantFatal {
				t.Errorf("failure = %q, want one: %v", rec.fatal, tc.wantFatal)
			}
			if tc.wantFatal && (!strings.Contains(rec.fatal, tc.tool) || !strings.Contains(rec.fatal, "make setup/it")) {
				t.Errorf("failure %q does not name the program and its install command", rec.fatal)
			}
		})
	}
}
