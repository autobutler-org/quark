package gdrive_test

import (
	"context"
	"crypto/md5"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/gdrive"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func md5Hex(data []byte) string {
	sum := md5.Sum(data)
	return hex.EncodeToString(sum[:])
}

func TestRunImportEndToEndResumeRangeAndExports(t *testing.T) {
	storage := testkit.NewTempStorage(t)
	tokenDir := filepath.Join(t.TempDir(), "gdrive-tokens")

	blobData := []byte("0123456789abcdefghijklmnopqrstuvwxyz-binary-blob-payload")
	blobMD5 := md5Hex(blobData)
	videoData := []byte("fake-uploaded-mp4-bytes")
	videoMD5 := md5Hex(videoData)
	docData := []byte("PK-converted-docx-bytes")
	sheetData := []byte("PK-converted-xlsx-bytes")
	slideData := []byte("PK-converted-pptx-bytes")
	drawData := []byte("<svg>drawing</svg>")
	vidData := []byte("converted-google-vid-mp4")

	var (
		mu              sync.Mutex
		sawRangeHeader  bool
		revokedTokens   []string
		rateLimitHits   atomic.Int32
		blobAttempts    atomic.Int32
		opPollCount     atomic.Int32
		listCalls       atomic.Int32
		exportPathError atomic.Bool
	)

	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Never call files.export!
		if strings.HasSuffix(r.URL.Path, "/export") {
			exportPathError.Store(true)
			http.Error(w, "files.export must never be called", http.StatusBadRequest)
			return
		}

		// OAuth token refresh & revoke.
		switch r.URL.Path {
		case "/token":
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{
				"access_token": "fresh-access-token",
				"expires_in":   3600,
			})
			return
		case "/revoke":
			_ = r.ParseForm()
			mu.Lock()
			revokedTokens = append(revokedTokens, r.FormValue("token"))
			mu.Unlock()
			w.WriteHeader(http.StatusOK)
			return
		}

		if r.Header.Get("Authorization") != "Bearer fresh-access-token" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}

		// Paginated files.list.
		if r.Method == http.MethodGet && r.URL.Path == "/drive/v3/files" {
			q := r.URL.Query()
			if q.Get("corpora") != "user" || q.Get("spaces") != "drive" ||
				q.Get("includeItemsFromAllDrives") != "false" || q.Get("supportsAllDrives") != "false" ||
				!strings.Contains(q.Get("q"), "'me' in owners") || !strings.Contains(q.Get("q"), "trashed = false") {
				http.Error(w, "unexpected list query: "+r.URL.RawQuery, http.StatusBadRequest)
				return
			}
			listCalls.Add(1)
			w.Header().Set("Content-Type", "application/json")
			if q.Get("pageToken") == "" {
				_ = json.NewEncoder(w).Encode(map[string]any{
					"nextPageToken": "page-2",
					"files": []gdrive.DriveFile{
						{ID: "fld-1", Name: "Work", MimeType: gdrive.MimeFolder, Parents: []string{"root"}},
						{ID: "blob-1", Name: "archive.bin", MimeType: "application/octet-stream", Size: strconv.Itoa(len(blobData)), MD5Checksum: blobMD5, HeadRevisionID: "rev-1", ModifiedTime: "2026-01-15T12:00:00Z", Parents: []string{"fld-1"}},
						{ID: "video-1", Name: "clip.mp4", MimeType: "video/mp4", Size: strconv.Itoa(len(videoData)), MD5Checksum: videoMD5, HeadRevisionID: "rev-v1", Parents: []string{"fld-1"}},
						{ID: "doc-1", Name: "Plan", MimeType: gdrive.MimeDocument, HeadRevisionID: "rev-d1", Parents: []string{"fld-1"}},
						{ID: "sheet-1", Name: "Numbers", MimeType: gdrive.MimeSpreadsheet, HeadRevisionID: "rev-s1", Parents: []string{"fld-1"}},
					},
				})
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"files": []gdrive.DriveFile{
					{ID: "slide-1", Name: "Pitch", MimeType: gdrive.MimePresentation, HeadRevisionID: "rev-p1", Parents: []string{"fld-1"}},
					{ID: "draw-1", Name: "Sketch", MimeType: gdrive.MimeDrawing, HeadRevisionID: "rev-dr1", Parents: []string{"fld-1"}},
					{ID: "vid-1", Name: "Explainer", MimeType: gdrive.MimeVid, HeadRevisionID: "rev-vid1", Parents: []string{"fld-1"}},
					{ID: "doc-fail", Name: "Corrupt Doc", MimeType: gdrive.MimeDocument, HeadRevisionID: "rev-df", Parents: []string{"fld-1"}},
					{ID: "form-1", Name: "Feedback", MimeType: gdrive.MimeForm, Parents: []string{"fld-1"}},
					{
						ID:       "sc-1",
						Name:     "External Link",
						MimeType: gdrive.MimeShortcut,
						Parents:  []string{"fld-1"},
						ShortcutDetails: &gdrive.ShortcutDetails{
							TargetID:       "not-mine-id",
							TargetMimeType: gdrive.MimeDocument,
						},
					},
				},
			})
			return
		}

		// Blob download via alt=media with simulated rate-limit + mid-stream Range resume.
		if r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/drive/v3/files/") && r.URL.Query().Get("alt") == "media" {
			fileID := strings.TrimPrefix(r.URL.Path, "/drive/v3/files/")
			if fileID == "blob-1" {
				// First call: return 429 with Retry-After.
				if rateLimitHits.Add(1) == 1 {
					w.Header().Set("Retry-After", "1")
					w.WriteHeader(http.StatusTooManyRequests)
					_, _ = w.Write([]byte(`{"error":{"code":429,"message":"rateLimitExceeded"}}`))
					return
				}
				attempt := blobAttempts.Add(1)
				rng := r.Header.Get("Range")
				if attempt == 1 && rng == "" {
					// Send first 10 bytes then hijack/close early to force Range resume!
					w.Header().Set("Content-Length", strconv.Itoa(len(blobData)))
					w.WriteHeader(http.StatusOK)
					_, _ = w.Write(blobData[:10])
					if fl, ok := w.(http.Flusher); ok {
						fl.Flush()
					}
					return
				}
				if strings.HasPrefix(rng, "bytes=") {
					mu.Lock()
					sawRangeHeader = true
					mu.Unlock()
					offsetStr := strings.TrimSuffix(strings.TrimPrefix(rng, "bytes="), "-")
					offset, _ := strconv.Atoi(offsetStr)
					w.WriteHeader(http.StatusPartialContent)
					_, _ = w.Write(blobData[offset:])
					return
				}
				w.WriteHeader(http.StatusOK)
				_, _ = w.Write(blobData)
				return
			}
			if fileID == "video-1" {
				w.WriteHeader(http.StatusOK)
				_, _ = w.Write(videoData)
				return
			}
		}

		// Workspace conversion via POST /drive/v3/files/{id}/download?mimeType=...
		if r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/download") {
			fileID := strings.TrimSuffix(strings.TrimPrefix(r.URL.Path, "/drive/v3/files/"), "/download")
			mimeType := r.URL.Query().Get("mimeType")
			w.Header().Set("Content-Type", "application/json")
			if fileID == "doc-fail" {
				_ = json.NewEncoder(w).Encode(map[string]any{
					"name": "operations/op-fail",
					"done": true,
					"error": map[string]any{
						"code":    400,
						"message": "document conversion failed",
					},
				})
				return
			}
			if fileID == "doc-1" {
				// Require polling to completion.
				_ = json.NewEncoder(w).Encode(map[string]any{
					"name": "operations/op-doc-1",
					"done": false,
				})
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"name": "operations/op-" + fileID,
				"done": true,
				"response": map[string]any{
					"downloadUri": srv.URL + "/converted/" + fileID + "?mime=" + url.QueryEscape(mimeType),
				},
			})
			return
		}

		// Long-running operation polling.
		if r.Method == http.MethodGet && r.URL.Path == "/drive/v3/operations/op-doc-1" {
			w.Header().Set("Content-Type", "application/json")
			if opPollCount.Add(1) == 1 {
				_ = json.NewEncoder(w).Encode(map[string]any{
					"name": "operations/op-doc-1",
					"done": false,
				})
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"name": "operations/op-doc-1",
				"done": true,
				"response": map[string]any{
					"downloadUri": srv.URL + "/converted/doc-1?mime=" + url.QueryEscape(gdrive.ExportMimeDocx),
				},
			})
			return
		}

		// Converted download URI.
		if r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/converted/") {
			fileID := strings.TrimPrefix(r.URL.Path, "/converted/")
			switch fileID {
			case "doc-1":
				_, _ = w.Write(docData)
			case "sheet-1":
				_, _ = w.Write(sheetData)
			case "slide-1":
				_, _ = w.Write(slideData)
			case "draw-1":
				_, _ = w.Write(drawData)
			case "vid-1":
				_, _ = w.Write(vidData)
			default:
				http.NotFound(w, r)
			}
			return
		}

		http.NotFound(w, r)
	}))
	defer srv.Close()

	fixedNow := time.Date(2026, 12, 17, 15, 0, 0, 0, time.UTC)
	svc := gdrive.NewService(gdrive.Config{
		APIBaseURL:   srv.URL,
		OAuthBaseURL: srv.URL,
		TokenDir:     tokenDir,
		HTTPClient:   srv.Client(),
		Now:          func() time.Time { return fixedNow },
		Sleep:        func(context.Context, time.Duration) error { return nil },
		FreeSpace:    func(context.Context) (uint64, error) { return 10 * 1024 * 1024 * 1024, nil },
		MinFreeBytes: 1024,
	})

	tokenID, err := svc.TokenStore.SaveNew(gdrive.TokenRecord{
		RefreshToken: "refresh-secret-xyz",
		ClientID:     "desktop-client-id",
		ClientSecret: "desktop-client-secret",
		OAuthBaseURL: srv.URL,
	})
	if err != nil {
		t.Fatal(err)
	}

	// Verify token file permissions are 0600 and outside FilesDir.
	tokInfo, err := os.Stat(filepath.Join(tokenDir, tokenID+".json"))
	if err != nil {
		t.Fatal(err)
	}
	if perm := tokInfo.Mode().Perm(); perm != 0o600 {
		t.Fatalf("token file perm = %o, want 0600", perm)
	}

	destFolder, err := gdrive.PickDestinationFolder(context.Background(), storage.Files, fixedNow)
	if err != nil {
		t.Fatal(err)
	}
	if destFolder != "Google Drive 2026-12-17" {
		t.Fatalf("destFolder = %q, want Google Drive 2026-12-17", destFolder)
	}
	// A second import on the same day gets a numbered folder.
	secondFolder, err := gdrive.PickDestinationFolder(context.Background(), storage.Files, fixedNow)
	if err != nil {
		t.Fatal(err)
	}
	if secondFolder != "Google Drive 2026-12-17 (2)" {
		t.Fatalf("secondFolder = %q, want Google Drive 2026-12-17 (2)", secondFolder)
	}

	bus := eventbus.New()
	res, err := gdrive.RunImport(gdrive.ImportParams{
		Ctx:      context.Background(),
		JobID:    42,
		Job:      gdrive.JobParams{Serial: "", RelPath: destFolder, TokenID: tokenID},
		Service:  svc,
		Registry: storage.Registry,
		EventBus: bus,
	})
	if err != nil {
		t.Fatalf("RunImport failed: %v", err)
	}
	if exportPathError.Load() {
		t.Fatal("files.export was called, must use files.download")
	}
	if listCalls.Load() != 2 {
		t.Errorf("listCalls = %d, want 2 paginated calls", listCalls.Load())
	}
	mu.Lock()
	gotRange := sawRangeHeader
	gotRevoked := append([]string(nil), revokedTokens...)
	mu.Unlock()
	if !gotRange {
		t.Error("expected Range resume header on mid-stream blob retry")
	}
	if len(gotRevoked) != 1 || gotRevoked[0] != "refresh-secret-xyz" {
		t.Errorf("revokedTokens = %v, want [refresh-secret-xyz]", gotRevoked)
	}
	if svc.TokenStore.Exists(tokenID) {
		t.Error("token file was not deleted after completion")
	}

	// Verify counts: 7 succeeded (2 blobs + 5 exports), 1 failed conversion, 1 skipped (Form), 1 shortcut.
	if res.CompletedFiles != 7 || res.ExportedFiles != 5 || res.FailedFiles != 1 || res.SkippedFiles != 1 {
		t.Fatalf("unexpected ImportResult counts: %+v", res)
	}

	// Verify every file landed with exact bytes.
	checkFile := func(rel string, want []byte) {
		t.Helper()
		raw, err := os.ReadFile(filepath.Join(storage.FilesPath, destFolder, rel))
		if err != nil {
			t.Fatalf("read %s: %v", rel, err)
		}
		if string(raw) != string(want) {
			t.Errorf("%s content = %q, want %q", rel, string(raw), string(want))
		}
	}
	checkFile("Work/archive.bin", blobData)
	checkFile("Work/clip.mp4", videoData)
	checkFile("Work/Plan.docx", docData)
	checkFile("Work/Numbers.xlsx", sheetData)
	checkFile("Work/Pitch.pptx", slideData)
	checkFile("Work/Sketch.svg", drawData)
	checkFile("Work/Explainer.mp4", vidData)

	// Verify Import report.txt has every required section.
	reportRaw, err := os.ReadFile(filepath.Join(storage.FilesPath, destFolder, gdrive.ReportName))
	if err != nil {
		t.Fatalf("read report: %v", err)
	}
	report := string(reportRaw)
	for _, needle := range []string{
		"Files imported:       7 of 8",
		"Workspace exported:   5",
		"Types skipped:        1",
		"Conversions failed:   1",
		"Plan (Google Doc) -> Work/Plan.docx",
		"Explainer (Google Vid) -> Work/Explainer.mp4",
		"Feedback [application/vnd.google-apps.form]",
		"Corrupt Doc",
		"External Link",
	} {
		if !strings.Contains(report, needle) {
			t.Errorf("Import report.txt missing %q\nFull report:\n%s", needle, report)
		}
	}

	// Checkpoint file exists on disk but is hidden from VFS listings.
	entries, err := storage.Files.List(context.Background(), destFolder, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		if entry.Name == storageutil.GDriveCheckpointFileName {
			t.Fatalf("checkpoint file %q leaked into VFS List", entry.Name)
		}
	}
}

func TestRunImportDiskFullPausesAndResumesFromCheckpoint(t *testing.T) {
	storage := testkit.NewTempStorage(t)
	tokenDir := filepath.Join(t.TempDir(), "gdrive-tokens")

	file1 := []byte("first-file-content")
	file2 := []byte("second-file-content")
	var downloads sync.Map

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/token":
			_ = json.NewEncoder(w).Encode(map[string]any{"access_token": "tok", "expires_in": 3600})
		case "/revoke":
			w.WriteHeader(http.StatusOK)
		case "/drive/v3/files":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"files": []gdrive.DriveFile{
					{ID: "f1", Name: "a.txt", MimeType: "text/plain", Size: strconv.Itoa(len(file1)), MD5Checksum: md5Hex(file1)},
					{ID: "f2", Name: "b.txt", MimeType: "text/plain", Size: strconv.Itoa(len(file2)), MD5Checksum: md5Hex(file2)},
				},
			})
		case "/drive/v3/files/f1":
			val, _ := downloads.LoadOrStore("f1", 0)
			downloads.Store("f1", val.(int)+1)
			_, _ = w.Write(file1)
		case "/drive/v3/files/f2":
			val, _ := downloads.LoadOrStore("f2", 0)
			downloads.Store("f2", val.(int)+1)
			_, _ = w.Write(file2)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	// Allow f1 to succeed, then report 0 free bytes so f2 triggers ErrDiskFull.
	var freeChecks atomic.Int32
	freeBytes := func(context.Context) (uint64, error) {
		n := freeChecks.Add(1)
		if n <= 2 {
			return 1024 * 1024, nil
		}
		return 10, nil
	}

	svc := gdrive.NewService(gdrive.Config{
		APIBaseURL:      srv.URL,
		OAuthBaseURL:    srv.URL,
		TokenDir:        tokenDir,
		HTTPClient:      srv.Client(),
		Sleep:           func(context.Context, time.Duration) error { return nil },
		FreeSpace:       freeBytes,
		MinFreeBytes:    100,
		BlobConcurrency: 1,
	})

	tokenID, err := svc.TokenStore.SaveNew(gdrive.TokenRecord{
		RefreshToken: "keep-me-across-pause",
		ClientID:     "cid",
		OAuthBaseURL: srv.URL,
	})
	if err != nil {
		t.Fatal(err)
	}

	destFolder := "Google Drive 2026-12-17"
	_, err = gdrive.RunImport(gdrive.ImportParams{
		Ctx:      context.Background(),
		JobID:    100,
		Job:      gdrive.JobParams{Serial: "", RelPath: destFolder, TokenID: tokenID},
		Service:  svc,
		Registry: storage.Registry,
	})
	if !errors.Is(err, gdrive.ErrDiskFull) {
		t.Fatalf("first RunImport err = %v, want ErrDiskFull", err)
	}
	// Token MUST remain intact across disk-full pause!
	if !svc.TokenStore.Exists(tokenID) {
		t.Fatal("token was deleted on disk-full pause, want preserved for resume")
	}

	// Free space restored; resume in the SAME folder. f1 must NOT be re-downloaded!
	svc.Config.FreeSpace = func(context.Context) (uint64, error) { return 1024 * 1024, nil }
	res, err := gdrive.RunImport(gdrive.ImportParams{
		Ctx:      context.Background(),
		JobID:    100,
		Job:      gdrive.JobParams{Serial: "", RelPath: destFolder, TokenID: tokenID},
		Service:  svc,
		Registry: storage.Registry,
	})
	if err != nil {
		t.Fatalf("resumed RunImport err = %v", err)
	}
	if res.CompletedFiles != 2 {
		t.Errorf("resumed CompletedFiles = %d, want 2", res.CompletedFiles)
	}
	if c, _ := downloads.Load("f1"); c.(int) != 1 {
		t.Errorf("f1 download count = %d, want 1 (checkpoint resume should skip f1)", c.(int))
	}
	if c, _ := downloads.Load("f2"); c.(int) != 1 {
		t.Errorf("f2 download count = %d, want 1", c.(int))
	}
	if svc.TokenStore.Exists(tokenID) {
		t.Error("token should be deleted after resumed completion")
	}
}

func TestOAuthPKCEPolicyEnforcedAndRelay(t *testing.T) {
	var seenVerifier string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/code":
			_ = json.NewEncoder(w).Encode(map[string]string{"code": "relay-auth-code"})
		case "/token":
			_ = r.ParseForm()
			seenVerifier = r.FormValue("code_verifier")
			if r.FormValue("code") == "adv-prot-code" {
				w.WriteHeader(http.StatusBadRequest)
				_ = json.NewEncoder(w).Encode(map[string]string{
					"error":             "policy_enforced",
					"error_description": "Access blocked by Advanced Protection",
				})
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"access_token":  "at-1",
				"refresh_token": "rt-1",
				"expires_in":    3600,
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	svc := gdrive.NewService(gdrive.Config{
		OAuthBaseURL:  srv.URL,
		RelayClientID: "relay-client-id",
		RelayURL:      srv.URL,
		HTTPClient:    srv.Client(),
	})

	// 1. Desktop client PKCE flow: verifier stays on Quark, S256 challenge is in auth URL.
	startRes, err := svc.StartAuth(gdrive.StartAuthParams{
		UserID:       7,
		Mode:         gdrive.AuthModeDesktop,
		ClientID:     "my-desktop-client",
		ClientSecret: "my-secret",
	})
	if err != nil {
		t.Fatal(err)
	}
	parsedAuthURL, err := url.Parse(startRes.AuthURL)
	if err != nil {
		t.Fatal(err)
	}
	if parsedAuthURL.Query().Get("scope") != gdrive.ScopeReadOnly {
		t.Errorf("scope = %q, want %q", parsedAuthURL.Query().Get("scope"), gdrive.ScopeReadOnly)
	}
	if parsedAuthURL.Query().Get("code_challenge_method") != "S256" {
		t.Errorf("code_challenge_method = %q, want S256", parsedAuthURL.Query().Get("code_challenge_method"))
	}
	challengeInURL := parsedAuthURL.Query().Get("code_challenge")

	// Detect policy_enforced in pasted redirect URL.
	_, err = gdrive.ParseCodeOrRedirectURL("http://127.0.0.1/?error=policy_enforced&state="+startRes.State, startRes.State)
	if !errors.Is(err, gdrive.ErrPolicyEnforced) {
		t.Fatalf("ParseCodeOrRedirectURL(policy_enforced) = %v, want ErrPolicyEnforced", err)
	}

	// Parse valid pasted redirect URL and exchange with PKCE verifier.
	code, err := gdrive.ParseCodeOrRedirectURL(fmt.Sprintf("http://127.0.0.1/?code=desktop-code-1&state=%s", startRes.State), startRes.State)
	if err != nil {
		t.Fatal(err)
	}
	session, err := svc.AuthStore.Consume(startRes.State, 7)
	if err != nil {
		t.Fatal(err)
	}
	tok, err := svc.ExchangeCode(context.Background(), session, code)
	if err != nil {
		t.Fatal(err)
	}
	if tok.RefreshToken != "rt-1" {
		t.Errorf("RefreshToken = %q, want rt-1", tok.RefreshToken)
	}
	sum := sha256.Sum256([]byte(seenVerifier))
	if gotChallenge := base64.RawURLEncoding.EncodeToString(sum[:]); gotChallenge != challengeInURL {
		t.Fatalf("PKCE verifier hash %q != authURL challenge %q", gotChallenge, challengeInURL)
	}

	// Detect policy_enforced returned by Google's token endpoint.
	_, err = svc.ExchangeCode(context.Background(), session, "adv-prot-code")
	if !errors.Is(err, gdrive.ErrPolicyEnforced) {
		t.Fatalf("ExchangeCode(policy_enforced) = %v, want ErrPolicyEnforced", err)
	}

	// 2. Relay mode pickup.
	relayStart, err := svc.StartAuth(gdrive.StartAuthParams{
		UserID: 7,
		Mode:   gdrive.AuthModeRelay,
	})
	if err != nil {
		t.Fatal(err)
	}
	relayCode, err := svc.FetchRelayCode(context.Background(), relayStart.State)
	if err != nil {
		t.Fatal(err)
	}
	if relayCode != "relay-auth-code" {
		t.Errorf("relayCode = %q, want relay-auth-code", relayCode)
	}
}

func TestRunImportBlobChecksumMismatchRetriesAndRejectsCorruptTemp(t *testing.T) {
	storage := testkit.NewTempStorage(t)
	tokenDir := filepath.Join(t.TempDir(), "gdrive-tokens")
	goodData := []byte("verified-payload-bytes")
	var attempts atomic.Int32

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/token":
			_ = json.NewEncoder(w).Encode(map[string]any{"access_token": "tok", "expires_in": 3600})
		case "/revoke":
			w.WriteHeader(http.StatusOK)
		case "/drive/v3/files":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"files": []gdrive.DriveFile{
					{ID: "b1", Name: "verified.dat", MimeType: "application/octet-stream", Size: strconv.Itoa(len(goodData)), MD5Checksum: md5Hex(goodData)},
				},
			})
		case "/drive/v3/files/b1":
			if attempts.Add(1) == 1 {
				_, _ = w.Write([]byte("corrupted-bytes-wrong-md5"))
				return
			}
			_, _ = w.Write(goodData)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	svc := gdrive.NewService(gdrive.Config{
		APIBaseURL:   srv.URL,
		OAuthBaseURL: srv.URL,
		TokenDir:     tokenDir,
		HTTPClient:   srv.Client(),
		Sleep:        func(context.Context, time.Duration) error { return nil },
		FreeSpace:    func(context.Context) (uint64, error) { return 1024 * 1024, nil },
		MinFreeBytes: 100,
	})
	tokenID, err := svc.TokenStore.SaveNew(gdrive.TokenRecord{RefreshToken: "rt", ClientID: "cid", OAuthBaseURL: srv.URL})
	if err != nil {
		t.Fatal(err)
	}

	destFolder := "Google Drive 2026-12-17"
	res, err := gdrive.RunImport(gdrive.ImportParams{
		Ctx:      context.Background(),
		JobID:    200,
		Job:      gdrive.JobParams{Serial: "", RelPath: destFolder, TokenID: tokenID},
		Service:  svc,
		Registry: storage.Registry,
	})
	if err != nil {
		t.Fatalf("RunImport failed: %v", err)
	}
	if res.CompletedFiles != 1 || attempts.Load() != 2 {
		t.Fatalf("CompletedFiles=%d attempts=%d, want 1 and 2", res.CompletedFiles, attempts.Load())
	}
	got, err := os.ReadFile(filepath.Join(storage.FilesPath, destFolder, "verified.dat"))
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != string(goodData) {
		t.Fatalf("verified.dat = %q, want %q", string(got), string(goodData))
	}
}
