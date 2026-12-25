package storageutil_test

import (
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestInstanceOwnerOfAGeneratedIDIsTheID(t *testing.T) {
	t.Setenv(storageutil.InstanceIDEnvVar, "")
	id := storageutil.InstanceID()
	if !strings.HasPrefix(id, "inst-") || len(id) <= len("inst-") {
		t.Fatalf("InstanceID() = %q, want a generated inst-* id", id)
	}
	if got := storageutil.InstanceID(); got != id {
		t.Errorf("InstanceID() changed within one process: %q then %q", id, got)
	}
	// A generated id is already new on every start, so the owner adds nothing.
	if owner := storageutil.InstanceOwner(); owner != id {
		t.Errorf("InstanceOwner() = %q, want the generated id %q", owner, id)
	}
}

func TestInstanceOwnerOfAConfiguredIDIsNewOnEveryStart(t *testing.T) {
	t.Setenv(storageutil.InstanceIDEnvVar, "")
	generated := storageutil.InstanceID()

	t.Setenv(storageutil.InstanceIDEnvVar, "pod-alpha")
	owner := storageutil.InstanceOwner()
	// The configured id leads, so a row names the instance holding it. The
	// per-process part follows, so a restart under the same id, or a second
	// process wrongly given it, is a different owner.
	nonce, ok := strings.CutPrefix(owner, "pod-alpha:")
	if !ok || nonce == "" {
		t.Fatalf("InstanceOwner() = %q, want pod-alpha:<per-process part>", owner)
	}
	if "inst-"+nonce != generated {
		t.Errorf("InstanceOwner() = %q does not end with this process's part of %q", owner, generated)
	}
	if got := storageutil.InstanceOwner(); got != owner {
		t.Errorf("InstanceOwner() changed within one process: %q then %q", owner, got)
	}
}

func TestInstanceOwnerIgnoresAnUnsafeConfiguredID(t *testing.T) {
	t.Setenv(storageutil.InstanceIDEnvVar, "../escape")
	if id, owner := storageutil.InstanceID(), storageutil.InstanceOwner(); owner != id || strings.Contains(owner, "escape") {
		t.Errorf("InstanceID() = %q, InstanceOwner() = %q, want the generated id for both", id, owner)
	}
}
