// cspell:ignore autofocus

package shares

import (
	"context"
	"database/sql"
	"errors"
	"html"
	"log/slog"
	"mime"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"golang.org/x/crypto/bcrypt"
)

const (
	// sharePasswordHeader lets non-browser clients send the share password
	// without placing it in the URL query string.
	sharePasswordHeader = "X-Share-Password"

	// maxPasswordFormBytes caps POST /s/:token password form bodies.
	maxPasswordFormBytes = 4096

	// pageCSP locks down HTML error and password-prompt pages served at /s/:token.
	pageCSP = "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'"

	// downloadCSP isolates downloaded files from the Quark app's origin.
	downloadCSP = "sandbox"
)

// serveShare answers a visitor opening /s/:token with no Quark session.
func (r *router) serveShare(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.Header("Referrer-Policy", "no-referrer")
	c.Header("X-Content-Type-Options", "nosniff")

	if r.deps.AuthRateLimiter != nil && !r.deps.AuthRateLimiter.Allow(ratelimitutil.ExtractIP(c.ClientIP())) {
		renderStatus(c, http.StatusTooManyRequests, "Please wait a moment",
			"Too many requests right now. Please wait a minute and try again.",
			gin.H{"error": "Too many requests. Please slow down."})
		return
	}

	if r.deps.Database == nil {
		renderStatus(c, http.StatusServiceUnavailable, "Service unavailable",
			"This Quark is starting up. Please try again in a moment.",
			gin.H{"error": "Service unavailable."})
		return
	}

	ctx := c.Request.Context()
	token := c.Param("token")
	link, err := r.deps.Database.Queries.GetShareLinkByToken(ctx, token)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && link.Kind != LinkKindDownload) {
		RenderStatus(c, http.StatusNotFound, "Link not found",
			"This share link could not be found. It may have been removed.",
			gin.H{"error": "This share link could not be found."})
		return
	}
	if err != nil {
		slog.Error("shares: failed to look up share link", "err", err)
		renderStatus(c, http.StatusInternalServerError, "Something went wrong",
			"This Quark could not open the link right now. Please try again later.",
			gin.H{"error": "Internal server error."})
		return
	}

	// Enforce expiry before password check and before touching disk so an
	// expired link always answers 410 Gone and never reveals file data.
	now := r.deps.now()
	if IsExpiredAt(now, link.ExpiresAt) {
		payload := gin.H{
			"error":   "This share link has expired.",
			"expired": true,
		}
		if link.ExpiresAt.Valid {
			payload["expiredAt"] = link.ExpiresAt.Time.UTC().Format(time.RFC3339)
		}
		renderStatus(c, http.StatusGone, "This link has expired",
			"The share link you opened is no longer active. Ask the person who shared it to send you a new link.",
			payload)
		return
	}

	if link.PasswordHash != "" {
		password, provided := extractSharePassword(c)
		if !provided {
			renderPasswordPrompt(c, "")
			return
		}
		if bcrypt.CompareHashAndPassword([]byte(link.PasswordHash), []byte(password)) != nil {
			renderPasswordPrompt(c, "That password didn't work. Please try again.")
			return
		}
	}

	if storageutil.IsTrashPath(link.RelPath) {
		renderStatus(c, http.StatusNotFound, "Link not found",
			"This shared item is no longer available.",
			gin.H{"error": "This shared item is no longer available."})
		return
	}

	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, link.DeviceSerial)
	if err != nil {
		renderStatus(c, http.StatusNotFound, "Link not found",
			"This shared item is not available right now. Its storage drive may be disconnected.",
			gin.H{"error": "This shared item is not available right now."})
		return
	}

	info, err := fsys.Stat(ctx, link.RelPath)
	if errors.Is(err, vfs.ErrNotFound) {
		renderStatus(c, http.StatusNotFound, "Link not found",
			"This shared item is no longer available.",
			gin.H{"error": "This shared item is no longer available."})
		return
	}
	if err != nil {
		slog.Error("shares: failed to stat shared target", "id", link.ID, "err", err)
		renderStatus(c, http.StatusInternalServerError, "Something went wrong",
			"This Quark could not open the shared item right now.",
			gin.H{"error": "Internal server error."})
		return
	}

	marked, err := r.deps.Database.Queries.ListPrivatePhotosUnder(ctx, db.ListPrivatePhotosUnderParams{
		DeviceSerial: link.DeviceSerial,
		RelPath:      link.RelPath,
	})
	if err != nil {
		slog.Error("shares: failed to check private photos", "id", link.ID, "err", err)
		renderStatus(c, http.StatusInternalServerError, "Something went wrong",
			"This Quark could not open the shared item right now.",
			gin.H{"error": "Internal server error."})
		return
	}

	if info.IsDir {
		r.serveSharedFolder(ctx, c, link, fsys, info, marked)
		return
	}

	canonicalTarget := accessutil.Canonical(link.RelPath)
	if slices.Contains(marked, canonicalTarget) {
		renderStatus(c, http.StatusNotFound, "Link not found",
			"This shared item is no longer available.",
			gin.H{"error": "This shared item is no longer available."})
		return
	}

	opened, err := files.OpenStripped(files.OpenStrippedParams{
		Ctx:      ctx,
		FS:       fsys,
		FilePath: link.RelPath,
		Info:     info,
		Options:  photos.StripOptions{Location: true},
	})
	if err != nil {
		var gone *files.NotFoundError
		if errors.Is(err, vfs.ErrNotFound) || errors.As(err, &gone) || errors.Is(err, photos.ErrCannotStrip) {
			renderStatus(c, http.StatusNotFound, "Link not found",
				"This shared item is no longer available.",
				gin.H{"error": "This shared item is no longer available."})
			return
		}
		slog.Error("shares: failed to open shared file", "id", link.ID, "err", err)
		renderStatus(c, http.StatusInternalServerError, "Something went wrong",
			"This Quark could not open the shared file right now.",
			gin.H{"error": "Internal server error."})
		return
	}
	defer opened.Source.Close()

	if c.Request.Method != http.MethodHead {
		if recErr := r.deps.Database.Queries.RecordShareLinkAccess(ctx, link.ID); recErr != nil {
			slog.Warn("shares: failed to record share link access", "id", link.ID, "err", recErr)
		}
	}

	c.Header("Content-Security-Policy", downloadCSP)
	c.Header("Content-Disposition", attachmentHeader(info.Name))
	if info.MimeType != "" {
		c.Header("Content-Type", info.MimeType)
	}
	http.ServeContent(c.Writer, c.Request, info.Name, info.ModTime, opened.File)
}

func (r *router) serveSharedFolder(
	ctx context.Context,
	c *gin.Context,
	link db.GetShareLinkByTokenRow,
	fsys vfs.VFS,
	info vfs.FileInfo,
	marked []string,
) {
	zipName := info.Name + ".zip"
	if c.Request.Method == http.MethodHead {
		c.Header("Content-Security-Policy", downloadCSP)
		c.Header("Content-Disposition", attachmentHeader(zipName))
		c.Header("Content-Type", "application/zip")
		c.Status(http.StatusOK)
		return
	}

	folderAccess, err := accessutil.FolderReader(r.deps.Storage, link.DeviceSerial, link.RelPath)
	if err != nil {
		slog.Error("shares: failed to build folder reader", "id", link.ID, "err", err)
		renderStatus(c, http.StatusInternalServerError, "Something went wrong",
			"This Quark could not open the shared folder right now.",
			gin.H{"error": "Internal server error."})
		return
	}

	if r.deps.ZipSlots != nil {
		release, ok := r.deps.ZipSlots.Acquire(ctx)
		if !ok {
			renderStatus(c, http.StatusServiceUnavailable, "Server is busy",
				"Too many folder downloads are running right now. Please try again in a moment.",
				gin.H{"error": "Server busy, please retry."})
			return
		}
		defer release()
	}

	if recErr := r.deps.Database.Queries.RecordShareLinkAccess(ctx, link.ID); recErr != nil {
		slog.Warn("shares: failed to record share link access", "id", link.ID, "err", recErr)
	}

	c.Writer.Header().Set("Content-Security-Policy", downloadCSP)
	c.Writer.Header().Set("Content-Disposition", attachmentHeader(zipName))
	c.Writer.Header().Set("Content-Type", "application/zip")
	privateView := visibilityutil.PrivateView(link.DeviceSerial, marked)
	if err := files.ZipVFSDir(ctx, fsys, link.RelPath, info.Name, folderAccess, privateView, photos.StripOptions{Location: true}, c.Writer); err != nil {
		slog.Error("shares: failed to stream shared folder zip", "id", link.ID, "err", err)
	}
}

func extractSharePassword(c *gin.Context) (string, bool) {
	if hdr := c.GetHeader(sharePasswordHeader); hdr != "" {
		return hdr, true
	}
	if c.Request.Method == http.MethodPost {
		c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxPasswordFormBytes)
		if err := c.Request.ParseForm(); err == nil {
			if values, ok := c.Request.PostForm["password"]; ok && len(values) > 0 && values[0] != "" {
				return values[0], true
			}
		}
	}
	return "", false
}

func attachmentHeader(filename string) string {
	formatted := mime.FormatMediaType("attachment", map[string]string{"filename": filename})
	if formatted != "" {
		return formatted
	}
	return "attachment"
}

// WantsJSON reports whether the caller explicitly asked for JSON rather than
// HTML, used by public link endpoints to serve plain HTML to browsers and JSON
// to API clients.
func WantsJSON(c *gin.Context) bool {
	accept := strings.ToLower(c.GetHeader("Accept"))
	return strings.Contains(accept, "application/json") && !strings.Contains(accept, "text/html")
}

// RenderStatus writes a plain, self-contained HTML status page (or JSON when
// WantsJSON is true) with locked-down security headers.
func RenderStatus(c *gin.Context, status int, title, body string, jsonPayload gin.H) {
	if WantsJSON(c) {
		c.JSON(status, jsonPayload)
		return
	}
	c.Header("Content-Security-Policy", pageCSP)
	c.Data(status, "text/html; charset=utf-8", []byte(buildStatusHTML(title, body)))
}

func renderStatus(c *gin.Context, status int, title, body string, jsonPayload gin.H) {
	RenderStatus(c, status, title, body, jsonPayload)
}

func renderPasswordPrompt(c *gin.Context, errorMsg string) {
	if WantsJSON(c) {
		msg := "This share link requires a password."
		if errorMsg != "" {
			msg = errorMsg
		}
		c.JSON(http.StatusUnauthorized, gin.H{
			"error":            msg,
			"passwordRequired": true,
		})
		return
	}
	c.Header("Content-Security-Policy", pageCSP)
	c.Data(http.StatusUnauthorized, "text/html; charset=utf-8", []byte(buildPasswordHTML(errorMsg)))
}

func buildStatusHTML(title, body string) string {
	return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>` + html.EscapeString(title) + `</title>
<style>
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:24px;font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif;background:#f7f7f8;color:#1b1d21}
main{max-width:440px;width:100%;background:#fff;border:1px solid #e2e5ea;border-radius:14px;padding:28px;box-sizing:border-box}
h1{margin:0 0 12px;font-size:1.35rem;line-height:1.3}
p{margin:0;font-size:1rem;line-height:1.55;color:#4b5260}
@media (prefers-color-scheme:dark){body{background:#121417;color:#eef1f6}main{background:#1b1f24;border-color:#2d333c}p{color:#b5beca}}
</style>
</head>
<body><main><h1>` + html.EscapeString(title) + `</h1><p>` + html.EscapeString(body) + `</p></main></body>
</html>`
}

func buildPasswordHTML(errorMsg string) string {
	errBlock := ""
	if errorMsg != "" {
		errBlock = `<p class="err" role="alert">` + html.EscapeString(errorMsg) + `</p>`
	}
	return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Password required</title>
<style>
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:24px;font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif;background:#f7f7f8;color:#1b1d21}
main{max-width:440px;width:100%;background:#fff;border:1px solid #e2e5ea;border-radius:14px;padding:28px;box-sizing:border-box}
h1{margin:0 0 10px;font-size:1.35rem;line-height:1.3}
p{margin:0 0 18px;font-size:1rem;line-height:1.55;color:#4b5260}
label{display:block;font-weight:600;margin-bottom:6px;font-size:.95rem}
input{width:100%;padding:12px;font-size:1rem;border:1px solid #c9cfd8;border-radius:8px;box-sizing:border-box;margin-bottom:16px}
button{width:100%;padding:12px 16px;font-size:1rem;font-weight:600;border:0;border-radius:8px;background:#2563eb;color:#fff;cursor:pointer}
.err{color:#b91c1c;font-weight:500;margin-bottom:14px}
@media (prefers-color-scheme:dark){body{background:#121417;color:#eef1f6}main{background:#1b1f24;border-color:#2d333c}p{color:#b5beca}input{background:#121417;color:#eef1f6;border-color:#3a424d}.err{color:#fca5a5}}
</style>
</head>
<body><main>
<h1>Password required</h1>
<p>Enter the password to open this shared item.</p>
` + errBlock + `<form method="post">
<label for="password">Password</label>
<input id="password" name="password" type="password" autocomplete="current-password" required autofocus>
<button type="submit">Download</button>
</form>
</main></body>
</html>`
}
