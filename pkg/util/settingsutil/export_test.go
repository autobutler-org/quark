package settingsutil

import (
	"encoding/json"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
)

// QueriesForTesting is the database the package is bound to, for a test that
// has to look at the rows themselves.
func QueriesForTesting() db.Querier {
	queries, _ := bound()
	return queries
}

// SetMigrationsForTesting replaces the migration list for one test, so the
// mechanism can be exercised with steps that are not part of the real history.
func SetMigrationsForTesting(t *testing.T, steps ...func(raw map[string]json.RawMessage) error) {
	t.Helper()
	saved := migrations
	t.Cleanup(func() { migrations = saved })
	migrations = nil
	for _, step := range steps {
		migrations = append(migrations, step)
	}
}
