package frame_test

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/testkit"
)

// The page scripts run here with stand-ins that answer from promises alone, and the page's own timers never fire by
// themselves. Node runs a setImmediate callback only once no promise is left to run, so that is how a script waits for
// the page to finish its work. Never wait with setTimeout: on a busy machine any fixed time is too short (#5830).

// runNode runs script with node in America/Los_Angeles, so dates and wall-clock times do not depend on the machine,
// and decodes what it writes into got. The script finds args from process.argv[1] on.
func runNode(t *testing.T, script string, got any, args ...string) {
	t.Helper()
	runNodeInZone(t, "America/Los_Angeles", script, got, args...)
}

// runNodeInZone is runNode in the given IANA time zone. Without Node it skips the test, except in CI.
func runNodeInZone(t *testing.T, tz, script string, got any, args ...string) {
	t.Helper()
	node := testkit.LookTool(t, "node", "make setup/node")
	if node == "" {
		t.Skip("node is not installed")
	}
	out, err := nodeOutput(node, tz, script, args...)
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(out, got); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
}

// nodeOutput returns what script writes to stdout. When node fails, the error carries what it wrote to stderr, which
// is where a script that throws says why.
func nodeOutput(node, tz, script string, args ...string) ([]byte, error) {
	cmd := exec.Command(node, append([]string{"-e", script}, args...)...)
	cmd.Env = append(os.Environ(), "TZ="+tz)
	out, err := cmd.Output()
	if exitErr, ok := errors.AsType[*exec.ExitError](err); ok {
		return nil, fmt.Errorf("node failed: %w\n%s%s", err, exitErr.Stderr, out)
	}
	return out, err
}

// nodeEval runs a snippet against the real frame.js under Node, which exports the page's pure helpers, and returns
// what the snippet printed as JSON.
func nodeEval(t *testing.T, snippet string) json.RawMessage {
	t.Helper()
	var out json.RawMessage
	runNode(t, "const frame = require('./assets/frame.js');"+snippet, &out)
	return out
}

// A script that throws fails with its own error, not only with Node's exit status (#5830).
func TestNodeFailureShowsTheScriptsError(t *testing.T) {
	node := testkit.LookTool(t, "node", "make setup/node")
	if node == "" {
		t.Skip("node is not installed")
	}
	_, err := nodeOutput(node, "UTC", `setImmediate(() => { throw new Error('no banner'); });`)
	if err == nil || !strings.Contains(err.Error(), "Error: no banner") {
		t.Errorf("a script that throws gave %v, want its error", err)
	}
}
