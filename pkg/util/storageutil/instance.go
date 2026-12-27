package storageutil

import (
	"crypto/rand"
	"os"
	"strings"
	"sync"
)

// InstanceIDEnvVar names the environment variable an operator can set to give
// an instance an identifier that survives a restart.
const InstanceIDEnvVar = "QUARK_INSTANCE_ID"

// processNonce returns a random string made once per process. It is what
// tells one start of an instance from the next, and from a second process
// wrongly given the same [InstanceIDEnvVar].
var processNonce = sync.OnceValue(func() string {
	return strings.ToLower(rand.Text())
})

// ConfiguredInstanceID returns the [InstanceIDEnvVar] value when it is a safe
// single path component, and "" otherwise. Only a configured id can collide
// with another process's, so only it needs a lock (#5625).
func ConfiguredInstanceID() string {
	if raw := strings.TrimSpace(os.Getenv(InstanceIDEnvVar)); isValidInstanceID(raw) {
		return raw
	}
	return ""
}

// InstanceID returns this instance's identifier (#3088): the one name a
// process uses for itself in its logs, its scratch directory
// <dataDir>/tmp/<instanceID>/, and, through [InstanceOwner], the rows it
// owns. It honors [InstanceIDEnvVar] when set to a safe single path
// component, and otherwise falls back to a random identifier generated once
// for the process lifetime.
func InstanceID() string {
	if id := ConfiguredInstanceID(); id != "" {
		return id
	}
	return "inst-" + processNonce()
}

// InstanceOwner returns the name this process writes in a lease or owner
// column and stamps on what it sends to its peers. It starts with
// [InstanceID], so a row names the instance that holds it, and always ends
// with the per-process nonce, so it is new on every start: a restarted
// instance does not own, or keep alive, what the process before it left
// behind, even when an operator gave both the same [InstanceIDEnvVar].
func InstanceOwner() string {
	if id := ConfiguredInstanceID(); id != "" {
		return id + ":" + processNonce()
	}
	return "inst-" + processNonce()
}

// isValidInstanceID reports whether id is safe to use as a single directory
// name under <dataDir>/tmp/.
func isValidInstanceID(id string) bool {
	if id == "" || id == "." || id == ".." || len(id) > 128 {
		return false
	}
	for _, r := range id {
		isAlphaNum := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9')
		if !isAlphaNum && r != '-' && r != '_' && r != '.' {
			return false
		}
	}
	return true
}
