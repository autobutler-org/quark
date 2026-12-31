// cspell:ignore enctype maxlength nowrap

package albums

import (
	"database/sql"
	"errors"
	"fmt"
	"html"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/shares"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

const (
	// guestUploadPageCSP permits only inline styling and the page's self-contained
	// upload script connecting back to its own origin. No external resources,
	// frames, or third-party scripts are ever allowed.
	guestUploadPageCSP = "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; form-action 'self'; frame-ancestors 'none'"

	// maxGuestFormFilesPerRequest caps how many file parts one multipart form
	// submission may carry.
	maxGuestFormFilesPerRequest = 25

	// maxGuestFormFieldsPerRequest caps how many parts that are not files one
	// submission may carry. The page sends one, the guest's name.
	maxGuestFormFieldsPerRequest = 10

	// maxGuestFormOverheadBytes is what a submission may carry beside its
	// files: part headers, boundaries and the guest's name.
	maxGuestFormOverheadBytes = 1 << 20

	// maxGuestNameFormBytes bounds the guestName multipart field.
	maxGuestNameFormBytes = 512
)

// RegisterGuestUploads mounts the unauthenticated write-only guest upload
// routes at /u/:token and /u/:token/upload outside /api. No read, list, or
// delete route is registered under /u/.
func RegisterGuestUploads(engine *gin.Engine, deps Deps) {
	deps.guestSpace = &guestSpace{}
	r := &router{deps: deps}
	engine.GET(GuestUploadPublicPrefix+":token", r.serveGuestUploadPage)
	engine.POST(GuestUploadPublicPrefix+":token", r.handleGuestUpload)
	engine.POST(GuestUploadPublicPrefix+":token/upload", r.handleGuestUpload)
}

func setGuestSecurityHeaders(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.Header("Referrer-Policy", "no-referrer")
	c.Header("X-Content-Type-Options", "nosniff")
	c.Header("X-Frame-Options", "DENY")
}

// loadPublicGuestLink validates rate limits, database readiness, token lookup,
// expiry, owner status, and target path safety. It returns the active link row
// or writes the appropriate error page/JSON response and returns ok=false.
func (r *router) loadPublicGuestLink(c *gin.Context, isUpload bool) (db.GetGuestUploadLinkByTokenRow, bool) {
	setGuestSecurityHeaders(c)

	ip := ratelimitutil.ExtractIP(c.ClientIP())
	if r.deps.AuthRateLimiter != nil && !r.deps.AuthRateLimiter.Allow(ip) {
		c.Header("Retry-After", "60")
		shares.RenderStatus(c, http.StatusTooManyRequests, "Please wait a moment",
			"Too many requests right now. Please wait a minute and try again.",
			gin.H{"error": "Too many requests. Please slow down."})
		return db.GetGuestUploadLinkByTokenRow{}, false
	}

	if r.deps.Database == nil {
		shares.RenderStatus(c, http.StatusServiceUnavailable, "Service unavailable",
			"This Quark is starting up. Please try again in a moment.",
			gin.H{"error": "Service unavailable."})
		return db.GetGuestUploadLinkByTokenRow{}, false
	}

	token := c.Param("token")
	link, err := r.deps.Database.Queries.GetGuestUploadLinkByToken(c.Request.Context(), token)
	if errors.Is(err, sql.ErrNoRows) {
		shares.RenderStatus(c, http.StatusNotFound, "Link not found",
			"This upload link could not be found. It may have been removed.",
			gin.H{"error": "This upload link could not be found."})
		return db.GetGuestUploadLinkByTokenRow{}, false
	}
	if err != nil {
		slog.Error("guest_upload: failed to look up link", "err", err)
		shares.RenderStatus(c, http.StatusInternalServerError, "Something went wrong",
			"This Quark could not open the upload link right now. Please try again later.",
			gin.H{"error": "Internal server error."})
		return db.GetGuestUploadLinkByTokenRow{}, false
	}

	now := r.deps.now()
	if shares.IsExpiredAt(now, link.ExpiresAt) {
		payload := gin.H{
			"error":   "This upload link has expired.",
			"expired": true,
		}
		if link.ExpiresAt.Valid {
			payload["expiredAt"] = link.ExpiresAt.Time.UTC().Format(time.RFC3339)
		}
		shares.RenderStatus(c, http.StatusGone, "This link has expired",
			"This upload link is no longer active. Ask the person who sent it to send you a new link.",
			payload)
		return db.GetGuestUploadLinkByTokenRow{}, false
	}

	if link.OwnerStatus != authutil.StatusActive ||
		link.AlbumSmartType.Valid ||
		link.AlbumRules.Valid ||
		storageutil.IsTrashPath(link.RelPath) ||
		shares.IsBroadRoot(link.DeviceSerial, link.RelPath) {
		shares.RenderStatus(c, http.StatusNotFound, "Link not found",
			"This upload link is no longer available.",
			gin.H{"error": "This upload link is no longer available."})
		return db.GetGuestUploadLinkByTokenRow{}, false
	}

	if isUpload && r.deps.GuestUploadRateLimiter != nil {
		// Enforce both per-IP and per-link buckets so one guest or one shared
		// link cannot overwhelm a home Quark.
		if !r.deps.GuestUploadRateLimiter.Allow("ip:"+ip) ||
			!r.deps.GuestUploadRateLimiter.Allow(fmt.Sprintf("link:%d", link.ID)) {
			c.Header("Retry-After", "5")
			shares.RenderStatus(c, http.StatusTooManyRequests, "Please wait a moment",
				"Too many uploads at once. Please wait a few seconds and try again.",
				gin.H{"error": "Too many uploads right now. Please wait a few seconds and try again."})
			return db.GetGuestUploadLinkByTokenRow{}, false
		}
	}

	return link, true
}

func (r *router) serveGuestUploadPage(c *gin.Context) {
	link, ok := r.loadPublicGuestLink(c, false)
	if !ok {
		return
	}
	remaining := max(link.MaxUploads-link.UploadedCount, 0)
	if shares.WantsJSON(c) {
		c.JSON(http.StatusOK, gin.H{
			"albumName":     link.AlbumName,
			"maxFileBytes":  r.deps.maxGuestFileBytes(),
			"remaining":     remaining,
			"maxUploads":    link.MaxUploads,
			"uploadedCount": link.UploadedCount,
		})
		return
	}
	c.Header("Content-Security-Policy", guestUploadPageCSP)
	c.Data(http.StatusOK, "text/html; charset=utf-8", []byte(buildGuestUploadHTML(link, r.deps.maxGuestFileBytes(), "", "")))
}

func (r *router) handleGuestUpload(c *gin.Context) {
	link, ok := r.loadPublicGuestLink(c, true)
	if !ok {
		return
	}
	if r.deps.BeginDirectUpload != nil {
		done := r.deps.BeginDirectUpload()
		defer done()
	}

	// No submission is larger than the files it may carry, or than what the
	// link has left. The per-file and per-link limits are reached first by a
	// file, so this one stops only what those do not count.
	filesLimit := min(maxGuestFormFilesPerRequest*r.deps.maxGuestFileBytes(), max(link.MaxBytes-link.UploadedBytes, 0))
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, filesLimit+maxGuestFormOverheadBytes)

	reader, err := c.Request.MultipartReader()
	if err != nil {
		r.renderGuestUploadError(c, link, http.StatusBadRequest, "Please choose at least one photo or video to add.")
		return
	}

	guestName := sanitizeGuestName(c.GetHeader("X-Guest-Name"))
	var uploaded []GuestUploadResult
	var firstErr error
	fileParts, fieldParts := 0, 0

	for {
		part, nextErr := reader.NextPart()
		if errors.Is(nextErr, io.EOF) {
			break
		}
		if nextErr != nil {
			firstErr = serverutil.NewHttpError(http.StatusBadRequest, "upload was interrupted before it finished")
			if _, tooLarge := errors.AsType[*http.MaxBytesError](nextErr); tooLarge {
				firstErr = errGuestRequestTooLarge
			}
			break
		}

		formName, fileName := part.FormName(), part.FileName()
		isFile := (formName == "files" || formName == "file") && fileName != ""
		if !isFile {
			fieldParts++
			if fieldParts > maxGuestFormFieldsPerRequest {
				firstErr = errGuestTooManyFields
				break
			}
		}
		if formName == "guestName" || formName == "name" {
			raw, _ := io.ReadAll(io.LimitReader(part, maxGuestNameFormBytes))
			part.Close()
			if cleaned := sanitizeGuestName(string(raw)); cleaned != "" {
				guestName = cleaned
			}
			continue
		}

		if !isFile {
			part.Close()
			continue
		}

		fileParts++
		if fileParts > maxGuestFormFilesPerRequest {
			part.Close()
			if firstErr == nil {
				firstErr = serverutil.NewHttpError(http.StatusBadRequest, "please upload up to 25 photos at a time")
			}
			break
		}

		res, saveErr := SaveGuestUpload(c.Request.Context(), r.deps, link, fileName, guestName, part)
		part.Close()
		if saveErr != nil {
			firstErr = saveErr
			break
		}
		// Keep in-memory view of link counters current across multiple parts in one form.
		link.UploadedCount = res.UploadedCount
		link.UploadedBytes += res.Size
		uploaded = append(uploaded, res)
	}

	if len(uploaded) == 0 {
		if firstErr == nil {
			r.renderGuestUploadError(c, link, http.StatusBadRequest, "Please choose at least one photo or video to add.")
			return
		}
		status, msg := guestUploadHTTPStatus(firstErr)
		r.renderGuestUploadError(c, link, status, msg)
		return
	}

	if firstErr != nil {
		status, msg := guestUploadHTTPStatus(firstErr)
		if shares.WantsJSON(c) {
			c.JSON(status, gin.H{
				"error":    msg,
				"uploaded": uploaded,
			})
			return
		}
		c.Header("Content-Security-Policy", guestUploadPageCSP)
		c.Data(status, "text/html; charset=utf-8", []byte(buildGuestUploadHTML(
			link,
			r.deps.maxGuestFileBytes(),
			fmt.Sprintf("Added %d photo(s), then stopped: %s", len(uploaded), msg),
			"",
		)))
		return
	}

	if shares.WantsJSON(c) {
		c.JSON(http.StatusCreated, gin.H{
			"uploaded":      uploaded,
			"uploadedCount": link.UploadedCount,
			"maxUploads":    link.MaxUploads,
		})
		return
	}
	notice := "Added 1 photo to " + link.AlbumName + ". Thank you!"
	if len(uploaded) > 1 {
		notice = fmt.Sprintf("Added %d photos to %s. Thank you!", len(uploaded), link.AlbumName)
	}
	c.Header("Content-Security-Policy", guestUploadPageCSP)
	c.Data(http.StatusCreated, "text/html; charset=utf-8", []byte(buildGuestUploadHTML(link, r.deps.maxGuestFileBytes(), "", notice)))
}

func (r *router) renderGuestUploadError(c *gin.Context, link db.GetGuestUploadLinkByTokenRow, status int, msg string) {
	if shares.WantsJSON(c) {
		c.JSON(status, gin.H{"error": msg})
		return
	}
	c.Header("Content-Security-Policy", guestUploadPageCSP)
	c.Data(status, "text/html; charset=utf-8", []byte(buildGuestUploadHTML(link, r.deps.maxGuestFileBytes(), msg, "")))
}

func guestUploadHTTPStatus(err error) (int, string) {
	var httpErr *serverutil.HttpError
	if errors.As(err, &httpErr) {
		return httpErr.StatusCode, capitalizeSentence(httpErr.Message)
	}
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
		return guestUploadHTTPStatus(errGuestRequestTooLarge)
	}
	if errors.Is(err, vfs.ErrNotFound) {
		return http.StatusNotFound, "The album's storage drive isn't connected right now."
	}
	if errors.Is(err, vfs.ErrConflict) {
		return http.StatusConflict, "Too many files with that same name. Please rename the file and try again."
	}
	slog.Error("guest_upload: unexpected error saving upload", "err", err)
	return http.StatusInternalServerError, "This Quark couldn't save that photo right now. Please try again."
}

func capitalizeSentence(s string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return s
	}
	out := strings.ToUpper(s[:1]) + s[1:]
	if !strings.HasSuffix(out, ".") && !strings.HasSuffix(out, "!") && !strings.HasSuffix(out, "?") {
		out += "."
	}
	return out
}

func buildGuestUploadHTML(link db.GetGuestUploadLinkByTokenRow, maxFileBytes int64, errMsg, okMsg string) string {
	albumEsc := html.EscapeString(link.AlbumName)
	tokenEsc := html.EscapeString(link.Token)
	remaining := max(link.MaxUploads-link.UploadedCount, 0)
	full := remaining == 0 || link.UploadedBytes >= link.MaxBytes
	maxFileMB := max(maxFileBytes/(1<<20), 1)

	banner := ""
	if errMsg != "" {
		banner = `<div class="banner err" role="alert">` + html.EscapeString(errMsg) + `</div>`
	} else if okMsg != "" {
		banner = `<div class="banner ok" role="status">` + html.EscapeString(okMsg) + `</div>`
	}

	disabledAttr := ""
	quotaLine := fmt.Sprintf("Photos and videos only, up to %d MB each.", maxFileMB)
	if full {
		disabledAttr = " disabled"
		quotaLine = "This upload link is full and can't take any more photos."
	}

	return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Add photos to ` + albumEsc + `</title>
<style>
:root{color-scheme:light dark}
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:20px;font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif;background:#f7f7f8;color:#1b1d21}
main{max-width:480px;width:100%;background:#fff;border:1px solid #e2e5ea;border-radius:16px;padding:28px;box-sizing:border-box}
h1{margin:0 0 10px;font-size:1.5rem;line-height:1.25}
p.lead{margin:0 0 18px;font-size:1rem;line-height:1.55;color:#4b5260}
label{display:block;font-weight:600;margin-bottom:6px;font-size:1rem}
input[type=text]{width:100%;padding:12px 14px;font-size:1rem;border:1px solid #c9cfd8;border-radius:10px;box-sizing:border-box;margin-bottom:6px;background:inherit;color:inherit}
.hint{margin:0 0 18px;font-size:.9rem;color:#5a6270;line-height:1.45}
.picker{display:block;width:100%;padding:20px 16px;border:2px dashed #9aa5b4;border-radius:12px;text-align:center;cursor:pointer;box-sizing:border-box;margin-bottom:14px;font-size:1rem;font-weight:600}
.picker input{display:block;margin:10px auto 0;max-width:100%;font-size:.95rem}
button{width:100%;padding:14px 18px;font-size:1.05rem;font-weight:600;border:0;border-radius:10px;background:#2563eb;color:#fff;cursor:pointer}
button:disabled{opacity:.55;cursor:not-allowed}
.banner{padding:12px 14px;border-radius:10px;margin-bottom:16px;font-size:.98rem;line-height:1.45}
.banner.err{background:#fee2e2;color:#991b1b}
.banner.ok{background:#dcfce7;color:#166534}
ul.list{list-style:none;padding:0;margin:16px 0 0}
ul.list li{padding:10px 0;border-top:1px solid #e5e7eb;font-size:.95rem}
.row{display:flex;justify-content:space-between;gap:12px;align-items:center}
.name{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.state{font-weight:600;flex-shrink:0}
.state.done{color:#15803d}
.state.fail{color:#b91c1c}
progress{width:100%;height:8px;margin-top:6px}
.privacy{margin-top:18px;font-size:.88rem;color:#5a6270;line-height:1.45}
@media (prefers-color-scheme:dark){
body{background:#121417;color:#eef1f6}
main{background:#1b1f24;border-color:#2d333c}
p.lead,.hint,.privacy{color:#b5beca}
input[type=text]{border-color:#3a424d;background:#121417}
.picker{border-color:#4b5563}
.banner.err{background:#450a0a;color:#fecaca}
.banner.ok{background:#052e16;color:#bbf7d0}
ul.list li{border-color:#2d333c}
.state.done{color:#86efac}
.state.fail{color:#fca5a5}
}
</style>
</head>
<body>
<main>
<h1>Add photos to ` + albumEsc + `</h1>
<p class="lead">Choose photos or videos from your device to add to this album. No account or sign-in is needed.</p>
` + banner + `
<form id="upload-form" method="post" action="` + GuestUploadPublicPrefix + tokenEsc + `/upload" enctype="multipart/form-data">
<label for="guestName">Your name (optional)</label>
<input id="guestName" name="guestName" type="text" maxlength="80" autocomplete="name" placeholder="For example, Aunt Linda"` + disabledAttr + `>
<p class="hint">Helps the album owner know who shared each photo.</p>
<label class="picker" for="files">Choose photos or videos
<input id="files" name="files" type="file" accept="image/*,video/*" multiple required` + disabledAttr + `>
</label>
<p class="hint">` + html.EscapeString(quotaLine) + `</p>
<button id="submit-btn" type="submit"` + disabledAttr + `>Add photos</button>
</form>
<div id="live-status" aria-live="polite"></div>
<ul id="file-list" class="list"></ul>
<p class="privacy">This link only adds photos to this album. Other photos in the album are private and cannot be viewed or deleted here.</p>
</main>
<script>
(function(){
var form=document.getElementById('upload-form');
var input=document.getElementById('files');
var nameInput=document.getElementById('guestName');
var btn=document.getElementById('submit-btn');
var list=document.getElementById('file-list');
var statusBox=document.getElementById('live-status');
if(!form||!input||!window.XMLHttpRequest||!window.FormData){return;}
form.addEventListener('submit',function(ev){
var files=input.files;
if(!files||!files.length){return;}
ev.preventDefault();
btn.disabled=true;
input.disabled=true;
nameInput.disabled=true;
list.innerHTML='';
statusBox.innerHTML='';
var items=[];
for(var i=0;i<files.length;i++){
var li=document.createElement('li');
var row=document.createElement('div');row.className='row';
var nm=document.createElement('span');nm.className='name';nm.textContent=files[i].name;
var st=document.createElement('span');st.className='state';st.textContent='Waiting';
row.appendChild(nm);row.appendChild(st);
var pr=document.createElement('progress');pr.max=100;pr.value=0;
li.appendChild(row);li.appendChild(pr);
list.appendChild(li);
items.push({file:files[i],state:st,progress:pr});
}
var done=0,failed=0,idx=0;
function next(){
if(idx>=items.length){
btn.disabled=false;input.disabled=false;nameInput.disabled=false;input.value='';
var div=document.createElement('div');
div.className=failed===0?'banner ok':'banner err';
div.setAttribute('role','status');
if(failed===0){
div.textContent=done===1?'Added 1 photo. Thank you!':'Added '+done+' photos. Thank you!';
}else{
div.textContent='Added '+done+' of '+items.length+' photos. '+failed+' could not be added.';
}
statusBox.appendChild(div);
return;
}
var it=items[idx++];
it.state.textContent='Uploading…';
var fd=new FormData();
if(nameInput.value.trim()){fd.append('guestName',nameInput.value.trim());}
fd.append('files',it.file,it.file.name);
var xhr=new XMLHttpRequest();
xhr.open('POST',form.action,true);
xhr.setRequestHeader('Accept','application/json');
xhr.upload.onprogress=function(e){if(e.lengthComputable&&e.total>0){it.progress.value=Math.round((e.loaded/e.total)*100);}};
xhr.onload=function(){
var msg='Could not upload';
try{var body=JSON.parse(xhr.responseText);if(body&&body.error){msg=body.error;}}catch(_){}
if(xhr.status>=200&&xhr.status<300){
it.progress.value=100;it.state.textContent='Added';it.state.className='state done';done++;
}else{
it.state.textContent=msg;it.state.className='state fail';failed++;
}
next();
};
xhr.onerror=function(){it.state.textContent='Connection interrupted';it.state.className='state fail';failed++;next();};
xhr.send(fd);
}
next();
});
})();
</script>
</body>
</html>`
}
