package storage

import (
	"log/slog"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// maxOffsiteRequestBytes bounds the body that sets the off-site backup up: an
// address, a bucket, two keys, 16 words and an auth key.
const maxOffsiteRequestBytes = 4 << 10

// setOffsiteBody is what setting up the off-site backup reads. It carries
// secrets, so it has no example values and is never logged.
type setOffsiteBody struct {
	// Provider is backblaze-b2, cloudflare-r2 or s3.
	Provider string `json:"provider"`
	// Endpoint is the provider's S3 address.
	Endpoint string `json:"endpoint"`
	Bucket   string `json:"bucket"`
	// Region is optional; empty lets the provider say.
	Region string `json:"region,omitempty"`
	// AccessKeyID and SecretAccessKey sign in to the bucket. Both empty keeps
	// the stored pair for an unchanged bucket.
	AccessKeyID     string `json:"accessKeyId,omitempty"`
	SecretAccessKey string `json:"secretAccessKey,omitempty"`
	// Schedule is overnight, daily or weekly.
	Schedule string `json:"schedule"`
	// Speed is gentle, faster or unlimited; empty is the schedule's own.
	Speed string `json:"speed,omitempty"`
	// TimeZone is the admin's IANA time zone.
	TimeZone string `json:"timeZone"`
	// RecoveryKey is the household's 16-word Backup Recovery Key, required
	// the first time a bucket is set up. It is never stored.
	RecoveryKey string `json:"recoveryKey,omitempty"`
	// Password is the standard base64 auth key of the admin's login password.
	Password string `json:"password"`
}

// removeOffsiteBody is what turning the off-site backup off reads. It is
// never logged.
type removeOffsiteBody struct {
	// Password is the standard base64 auth key of the admin's login password.
	Password string `json:"password"`
}

// startOffsiteBackupResult names the job a copy was queued as.
type startOffsiteBackupResult struct {
	JobID string `json:"jobId"`
}

func (r *adminRouter) offsiteParams(c *gin.Context) backup.OffsiteParams {
	return backup.OffsiteParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		Queue:    r.deps.JobQueue,
		EventBus: r.deps.EventBus,
		Open:     r.deps.Offsite,
		Now:      r.deps.Now,
		UserID:   apiutil.OptionalCallerID(c),
	}
}

func (r *adminRouter) getOffsite(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	status, err := backup.GetOffsite(r.offsiteParams(c))
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(status)
}

func (r *adminRouter) setOffsite(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	// Nothing goes before this: the request names where every file is sent
	// and a key that opens it, so a session alone must not be enough.
	var req setOffsiteBody
	if failed := bindLimited(c, maxOffsiteRequestBytes, &req); failed != nil {
		return failed
	}
	if failed := r.confirmPassword(c, req.Password); failed != nil {
		return failed
	}
	username, _ := ctxutil.Get[string](c, "username")

	status, err := backup.SetOffsite(backup.SetOffsiteParams{
		OffsiteParams:   r.offsiteParams(c),
		Provider:        req.Provider,
		Endpoint:        req.Endpoint,
		Bucket:          req.Bucket,
		Region:          req.Region,
		AccessKeyID:     req.AccessKeyID,
		SecretAccessKey: req.SecretAccessKey,
		Schedule:        req.Schedule,
		Speed:           req.Speed,
		TimeZone:        req.TimeZone,
		RecoveryKey:     req.RecoveryKey,
	})
	// Audited to the log whichever way it ends, without the keys.
	audit := []any{"adminId", apiutil.OptionalCallerID(c), "admin", username, "provider", req.Provider, "bucket", req.Bucket}
	if err != nil {
		slog.Warn("off-site backup setup refused", append(audit, "status", serverutil.HTTPStatusOf(err))...)
		return serverutil.ErrorResponse(err)
	}
	slog.Warn("off-site backup set up", append(audit, "schedule", status.Schedule)...)
	return serverutil.Ok().WithData(status)
}

func (r *adminRouter) removeOffsite(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	// Nothing goes before this, as in setOffsite: a session alone must not be
	// enough to stop the household's copies.
	var req removeOffsiteBody
	if failed := bindLimited(c, maxOffsiteRequestBytes, &req); failed != nil {
		return failed
	}
	if failed := r.confirmPassword(c, req.Password); failed != nil {
		return failed
	}
	username, _ := ctxutil.Get[string](c, "username")
	params := r.offsiteParams(c)
	audit := []any{"adminId", params.UserID, "admin", username}
	if err := backup.RemoveOffsite(params); err != nil {
		slog.Warn("turning the off-site backup off refused", append(audit, "status", serverutil.HTTPStatusOf(err))...)
		return serverutil.ErrorResponse(err)
	}
	slog.Warn("off-site backup turned off", audit...)
	status, err := backup.GetOffsite(params)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(status)
}

func (r *adminRouter) startOffsiteBackup(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	// One already pending or running is a 409 naming its job.
	jobID, err := backup.StartOffsiteBackup(r.offsiteParams(c))
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Accepted().WithData(startOffsiteBackupResult{JobID: jobID})
}
