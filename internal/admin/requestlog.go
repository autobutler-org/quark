package admin

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"io/fs"
	"os"
	"path/filepath"
	"time"
)

// MaxEntries is how many decisions the history keeps. Older ones are dropped.
const MaxEntries = 100

// The outcomes an Entry records.
const (
	OutcomeApproved = "approved"
	OutcomeDenied   = "denied"
)

// Entry is one decision an admin made about an account request.
type Entry struct {
	// Username is the account that asked.
	Username string `json:"username"`
	// Outcome is approved or denied.
	Outcome string `json:"outcome"`
	// DecidedBy is the username of the admin who decided.
	DecidedBy string `json:"decidedBy"`
	// DecidedAt is when they decided.
	DecidedAt time.Time `json:"decidedAt"`
}

// AppendParams is a decision to add to the history.
type AppendParams struct {
	Queries db.Querier
	Entry   Entry
}

// AppendResult is empty; an appended decision has nothing to report.

// ListParams locates the history.
type ListParams struct {
	Queries db.Querier
}

// ListResult is the history, newest decision first and never nil.
type ListResult struct {
	Entries []Entry
}

// ImportParams locates the history file of a Quark from before the history
// moved into the database.
type ImportParams struct {
	Queries db.Querier
	// DataDir is the Quark's data directory (storageutil.GetDataDir).
	DataDir string
}

// ImportResult reports what Import found.
type ImportResult struct {
	// Entries is how many decisions the file held. Zero when there was no file.
	Entries int
}

// Append adds a decision to the history and drops whatever falls past
// MaxEntries. The database keeps DecidedAt to the second.
func Append(ctx context.Context, params AppendParams) error {
	if err := add(ctx, params.Queries, params.Entry); err != nil {
		return err
	}
	if err := params.Queries.TrimAccountRequestHistory(ctx, MaxEntries); err != nil {
		return fmt.Errorf("trim account request history: %w", err)
	}
	return nil
}

// List returns the history, newest decision first. A Quark that has decided
// nothing has an empty history.
func List(ctx context.Context, params ListParams) (ListResult, error) {
	rows, err := params.Queries.ListAccountRequestHistory(ctx, MaxEntries)
	if err != nil {
		return ListResult{}, fmt.Errorf("list account request history: %w", err)
	}
	entries := make([]Entry, 0, len(rows))
	for _, row := range rows {
		entries = append(entries, Entry{
			Username: row.Username, Outcome: row.Outcome, DecidedBy: row.DecidedBy, DecidedAt: row.DecidedAt.UTC(),
		})
	}
	return ListResult{Entries: entries}, nil
}

// Import moves the history file of an older Quark into the database, oldest
// decision first, and renames it account-request-history.jsonl.imported so
// the next start finds nothing to do. A line that does not parse is skipped.
// A decision already in the database is not added twice, so two instances
// importing the same file at once end up with one copy. No file is nothing to
// do.
func Import(ctx context.Context, params ImportParams) (ImportResult, error) {
	path := legacyPath(params.DataDir)
	f, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return ImportResult{}, nil
	}
	if err != nil {
		return ImportResult{}, fmt.Errorf("open account request history: %w", err)
	}
	defer f.Close()

	result := ImportResult{}
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		var entry Entry
		if json.Unmarshal(scanner.Bytes(), &entry) != nil {
			continue
		}
		if err := add(ctx, params.Queries, entry); err != nil {
			return ImportResult{}, err
		}
		result.Entries++
	}
	if err := scanner.Err(); err != nil {
		return ImportResult{}, fmt.Errorf("read account request history: %w", err)
	}
	if err := params.Queries.TrimAccountRequestHistory(ctx, MaxEntries); err != nil {
		return ImportResult{}, fmt.Errorf("trim account request history: %w", err)
	}
	// Another instance may have renamed it first; its rows are the same ones.
	if err := os.Rename(path, path+".imported"); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return ImportResult{}, fmt.Errorf("retire account request history file: %w", err)
	}
	return result, nil
}

// legacyPath is the history file of a Quark from before the history moved
// into the database.
func legacyPath(dataDir string) string {
	return filepath.Join(dataDir, "account-request-history.jsonl")
}

// add inserts one decision. The same decision twice is one row.
func add(ctx context.Context, queries db.Querier, entry Entry) error {
	if err := queries.AddAccountRequestDecision(ctx, db.AddAccountRequestDecisionParams{
		Username: entry.Username, Outcome: entry.Outcome, DecidedBy: entry.DecidedBy, DecidedAt: entry.DecidedAt,
	}); err != nil {
		return fmt.Errorf("record account request decision: %w", err)
	}
	return nil
}
