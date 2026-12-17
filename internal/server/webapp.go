package server

import (
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"io/fs"
	"mime"
	"net/http"
	"path"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/andybalholm/brotli"
	"github.com/gin-gonic/gin"
)

// compressibleExts are the web build's text and wasm files, the ones that
// shrink: main.dart.js by ~70%, canvaskit.wasm by ~60% (#3208). Images and
// woff2 fonts are compressed already.
var compressibleExts = map[string]bool{
	".css":  true,
	".html": true,
	".js":   true,
	".json": true,
	".mjs":  true,
	".svg":  true,
	".wasm": true,
}

// webContentTypes types the build's fonts. Go's own table has no font types,
// and mime.TypeByExtension otherwise answers from the host's mime.types, which
// on some systems calls .otf an OpenDocument template. The Quark serves its own
// fonts rather than Google (#4216), so their type is ours to get right.
var webContentTypes = map[string]string{
	".otf":   "font/otf",
	".ttf":   "font/ttf",
	".woff":  "font/woff",
	".woff2": "font/woff2",
}

// buildDirs hold only files the build wrote: the bundle's assets, CanvasKit,
// and web/fonts. A miss in one is a 404, never index.html: the engine reads a
// 404 for a fallback font as "try the next font", and no client route lives
// under them.
var buildDirs = []string{"assets/", "canvaskit/", "fonts/"}

const (
	versionedWebPrefix    = "_v/"
	immutableCacheControl = "public, max-age=31536000, immutable"
)

// webEntryPoints are served only at their unversioned root paths with
// Cache-Control: no-cache so upgrades take effect on the next load (#4218).
var webEntryPoints = map[string]bool{
	"index.html":                true,
	"flutter_bootstrap.js":      true,
	"flutter_service_worker.js": true,
	"manifest.json":             true,
	"version.json":              true,
}

var (
	indexAssetAttrRe = regexp.MustCompile(`(src|href)="([^"]+)"`)
	assetBaseMetaRe  = regexp.MustCompile(`<meta\s+name="quark-asset-base"\s+content=""\s*/?>`)
)

func weakETagFromSum(sum []byte) string {
	return `W/"` + hex.EncodeToString(sum[:16]) + `"`
}

func weakETag(data []byte) string {
	sum := sha256.Sum256(data)
	return weakETagFromSum(sum[:])
}

func hashWebFile(w io.Writer, fsys fs.FS, filePath string) error {
	f, err := fsys.Open(filePath)
	if err != nil {
		return err
	}
	defer f.Close()
	if _, err := io.WriteString(w, filePath+"\x00"); err != nil {
		return err
	}
	if _, err := io.Copy(w, f); err != nil {
		return err
	}
	_, err = io.WriteString(w, "\x00")
	return err
}

func computeWebBuildHash(fsys fs.FS) string {
	h := sha256.New()
	_ = fs.WalkDir(fsys, ".", func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		return hashWebFile(h, fsys, p)
	})
	return hex.EncodeToString(h.Sum(nil)[:8])
}

func rewriteIndexHTML(raw []byte, fsys fs.FS, prefix string) []byte {
	s := assetBaseMetaRe.ReplaceAllStringFunc(string(raw), func(string) string {
		return `<meta name="quark-asset-base" content="` + prefix + `" />`
	})
	s = indexAssetAttrRe.ReplaceAllStringFunc(s, func(match string) string {
		sub := indexAssetAttrRe.FindStringSubmatch(match)
		if len(sub) != 3 {
			return match
		}
		attr, val := sub[1], sub[2]
		if val == "" ||
			strings.HasPrefix(val, "/") ||
			strings.HasPrefix(val, "#") ||
			strings.HasPrefix(val, "$") ||
			strings.HasPrefix(val, "http://") ||
			strings.HasPrefix(val, "https://") ||
			strings.HasPrefix(val, "data:") {
			return match
		}
		clean := strings.TrimPrefix(path.Clean("/"+val), "/")
		if clean == "" || webEntryPoints[clean] {
			return match
		}
		if info, err := fs.Stat(fsys, clean); err != nil || info.IsDir() {
			return match
		}
		return attr + `="` + prefix + clean + `"`
	})
	return []byte(s)
}

// serveWebApp serves the web build in fsys: JSON 404 for unmatched /api/
// paths (so a newer frontend calling an endpoint an older backend lacks never
// gets index.html back, #2970), a file when the path names one, 404 for a
// missing file under buildDirs or stale/invalid /_v/<hash>/ paths, and
// index.html for every other path so Flutter's router can read the URL.
//
// Assets fetched under /_v/<build hash>/... are served with long-lived
// immutable caching (Cache-Control: public, max-age=31536000, immutable).
// Entry points (index.html, flutter_bootstrap.js, manifest.json, version.json,
// flutter_service_worker.js) and unversioned paths carry weak content-hash
// ETags and Cache-Control: no-cache so upgrades are picked up on the next load
// without revalidating every asset (#4218).
//
// Compressible files are compressed as they stream, by Accept-Encoding, so
// nothing is held in memory; a Range request gets the identity bytes.
func serveWebApp(fsys fs.FS) gin.HandlerFunc {
	var (
		buildOnce     sync.Once
		buildHash     string
		versionPrefix string
		indexBody     []byte
		indexETag     string
	)
	initBuild := func() {
		buildOnce.Do(func() {
			buildHash = computeWebBuildHash(fsys)
			versionPrefix = "/" + versionedWebPrefix + buildHash + "/"
			if raw, err := fs.ReadFile(fsys, "index.html"); err == nil {
				indexBody = rewriteIndexHTML(raw, fsys, versionPrefix)
				indexETag = weakETag(indexBody)
			}
		})
	}

	var etags sync.Map // file name → ETag
	etagOf := func(name string) (string, error) {
		if tag, ok := etags.Load(name); ok {
			return tag.(string), nil
		}
		f, err := fsys.Open(name)
		if err != nil {
			return "", err
		}
		defer f.Close()
		h := sha256.New()
		if _, err := io.Copy(h, f); err != nil {
			return "", err
		}
		tag := weakETagFromSum(h.Sum(nil))
		etags.Store(name, tag)
		return tag, nil
	}

	return func(c *gin.Context) {
		reqPath := strings.TrimPrefix(path.Clean("/"+c.Request.URL.Path), "/")
		if reqPath == "api" || strings.HasPrefix(reqPath, "api/") {
			c.JSON(http.StatusNotFound, gin.H{"error": "not found"})
			return
		}
		var (
			name      string
			immutable bool
		)
		if rest, ok := strings.CutPrefix(reqPath, versionedWebPrefix); ok {
			initBuild()
			hash, rel, hasRel := strings.Cut(rest, "/")
			if !hasRel || hash == "" || hash != buildHash || rel == "" || webEntryPoints[rel] {
				c.String(http.StatusNotFound, "404 page not found")
				return
			}
			if info, err := fs.Stat(fsys, rel); err != nil || info.IsDir() {
				c.String(http.StatusNotFound, "404 page not found")
				return
			}
			name = rel
			immutable = true
		} else {
			if reqPath == "_v" {
				c.String(http.StatusNotFound, "404 page not found")
				return
			}
			name = reqPath
			if info, err := fs.Stat(fsys, name); err != nil || info.IsDir() {
				for _, dir := range buildDirs {
					if strings.HasPrefix(name, dir) {
						c.String(http.StatusNotFound, "404 page not found")
						return
					}
				}
				name = "index.html"
			}
		}

		var (
			etag   string
			reader io.ReadSeeker
		)
		if name == "index.html" {
			initBuild()
			if indexBody == nil {
				// No built frontend (dev mode): there is no index.html to fall back to.
				c.String(http.StatusNotFound, "404 page not found")
				return
			}
			etag = indexETag
			reader = bytes.NewReader(indexBody)
		} else {
			var err error
			etag, err = etagOf(name)
			if err != nil {
				c.String(http.StatusNotFound, "404 page not found")
				return
			}
			f, err := fsys.Open(name)
			if err != nil {
				c.String(http.StatusNotFound, "404 page not found")
				return
			}
			defer f.Close()
			rs, ok := f.(io.ReadSeeker)
			if !ok {
				c.String(http.StatusInternalServerError, "500 internal server error")
				return
			}
			reader = rs
		}

		cacheControl := "no-cache"
		if immutable {
			cacheControl = immutableCacheControl
		}

		w, r := c.Writer, c.Request
		w.Header().Set("Cache-Control", cacheControl)
		w.Header().Set("ETag", etag)
		ext := path.Ext(name)
		contentType, ok := webContentTypes[ext]
		if !ok {
			contentType = mime.TypeByExtension(ext)
		}
		if contentType != "" {
			// ServeContent keeps a type already set, and sniffs only without one.
			w.Header().Set("Content-Type", contentType)
		}
		encoding := ""
		if compressibleExts[ext] && r.Header.Get("Range") == "" {
			encoding = acceptedEncoding(r.Header.Get("Accept-Encoding"))
			w.Header().Set("Vary", "Accept-Encoding")
		}
		if encoding == "" {
			// ServeContent answers If-None-Match itself, and Range.
			http.ServeContent(w, r, name, time.Time{}, reader)
			return
		}
		if inm := r.Header.Get("If-None-Match"); inm == "*" || strings.Contains(inm, strings.TrimPrefix(etag, "W/")) {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		w.Header().Set("Content-Encoding", encoding)
		w.WriteHeader(http.StatusOK) // NoRoute starts every response at 404
		var cw io.WriteCloser = gzip.NewWriter(w)
		if encoding == "br" {
			// ponytail: compressed per request; level 5 does canvaskit.wasm in
			// ~0.7 s on x86, and an ETag hit skips it. Precompress at build time
			// if cold loads on a slow board cost too much CPU.
			cw = brotli.NewWriterLevel(w, 5)
		}
		defer cw.Close()
		if r.Method == http.MethodHead {
			return
		}
		_, _ = io.Copy(cw, reader)
	}
}

// acceptedEncoding picks br, else gzip, from an Accept-Encoding header,
// honoring q=0; "" means send the identity bytes. (brotli.HTTPCompressor does
// this too, but its gzip writer panics on repetitive input.)
func acceptedEncoding(header string) string {
	accepted := map[string]bool{}
	for _, part := range strings.Split(header, ",") {
		coding, params, _ := strings.Cut(part, ";")
		q := 1.0
		if v, ok := strings.CutPrefix(strings.TrimSpace(params), "q="); ok {
			q, _ = strconv.ParseFloat(v, 64)
		}
		accepted[strings.ToLower(strings.TrimSpace(coding))] = q > 0
	}
	for _, encoding := range []string{"br", "gzip"} {
		if accepted[encoding] {
			return encoding
		}
	}
	return ""
}
