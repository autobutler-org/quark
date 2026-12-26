// Package gdrive serves /api/v1/gdrive/* and copies a user's Google Drive
// ("My Drive") library onto a Quark storage drive as a one-time snapshot (#3985).
//
// The import lists owned, non-trashed Drive files in one paginated files.list
// call, reconstructs the folder hierarchy from parent IDs (never walking folder
// by folder), downloads binary blobs via files.get?alt=media with Range resume
// and MD5 verification, and exports Docs/Sheets/Slides/Drawings/Vids via the
// long-running files.download operation (never files.export).
//
// Progress and resume state are persisted in an append-only JSONL checkpoint
// file (.quark-gdrive-checkpoint.jsonl) inside the destination folder so no
// database table is required and deleting the folder removes resume state.
// Refresh tokens live exclusively on the Quark under <DataDir>/gdrive-tokens/
// (mode 0600, outside FilesDir and backups) and are revoked at Google and
// deleted on completion or cancellation.
package gdrive

import (
	"context"
	"errors"
	"net/http"
	"time"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

const (
	// Kind is the jobutil job kind for Google Drive library imports.
	Kind = "google-drive-import"

	// FolderPrefix starts the dated destination folder created for each import.
	FolderPrefix = "Google Drive "

	// ReportName is the human-readable report written into the import folder.
	ReportName = "Import report.txt"

	// ScopeReadOnly is the OAuth 2.0 scope required to list and read My Drive.
	ScopeReadOnly = "https://www.googleapis.com/auth/drive.readonly"

	// DefaultAPIBaseURL is the default Google Drive API v3 origin.
	DefaultAPIBaseURL = "https://www.googleapis.com"

	// DefaultOAuthBaseURL is the default Google OAuth 2.0 token/revoke origin.
	DefaultOAuthBaseURL = "https://oauth2.googleapis.com"

	// DefaultAuthEndpoint is Google's browser OAuth 2.0 authorization endpoint.
	DefaultAuthEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"

	// DefaultLoopbackRedirectURI is the default loopback redirect URI used with
	// a user-supplied Desktop OAuth client.
	DefaultLoopbackRedirectURI = "http://127.0.0.1"

	// DefaultBlobConcurrency caps concurrent binary blob downloads.
	DefaultBlobConcurrency = 3

	// DefaultConvertConcurrency caps concurrent Google Workspace conversions.
	DefaultConvertConcurrency = 2

	// DefaultMinFreeBytes is the minimum free-space headroom required on the
	// destination drive before starting another file write.
	DefaultMinFreeBytes uint64 = 64 * 1024 * 1024

	// AuthModeDesktop uses a user-supplied Desktop OAuth client with pasted
	// loopback redirect URL or authorization code.
	AuthModeDesktop = "desktop"

	// AuthModeRelay uses an operator-configured relay server that holds the
	// authorization code keyed by the Quark-minted state while PKCE stays on
	// the Quark.
	AuthModeRelay = "relay"
)

// Import lifecycle phases reported in JobDetail.Phase.
const (
	PhaseListing        = "listing"
	PhaseTransferring   = "transferring"
	PhaseCompleted      = "completed"
	PhasePausedDiskFull = "paused_disk_full"
	PhaseCanceled       = "canceled"
	PhaseFailed         = "failed"
)

// Google Drive MIME types handled explicitly by the importer.
const (
	MimeFolder       = "application/vnd.google-apps.folder"
	MimeShortcut     = "application/vnd.google-apps.shortcut"
	MimeDocument     = "application/vnd.google-apps.document"
	MimeSpreadsheet  = "application/vnd.google-apps.spreadsheet"
	MimePresentation = "application/vnd.google-apps.presentation"
	MimeDrawing      = "application/vnd.google-apps.drawing"
	MimeVid          = "application/vnd.google-apps.vid"
	MimeForm         = "application/vnd.google-apps.form"
	MimeSite         = "application/vnd.google-apps.site"
	MimeMap          = "application/vnd.google-apps.map"
	MimeJam          = "application/vnd.google-apps.jam"
	MimeScript       = "application/vnd.google-apps.script"
	MimeGooglePrefix = "application/vnd.google-apps."

	ExportMimeDocx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
	ExportMimeXlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
	ExportMimePptx = "application/vnd.openxmlformats-officedocument.presentationml.presentation"
	ExportMimeSvg  = "image/svg+xml"
	ExportMimeMp4  = "video/mp4"
)

// User-actionable error sentinels.
var (
	// ErrPolicyEnforced reports that Google rejected consent or token exchange
	// with policy_enforced (Google Advanced Protection).
	ErrPolicyEnforced error = serverutil.NewHttpError(
		http.StatusForbidden,
		"this Google account is enrolled in Google Advanced Protection (policy_enforced) and cannot authorize Google Drive access; use Google Takeout import (#904) instead",
	)
	// ErrDiskFull reports that the destination drive does not have enough free
	// space to continue. The checkpoint and refresh token remain intact so the
	// user can free space and resume.
	ErrDiskFull = errors.New("destination drive is full; free space and resume the import")
	// ErrDestinationForbidden reports that the caller cannot write to the
	// selected drive.
	ErrDestinationForbidden error = serverutil.NewHttpError(
		http.StatusForbidden,
		"you can't save files to that drive",
	)
	// ErrDriveNotFound reports that the selected destination drive is missing.
	ErrDriveNotFound error = serverutil.NewHttpError(
		http.StatusNotFound,
		"the selected destination drive was not found",
	)
	// ErrAuthSessionNotFound reports an unknown or expired PKCE state token.
	ErrAuthSessionNotFound error = serverutil.NewHttpError(
		http.StatusBadRequest,
		"the Google authorization session expired or was not found; start authorization again",
	)
	// ErrRelayNotConfigured reports a relay sign-in attempt when no relay is
	// configured on this Quark.
	ErrRelayNotConfigured error = serverutil.NewHttpError(
		http.StatusBadRequest,
		"Google Drive relay sign-in is not configured on this Quark",
	)
	// ErrTokenMissing reports a resume attempt whose refresh token file is no
	// longer on disk.
	ErrTokenMissing error = serverutil.NewHttpError(
		http.StatusConflict,
		"the Google Drive authorization credential is no longer present; start a new import",
	)
	// ErrChecksumMismatch reports that a downloaded blob's MD5 checksum did not
	// match Drive metadata.
	ErrChecksumMismatch = errors.New("downloaded file checksum did not match Google Drive metadata")
)

// JobParams is stored in jobs.params for a google-drive-import job.
// Serial and RelPath use the names jobutil.Job.Source reads. TokenID is an
// opaque handle to the on-disk token file in <DataDir>/gdrive-tokens/ and is
// redacted from public job responses. No OAuth secrets are stored here.
type JobParams struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	TokenID string `json:"tokenId,omitempty"`
}

// JobDetail is stored in jobs.detail so clients can display live import phase,
// progress counts, bytes, free-space estimates, and pause/error context.
type JobDetail struct {
	Phase                 string `json:"phase"`
	DestinationSerial     string `json:"destinationSerial"`
	DestinationPath       string `json:"destinationPath"`
	ReportPath            string `json:"reportPath,omitempty"`
	TotalFiles            int    `json:"totalFiles"`
	CompletedFiles        int    `json:"completedFiles"`
	ExportedFiles         int    `json:"exportedFiles"`
	SkippedFiles          int    `json:"skippedFiles"`
	FailedFiles           int    `json:"failedFiles"`
	BlobBytesTotal        int64  `json:"blobBytesTotal"`
	BytesWritten          int64  `json:"bytesWritten"`
	FreeSpaceBytes        uint64 `json:"freeSpaceBytes"`
	RequiredBytesEstimate int64  `json:"requiredBytesEstimate"`
	CurrentFile           string `json:"currentFile,omitempty"`
	RateLimited           bool   `json:"rateLimited,omitempty"`
	Message               string `json:"message,omitempty"`
}

// Config configures Google Drive endpoints, HTTP transport, concurrency, and
// token custody. Zero values fall back to production defaults so tests can
// inject httptest servers, fake clocks, and temporary token directories.
type Config struct {
	APIBaseURL         string
	OAuthBaseURL       string
	AuthEndpoint       string
	RelayClientID      string
	RelayURL           string
	TokenDir           string
	HTTPClient         *http.Client
	Now                func() time.Time
	Sleep              func(ctx context.Context, d time.Duration) error
	FreeSpace          func(ctx context.Context) (uint64, error)
	MinFreeBytes       uint64
	BlobConcurrency    int
	ConvertConcurrency int
}

// Service holds the stateless configuration and per-process PKCE session store
// shared between HTTP routes and the background job handler.
type Service struct {
	Config     Config
	AuthStore  *PendingAuthStore
	TokenStore *TokenStore
}

// NewService constructs a Service populated with environment relay settings
// when not overridden in cfg.
func NewService(cfg Config) *Service {
	envClientID, envRelayURL := EnvRelayConfig()
	if cfg.RelayClientID == "" {
		cfg.RelayClientID = envClientID
	}
	if cfg.RelayURL == "" {
		cfg.RelayURL = envRelayURL
	}
	if cfg.APIBaseURL == "" {
		cfg.APIBaseURL = DefaultAPIBaseURL
	}
	if cfg.OAuthBaseURL == "" {
		cfg.OAuthBaseURL = DefaultOAuthBaseURL
	}
	if cfg.AuthEndpoint == "" {
		cfg.AuthEndpoint = DefaultAuthEndpoint
	}
	if cfg.HTTPClient == nil {
		cfg.HTTPClient = &http.Client{}
	}
	if cfg.Now == nil {
		cfg.Now = time.Now
	}
	if cfg.Sleep == nil {
		cfg.Sleep = defaultSleep
	}
	if cfg.BlobConcurrency <= 0 {
		cfg.BlobConcurrency = DefaultBlobConcurrency
	}
	if cfg.ConvertConcurrency <= 0 {
		cfg.ConvertConcurrency = DefaultConvertConcurrency
	}
	if cfg.MinFreeBytes == 0 {
		cfg.MinFreeBytes = DefaultMinFreeBytes
	}
	return &Service{
		Config:     cfg,
		AuthStore:  NewPendingAuthStore(cfg.Now),
		TokenStore: NewTokenStore(cfg.TokenDir),
	}
}

// RelayConfigured reports whether operator relay OAuth settings are configured.
func (s *Service) RelayConfigured() bool {
	return s.Config.RelayClientID != "" && s.Config.RelayURL != ""
}

func defaultSleep(ctx context.Context, d time.Duration) error {
	if d <= 0 {
		return ctx.Err()
	}
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}
