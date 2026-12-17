package gdrive

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies for the /api/v0/gdrive router.
type Deps struct {
	Database    *db.DatabaseSqlc
	JobQueue    *jobutil.Queue
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
	Service     *Service
}

// NewRouter returns the router for /api/v0/gdrive.
func NewRouter(deps Deps) serverutil.Router {
	if deps.Service == nil {
		deps.Service = NewService(Config{})
	}
	return &router{deps: deps}
}

type router struct {
	deps Deps
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /gdrive/config": {
		Summary:     "Get Google Drive import configuration and destination drives",
		Description: "Reports whether operator relay OAuth is configured on this Quark and lists the writable destination drives (internal drive plus attached USB drives) with available free space.",
		Tags:        []string{"gdrive"},
		Response:    ConfigResponse{},
		Errors:      []int{401, 403, 500},
	},
	"POST /gdrive/auth/start": {
		Summary:         "Start Google Drive PKCE OAuth authorization",
		Description:     "Generates a PKCE S256 verifier held strictly on the Quark and returns the Google OAuth 2.0 consent URL requesting drive.readonly. Supports a user-supplied Desktop OAuth client or operator-configured relay mode.",
		Tags:            []string{"gdrive"},
		Request:         StartAuthRequest{},
		RequestRequired: true,
		RequestDesc:     "OAuth mode and Desktop client credentials when not using relay mode",
		Response:        StartAuthResult{},
		Errors:          []int{400, 401, 403, 500},
	},
	"POST /gdrive/imports": {
		Summary:         "Start a Google Drive library import",
		Description:     "Exchanges the authorization code using the Quark-held PKCE verifier, creates a dated destination folder (Google Drive YYYY-MM-DD) on the selected drive, persists the refresh token outside FilesDir and backups, and queues a resumable google-drive-import job.",
		Tags:            []string{"gdrive"},
		Request:         StartImportRequest{},
		RequestRequired: true,
		RequestDesc:     "Destination drive, PKCE state, and authorization code or pasted redirect URL",
		ResponseStatus:  202,
		ResponseDesc:    "Google Drive import queued",
		Response:        ImportJobResponse{},
		Errors:          []int{400, 401, 403, 404, 409, 500, 502},
	},
	"GET /gdrive/imports": {
		Summary:     "List Google Drive import jobs",
		Description: "Returns the caller's google-drive-import jobs newest first, including live progress detail and whether a resume credential is still present.",
		Tags:        []string{"gdrive"},
		Response:    []ImportJobView{},
		Errors:      []int{401, 403, 500},
	},
	"POST /gdrive/imports/{id}/resume": {
		Summary:     "Resume a paused or failed Google Drive import",
		Description: "Resumes a failed or disk-full-paused google-drive-import job using its existing destination folder, checkpoint, and stored refresh token.",
		Tags:        []string{"gdrive"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Job ID"},
		},
		ResponseStatus: 202,
		ResponseDesc:   "Google Drive import resumed",
		Response:       ImportJobView{},
		Errors:         []int{400, 401, 403, 404, 409, 500},
	},
	"POST /gdrive/imports/{id}/cancel": {
		Summary:     "Cancel a Google Drive import and revoke its credential",
		Description: "Cancels a pending, running, or paused google-drive-import job, revokes the Google OAuth refresh token at Google, and deletes the token file from the Quark while leaving any already-downloaded files in place.",
		Tags:        []string{"gdrive"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Job ID"},
		},
		Response: ImportJobView{},
		Errors:   []int{400, 401, 403, 404, 500},
	},
}

// Routes lists the routes served by the gdrive router.
func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/gdrive/config", r.getConfig),
		serverutil.ApiRoute(http.MethodPost, "/gdrive/auth/start", r.startAuth),
		serverutil.ApiRoute(http.MethodPost, "/gdrive/imports", r.startImport),
		serverutil.ApiRoute(http.MethodGet, "/gdrive/imports", r.listImports),
		serverutil.ApiRoute(http.MethodPost, "/gdrive/imports/:id/resume", r.resumeImport),
		serverutil.ApiRoute(http.MethodPost, "/gdrive/imports/:id/cancel", r.cancelImport),
	}, routeOps)
}

// DestinationDrive describes one writable Quark drive the user can target.
type DestinationDrive struct {
	Serial     string `json:"serial"`
	Name       string `json:"name"`
	IsInternal bool   `json:"isInternal"`
	FreeBytes  uint64 `json:"freeBytes"`
}

// ConfigResponse describes available OAuth modes and destination drives.
type ConfigResponse struct {
	RelayConfigured bool               `json:"relayConfigured"`
	Drives          []DestinationDrive `json:"drives"`
}

// StartAuthRequest initiates a PKCE OAuth authorization session.
type StartAuthRequest struct {
	Mode         string `json:"mode"`
	ClientID     string `json:"clientId"`
	ClientSecret string `json:"clientSecret"`
	RedirectURI  string `json:"redirectUri"`
}

// StartImportRequest exchanges an authorization code and starts an import job.
type StartImportRequest struct {
	DeviceSerial      string `json:"deviceSerial"`
	State             string `json:"state" binding:"required"`
	CodeOrRedirectURL string `json:"codeOrRedirectUrl"`
	UseRelay          bool   `json:"useRelay"`
}

// ImportJobResponse is returned when a new Google Drive import is queued.
type ImportJobResponse struct {
	JobID        int64  `json:"jobId"`
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

// ImportJobView combines a jobutil.Job with its parsed JobDetail and resumable
// credential state.
type ImportJobView struct {
	ID         int64     `json:"id"`
	Name       string    `json:"name"`
	Status     string    `json:"status"`
	Progress   float64   `json:"progress"`
	Error      string    `json:"error,omitempty"`
	Detail     JobDetail `json:"detail"`
	HasToken   bool      `json:"hasToken"`
	CreatedAt  string    `json:"createdAt"`
	StartedAt  string    `json:"startedAt,omitempty"`
	FinishedAt string    `json:"finishedAt,omitempty"`
}

func (r *router) getConfig(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	ctx := c.Request.Context()
	drives := make([]DestinationDrive, 0, 2)

	// Always include internal drive if writable by caller.
	if fsys, err := vfs.FilesFS(r.deps.VFSRegistry, ""); err == nil &&
		access.Check("", "", accessutil.Write).Allowed {
		var free uint64
		if sr, ok := fsys.(vfs.SpaceReporter); ok {
			free, _ = sr.FreeSpace(ctx)
		}
		drives = append(drives, DestinationDrive{
			Serial:     "",
			Name:       "Internal drive",
			IsInternal: true,
			FreeBytes:  free,
		})
	}

	if r.deps.Storage != nil {
		if statuses, err := r.deps.Storage.GetDeviceStatuses(); err == nil {
			for _, st := range statuses {
				if st.IsInternal || st.UsbInfo == nil {
					continue
				}
				serial := st.UsbInfo.GetSerial()
				if serial == "" {
					continue
				}
				fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
				if err != nil {
					continue
				}
				if !access.Check(serial, "", accessutil.Write).Allowed {
					continue
				}
				free := st.AvailableBytes
				if sr, ok := fsys.(vfs.SpaceReporter); ok {
					if f, fErr := sr.FreeSpace(ctx); fErr == nil {
						free = f
					}
				}
				name := strings.TrimSpace(st.Name)
				if name == "" {
					name = "USB drive (" + serial + ")"
				}
				drives = append(drives, DestinationDrive{
					Serial:     serial,
					Name:       name,
					IsInternal: false,
					FreeBytes:  free,
				})
			}
		}
	}

	return serverutil.Ok().WithData(ConfigResponse{
		RelayConfigured: r.deps.Service.RelayConfigured(),
		Drives:          drives,
	})
}

func (r *router) startAuth(c *gin.Context) *serverutil.Response {
	var req StartAuthRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid authorization request"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	res, err := r.deps.Service.StartAuth(StartAuthParams{
		UserID:       access.Principal().UserID,
		Mode:         req.Mode,
		ClientID:     req.ClientID,
		ClientSecret: req.ClientSecret,
		RedirectURI:  req.RedirectURI,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(res)
}

func (r *router) startImport(c *gin.Context) *serverutil.Response {
	var req StartImportRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid Google Drive import request"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	ctx := c.Request.Context()
	if !access.Check(req.DeviceSerial, "", accessutil.Write).Allowed {
		return serverutil.ErrorResponse(ErrDestinationForbidden)
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, req.DeviceSerial)
	if err != nil {
		return serverutil.ErrorResponse(ErrDriveNotFound)
	}

	session, err := r.deps.Service.AuthStore.Consume(req.State, access.Principal().UserID)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	var code string
	if req.UseRelay || session.Mode == AuthModeRelay && strings.TrimSpace(req.CodeOrRedirectURL) == "" {
		code, err = r.deps.Service.FetchRelayCode(ctx, session.State)
		if err != nil {
			// Restore pending session if relay hasn't received the code yet so
			// the user can click again after finishing consent in the browser.
			var httpErr *serverutil.HttpError
			if errors.As(err, &httpErr) && httpErr.StatusCode == http.StatusConflict {
				r.deps.Service.AuthStore.Put(session)
			}
			return serverutil.ErrorResponse(err)
		}
	} else {
		code, err = ParseCodeOrRedirectURL(req.CodeOrRedirectURL, session.State)
		if err != nil {
			if !errors.Is(err, ErrPolicyEnforced) {
				r.deps.Service.AuthStore.Put(session)
			}
			return serverutil.ErrorResponse(err)
		}
	}

	tokenRec, err := r.deps.Service.ExchangeCode(ctx, session, code)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	destFolder, err := PickDestinationFolder(ctx, fsys, r.deps.Service.Config.Now())
	if err != nil {
		_ = RevokeToken(ctx, r.deps.Service.Config.HTTPClient, r.deps.Service.Config.OAuthBaseURL, tokenRec.RefreshToken)
		return serverutil.InternalServerError(err)
	}

	tokenID, err := r.deps.Service.TokenStore.SaveNew(tokenRec)
	if err != nil {
		_ = RevokeToken(ctx, r.deps.Service.Config.HTTPClient, r.deps.Service.Config.OAuthBaseURL, tokenRec.RefreshToken)
		return serverutil.InternalServerError(err)
	}

	queued, err := r.deps.JobQueue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   Kind,
		Name:   "Import " + destFolder,
		Params: JobParams{Serial: req.DeviceSerial, RelPath: destFolder, TokenID: tokenID},
		UserID: access.Principal().UserID,
	})
	if err != nil {
		_ = r.deps.Service.RevokeAndDelete(ctx, tokenID)
		return serverutil.InternalServerError(err)
	}

	return serverutil.Accepted().WithData(ImportJobResponse{
		JobID:        queued.Job.ID,
		DeviceSerial: req.DeviceSerial,
		RelPath:      destFolder,
	})
}

func (r *router) listImports(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	params := jobutil.ListParams{Kinds: []string{Kind}}
	if principal := access.Principal(); !principal.IsAdmin {
		params.UserID = principal.UserID
	}
	result, err := r.deps.JobQueue.List(c.Request.Context(), params)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	visible := accessutil.VisibleJobs(accessutil.VisibleJobsParams{Access: access, Jobs: result.Jobs})
	views := make([]ImportJobView, 0, len(visible.Jobs))
	for _, j := range visible.Jobs {
		views = append(views, r.jobToView(c.Request.Context(), j))
	}
	return serverutil.Ok().WithData(views)
}

func (r *router) resumeImport(c *gin.Context) *serverutil.Response {
	access, job, tokenID, resp := r.loadImportJob(c)
	if resp != nil {
		return resp
	}
	if !r.deps.Service.TokenStore.Exists(tokenID) {
		return serverutil.ErrorResponse(ErrTokenMissing)
	}
	serial, relPath := job.Source()
	if !access.Check(serial, relPath, accessutil.Write).Allowed {
		return serverutil.ErrorResponse(ErrDestinationForbidden)
	}
	res, err := r.deps.JobQueue.Retry(c.Request.Context(), jobutil.RetryParams{ID: job.ID})
	switch {
	case errors.Is(err, jobutil.ErrJobNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, jobutil.ErrJobNotRetryable):
		return serverutil.Conflict(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(r.jobToView(c.Request.Context(), access.RedactJob(res.Job)))
}

func (r *router) cancelImport(c *gin.Context) *serverutil.Response {
	access, job, tokenID, resp := r.loadImportJob(c)
	if resp != nil {
		return resp
	}
	ctx := c.Request.Context()
	if job.Status == jobutil.StatusPending || job.Status == jobutil.StatusRunning {
		res, err := r.deps.JobQueue.Cancel(ctx, jobutil.CancelParams{ID: job.ID})
		if err != nil && !errors.Is(err, jobutil.ErrJobFinished) {
			return serverutil.InternalServerError(err)
		}
		if err == nil {
			job = res.Job
		}
	}
	// Always revoke at Google and delete local token file, even if the job was
	// paused/failed (e.g., disk full) and the user decides to cancel.
	_ = r.deps.Service.RevokeAndDelete(ctx, tokenID)
	return serverutil.Ok().WithData(r.jobToView(ctx, access.RedactJob(job)))
}

func (r *router) loadImportJob(c *gin.Context) (accessutil.Access, jobutil.Job, string, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return accessutil.Access{}, jobutil.Job{}, "", serverutil.BadRequest(fmt.Errorf("invalid job id %q", c.Param("id")))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return accessutil.Access{}, jobutil.Job{}, "", resp
	}
	ctx := c.Request.Context()
	res, err := r.deps.JobQueue.Get(ctx, jobutil.GetParams{ID: id})
	switch {
	case errors.Is(err, jobutil.ErrJobNotFound):
		return accessutil.Access{}, jobutil.Job{}, "", serverutil.NotFound(err)
	case err != nil:
		return accessutil.Access{}, jobutil.Job{}, "", serverutil.InternalServerError(err)
	case res.Job.Kind != Kind || !access.CanSeeJob(res.Job):
		return accessutil.Access{}, jobutil.Job{}, "", serverutil.NotFound(jobutil.ErrJobNotFound)
	}
	return access, res.Job, r.tokenIDForJob(ctx, res.Job.ID), nil
}

func (r *router) tokenIDForJob(ctx context.Context, jobID int64) string {
	if r.deps.Database == nil {
		return ""
	}
	row, err := r.deps.Database.Queries.GetJob(ctx, jobID)
	if err != nil {
		return ""
	}
	var params JobParams
	_ = json.Unmarshal([]byte(row.Params), &params)
	return params.TokenID
}

func (r *router) jobToView(ctx context.Context, j jobutil.Job) ImportJobView {
	var detail JobDetail
	_ = json.Unmarshal(j.Detail, &detail)
	if detail.DestinationPath == "" {
		serial, relPath := j.Source()
		detail.DestinationSerial = serial
		detail.DestinationPath = relPath
	}
	if detail.Phase == "" {
		switch j.Status {
		case jobutil.StatusPending:
			detail.Phase = PhaseListing
		case jobutil.StatusCompleted:
			detail.Phase = PhaseCompleted
		case jobutil.StatusCanceled:
			detail.Phase = PhaseCanceled
		case jobutil.StatusFailed:
			detail.Phase = PhaseFailed
		}
	}
	tokenID := r.tokenIDForJob(ctx, j.ID)
	view := ImportJobView{
		ID:        j.ID,
		Name:      j.Name,
		Status:    string(j.Status),
		Progress:  j.Progress,
		Error:     j.Error,
		Detail:    detail,
		HasToken:  r.deps.Service.TokenStore.Exists(tokenID),
		CreatedAt: j.CreatedAt.UTC().Format("2006-01-02T15:04:05Z07:00"),
	}
	if j.StartedAt != nil {
		view.StartedAt = j.StartedAt.UTC().Format("2006-01-02T15:04:05Z07:00")
	}
	if j.FinishedAt != nil {
		view.FinishedAt = j.FinishedAt.UTC().Format("2006-01-02T15:04:05Z07:00")
	}
	return view
}
