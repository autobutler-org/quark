package testkit

import (
	"os"
	"os/exec"
	"testing"
)

// RequireToolsEnv, when it is not empty, makes LookTool fail a test whose program is missing. CI's
// test-backend-suite sets it, so those tests cannot skip there unnoticed (#5768).
const RequireToolsEnv = "QUARK_REQUIRE_TEST_TOOLS"

// LookTool returns the path of the program a test checks Quark against, or "" when it is not installed and the test
// may do without it. install is the command that installs it.
func LookTool(t testing.TB, name, install string) string {
	t.Helper()
	path, err := exec.LookPath(name)
	if err == nil {
		return path
	}
	if os.Getenv(RequireToolsEnv) != "" {
		t.Fatalf("%s is not installed and %s is set: run `%s`", name, RequireToolsEnv, install)
	}
	t.Logf("%s is not installed: run `%s` to check against it", name, install)
	return ""
}
