package versions

import (
	"context"
	"encoding/json"
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// RetentionKind is the jobutil kind that applies a folder's retention to the
// versions already in it. Removing versions is destructive and walks every
// store in the folder, so it runs from the job queue, never in a request.
const RetentionKind = "version-retention"

// retentionJobParams is what a retention job is queued with. RelPath is the
// folder; Serial is always "", since versions live on the internal drive only,
// and is there so jobutil.Job.Source reads the folder.
type retentionJobParams struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
}

// NewRetentionHandlerParams builds the retention job's handler.
type NewRetentionHandlerParams struct {
	Store    *Store
	Registry vfs.Registry
}

// NewRetentionHandler returns the handler that runs RetentionKind jobs, one at
// a time.
func NewRetentionHandler(params NewRetentionHandlerParams) jobutil.Handler {
	return jobutil.Handler{
		Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
			var job retentionJobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode retention job: %w", err)
			}
			fsys, err := vfs.FilesFS(params.Registry, "")
			if err != nil {
				return err
			}
			restorable := func(string) bool { return false }
			if trasher, ok := fsys.(vfs.Trasher); ok {
				// Without the trash's listing a trashed file's history could be
				// taken for an orphan's, so the job stops rather than guess.
				if restorable, err = sidecarutil.Restorable(ctx, trasher); err != nil {
					return fmt.Errorf("list the trash: %w", err)
				}
			}
			if _, err := params.Store.ApplyRetention(ApplyRetentionParams{
				Ctx: ctx, FS: fsys, Dir: job.RelPath, Restorable: restorable,
			}); err != nil {
				return err
			}
			report(1)
			return nil
		},
	}
}
