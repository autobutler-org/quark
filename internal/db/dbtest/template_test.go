package dbtest

import (
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
)

// Test binaries start together and need the same template, and a run that was
// killed may have left half of it.
func TestCopyTemplateMakesItOnce(t *testing.T) {
	server, admin := testServer(t)
	template := "quark_test_template_" + randomName()
	if _, err := admin.Exec("CREATE DATABASE " + template); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := admin.Exec("ALTER DATABASE " + template + " WITH IS_TEMPLATE false"); err != nil {
			t.Error(err)
		}
		dropDatabase(t, admin, template)
	})

	var wg sync.WaitGroup
	for range 4 {
		name := randomName()
		t.Cleanup(func() { dropDatabase(t, admin, name) })
		wg.Go(func() {
			if err := copyTemplate(server, admin, template, name); err != nil {
				t.Errorf("copy %s: %v", name, err)
				return
			}
			database, err := db.ConnectToPostgres(databaseURL(server, name))
			if err != nil {
				t.Errorf("connect to %s: %v", name, err)
				return
			}
			defer database.Db.Close()
			if _, err := database.Db.Exec(`SELECT id FROM users`); err != nil {
				t.Errorf("%s is not migrated: %v", name, err)
			}
		})
	}
	wg.Wait()
}

// PostgreSQL refuses a strategy that it does not know, so the variable that CI sets
// arrives there.
func TestCopyTemplatePassesTheStrategyOn(t *testing.T) {
	MigratedURL(t) // makes the template
	digest, err := db.MigrationsDigest()
	if err != nil {
		t.Fatal(err)
	}
	server, admin := testServer(t)
	t.Setenv(copyStrategyEnv, "nonsense")
	err = copyTemplate(server, admin, "quark_test_template_"+digest, randomName())
	if err == nil || !strings.Contains(err.Error(), "nonsense") {
		t.Errorf("copy with a strategy that does not exist = %v, want PostgreSQL's error", err)
	}
}
