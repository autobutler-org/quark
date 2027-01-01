package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/searchutil"
)

type homeGrantAccount struct {
	id         int64
	token      string
	folderPath string
}

func (h *appGrantHarness) doForm(method, target, token string, values url.Values) *httptest.ResponseRecorder {
	return h.do(method, target, token, strings.NewReader(values.Encode()), "application/x-www-form-urlencoded")
}

func (h *appGrantHarness) createHomeAccount(t *testing.T, username string, isAdmin bool, apps []string) homeGrantAccount {
	t.Helper()
	ctx := context.Background()
	password := username + "-password"
	created, err := authutil.CreateUser(ctx, authutil.CreateUserParams{
		Database:   h.database,
		Username:   username,
		AuthKey:    dbtest.AuthKey(password),
		SaltSecret: dbtest.SaltSecret,
		Files:      h.filesVFS,
		Apps:       &apps,
	})
	if err != nil {
		t.Fatalf("authutil.CreateUser(%q): %v", username, err)
	}
	if isAdmin {
		if err := authutil.PromoteToAdmin(ctx, h.database.Queries, username); err != nil {
			t.Fatalf("promote %q: %v", username, err)
		}
	}
	testkit.GrantPathAccess(t, h.database, created.UserID, "shared", accessutil.Write)
	login, err := authutil.Login(ctx, h.database.Queries, authutil.LoginParams{
		Username: username,
		AuthKey:  dbtest.AuthKey(password),
	})
	if err != nil {
		t.Fatalf("login %q: %v", username, err)
	}
	return homeGrantAccount{id: created.UserID, token: login.SessionToken, folderPath: created.FolderPath}
}

func seedEditorFixtures(t *testing.T, h *appGrantHarness) {
	t.Helper()
	ctx := context.Background()
	sharedDir := filepath.Join(h.filesDir, "shared")
	jpeg := tinyJPEGBytes(t)

	writeFixtureFile(t, filepath.Join(sharedDir, "plan.qdoc"), []byte(`{"type":"doc","content":[]}`))
	writeFixtureFile(t, filepath.Join(sharedDir, "budget.qsheet"), []byte(`{"tabs":[{"name":"Budget","data":{"rows":[["Item","Cost"],["Rent","1200"]]}}]}`))
	writeFixtureFile(t, filepath.Join(sharedDir, "deck.qslide"), []byte(`{"schemaVersion":1,"title":"Deck","slides":[{"id":"s1","elements":[],"notes":"Hi"}]}`))
	writeFixtureFile(t, filepath.Join(sharedDir, "deck_media", "slide.jpg"), jpeg)
	writeFixtureFile(t, filepath.Join(sharedDir, "marked_assets", "img.jpg"), jpeg)
	if err := photos.MarkDocumentMedia(ctx, h.filesVFS, "shared/marked_assets"); err != nil {
		t.Fatalf("MarkDocumentMedia: %v", err)
	}

	writeFixtureFile(t, filepath.Join(sharedDir, "manual.pdf"), []byte("%PDF-1.4\n%%EOF\n"))
	writeFixtureFile(t, filepath.Join(sharedDir, "novel.epub"), zipBytes(t, map[string][]byte{
		"mimetype": []byte("application/epub+zip"),
	}))
	writeFixtureFile(t, filepath.Join(sharedDir, "notes.txt"), []byte("plain note"))
	writeFixtureFile(t, filepath.Join(sharedDir, "sheet.xlsx"), zipBytes(t, map[string][]byte{
		"xl/workbook.xml": []byte("<workbook/>"),
	}))
	writeFixtureFile(t, filepath.Join(sharedDir, "talk.pptx"), zipBytes(t, map[string][]byte{
		"[Content_Types].xml": []byte("<Types/>"),
	}))
	writeFixtureFile(t, filepath.Join(sharedDir, "archive.zip"), zipBytes(t, map[string][]byte{
		"inside.txt": []byte("archive entry"),
	}))
	// Folder named with an owned extension must never grant access without AppFiles.
	writeFixtureFile(t, filepath.Join(sharedDir, "trap.qdoc", "secret.txt"), []byte("secret"))

	h.fileIndex.Build(ctx, h.registry)

	for _, relPath := range []string{
		"shared/plan.qdoc",
		"shared/budget.qsheet",
		"shared/deck.qslide",
		"shared/manual.pdf",
		"shared/novel.epub",
		"shared/notes.txt",
	} {
		if err := searchutil.UpsertContent(ctx, h.database.Db, "", relPath, "unicorn shared keyword"); err != nil {
			t.Fatalf("UpsertContent(%q): %v", relPath, err)
		}
	}
}

func assertStatus200(t *testing.T, name string, w *httptest.ResponseRecorder) {
	t.Helper()
	if w.Code != http.StatusOK {
		t.Fatalf("%s: status = %d, want 200; body = %s", name, w.Code, w.Body.String())
	}
}

func assertContentSearchPaths(t *testing.T, w *httptest.ResponseRecorder, want ...string) {
	t.Helper()
	assertStatus200(t, "search/content", w)
	var hits []struct {
		RelPath string `json:"relPath"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &hits); err != nil {
		t.Fatalf("decode search/content: %v", err)
	}
	got := make([]string, len(hits))
	for i, hit := range hits {
		got[i] = hit.RelPath
	}
	slices.Sort(got)
	expected := slices.Clone(want)
	slices.Sort(expected)
	if !slices.Equal(got, expected) {
		t.Fatalf("search/content paths = %v, want %v", got, expected)
	}
}

func assertByTypeContains(t *testing.T, w *httptest.ResponseRecorder, wantPath string) {
	t.Helper()
	assertStatus200(t, "by-type "+wantPath, w)
	var items []struct {
		FullPath string `json:"fullPath"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &items); err != nil {
		t.Fatalf("decode by-type: %v", err)
	}
	for _, item := range items {
		if item.FullPath == wantPath {
			return
		}
	}
	t.Fatalf("by-type response missing %q: %+v", wantPath, items)
}

func assertDownloadTokenWorks(t *testing.T, h *appGrantHarness, token, filePath string) {
	t.Helper()
	w := h.doJSON(http.MethodPost, "/api/v1/files/download-token?filePath="+url.QueryEscape(filePath), token, nil)
	assertStatus200(t, "download-token "+filePath, w)
	var tok struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &tok); err != nil || tok.Token == "" {
		t.Fatalf("decode download token for %q: err=%v body=%s", filePath, err, w.Body.String())
	}
	dl := h.doJSON(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(filePath)+"&downloadToken="+url.QueryEscape(tok.Token), "", nil)
	assertStatus200(t, "token download "+filePath, dl)
}

func assertVersionsRoundTrip(t *testing.T, h *appGrantHarness, token, filePath string) {
	t.Helper()
	created := h.doJSON(http.MethodPost, "/api/v1/versions", token, map[string]any{
		"path":  filePath,
		"kind":  "named",
		"label": "snap-1",
	})
	assertStatus200(t, "create version "+filePath, created)
	var snap struct {
		Version struct {
			ID string `json:"id"`
		} `json:"version"`
	}
	if err := json.Unmarshal(created.Body.Bytes(), &snap); err != nil || snap.Version.ID == "" {
		t.Fatalf("decode snapshot %q: err=%v body=%s", filePath, err, created.Body.String())
	}
	qPath := url.QueryEscape(filePath)
	assertStatus200(t, "list versions "+filePath, h.doJSON(http.MethodGet, "/api/v1/versions?path="+qPath, token, nil))
	assertStatus200(t, "version content "+filePath, h.doJSON(http.MethodGet, "/api/v1/versions/"+snap.Version.ID+"/content?path="+qPath, token, nil))
	assertStatus200(t, "restore version "+filePath, h.doJSON(http.MethodPost, "/api/v1/versions/"+snap.Version.ID+"/restore?path="+qPath, token, nil))
	assertStatus200(t, "delete version "+filePath, h.doJSON(http.MethodDelete, "/api/v1/versions/"+snap.Version.ID+"?path="+qPath, token, nil))
}

func assertUploadSessionRoundTrip(t *testing.T, h *appGrantHarness, token, rootDir, fileName string, body []byte) {
	t.Helper()
	openResp := h.doJSON(http.MethodPost, "/api/v1/files/upload-session", token, map[string]any{
		"rootDir":   rootDir,
		"fileName":  fileName,
		"totalSize": len(body),
		"overwrite": true,
	})
	assertStatus200(t, "open upload session "+fileName, openResp)
	var opened struct {
		SessionID string `json:"sessionId"`
	}
	if err := json.Unmarshal(openResp.Body.Bytes(), &opened); err != nil || opened.SessionID == "" {
		t.Fatalf("decode upload session %q: err=%v body=%s", fileName, err, openResp.Body.String())
	}
	assertStatus200(t, "list upload sessions", h.doJSON(http.MethodGet, "/api/v1/files/upload-sessions", token, nil))
	assertStatus200(t, "get upload session", h.doJSON(http.MethodGet, "/api/v1/files/upload-session/"+opened.SessionID, token, nil))

	req := httptest.NewRequest(http.MethodPut, "/api/v1/files/upload-session/"+opened.SessionID, bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/octet-stream")
	req.Header.Set("Content-Range", fmt.Sprintf("bytes 0-%d/%d", len(body)-1, len(body)))
	chunkResp := httptest.NewRecorder()
	h.engine.ServeHTTP(chunkResp, req)
	assertStatus200(t, "upload session chunk "+fileName, chunkResp)

	// Open a second session just to exercise DELETE cleanly without clobbering.
	openDel := h.doJSON(http.MethodPost, "/api/v1/files/upload-session", token, map[string]any{
		"rootDir":   rootDir,
		"fileName":  "cancel-" + fileName,
		"totalSize": len(body),
	})
	assertStatus200(t, "open cancel upload session "+fileName, openDel)
	var cancelOpened struct {
		SessionID string `json:"sessionId"`
	}
	if err := json.Unmarshal(openDel.Body.Bytes(), &cancelOpened); err != nil || cancelOpened.SessionID == "" {
		t.Fatalf("decode cancel session: err=%v body=%s", err, openDel.Body.String())
	}
	assertStatus200(t, "delete upload session", h.doJSON(http.MethodDelete, "/api/v1/files/upload-session/"+cancelOpened.SessionID, token, nil))
}

func assertCommonEditorRefusals(t *testing.T, h *appGrantHarness, token, blockedUploadDir string) {
	t.Helper()
	for _, req := range []struct {
		method string
		target string
	}{
		{http.MethodGet, "/api/v1/files"},
		{http.MethodGet, "/api/v1/files?rootDir=shared"},
		{http.MethodGet, "/api/v1/files/recent"},
		{http.MethodGet, "/api/v1/files/search?q=plan"},
		{http.MethodGet, "/api/v1/files/by-type?fileType=image"},
		{http.MethodGet, "/api/v1/files/stat?filePath=shared/notes.txt"},
		{http.MethodGet, "/api/v1/files/stat?filePath=shared/trap.qdoc"},
		{http.MethodGet, "/api/v1/files/download?filePath=shared/notes.txt"},
		{http.MethodGet, "/api/v1/files/download?filePath=shared/trap.qdoc"},
		{http.MethodPost, "/api/v1/files/download-token?filePath=shared/notes.txt"},
		{http.MethodDelete, "/api/v1/files?rootDir=shared&filePaths=notes.txt"},
		{http.MethodPost, "/api/v1/files/convert/document?filePath=shared/note.docx"},
		{http.MethodPost, "/api/v1/files/convert/xlsx?filePath=shared/sheet.xlsx"},
		{http.MethodPost, "/api/v1/files/import/odp?filePath=shared/talk.odp"},
		{http.MethodPost, "/api/v1/files/import/pptx?filePath=shared/talk.pptx"},
		{http.MethodGet, "/api/v1/files/list-archive?filePath=shared/archive.zip"},
		{http.MethodPost, "/api/v1/files/extract?filePath=shared/archive.zip"},
		{http.MethodGet, "/api/v1/files/download-archive-file?filePath=shared/archive.zip&entryPath=inside.txt"},
		{http.MethodGet, "/api/v1/trash"},
		{http.MethodGet, "/api/v1/previews/document?filePath=shared/note.docx"},
		{http.MethodGet, "/api/v1/versions?path=shared/note.docx"},
		{http.MethodGet, "/api/v1/versions/retention"},
		{http.MethodGet, "/api/v1/versions/retention/preview?maxVersions=5&maxAgeDays=30"},
	} {
		assertAppRefused(t, req.method+" "+req.target, h.doJSON(req.method, req.target, token, nil))
	}

	assertAppRefused(t, "blocked upload txt", h.doMultipart(http.MethodPost, "/api/v1/files/upload/"+blockedUploadDir, token, "files", "evil.txt", []byte("hi")))
	if _, err := os.Stat(filepath.Join(h.filesDir, filepath.FromSlash(blockedUploadDir))); !os.IsNotExist(err) {
		t.Fatalf("blocked upload left destination dir %q on disk (err=%v)", blockedUploadDir, err)
	}
	assertAppRefused(t, "blocked upload session txt", h.doJSON(http.MethodPost, "/api/v1/files/upload-session", token, map[string]any{
		"rootDir": "shared", "fileName": "evil.txt", "totalSize": 4,
	}))
	assertAppRefused(t, "blocked move to docx", h.doJSON(http.MethodPut, "/api/v1/files", token, map[string]any{
		"oldFilePath": "shared/notes.txt", "newFilePath": "shared/moved.txt",
	}))
	assertAppRefused(t, "blocked set modified time", h.doJSON(http.MethodPut, "/api/v1/files/modified-time", token, map[string]any{
		"filePath": "shared/notes.txt", "modifiedAt": "2026-01-02T03:04:05Z",
	}))
	assertAppRefused(t, "blocked folder", h.doForm(http.MethodPost, "/api/v1/files/folder/shared", token, url.Values{"folderName": {"unrelated"}}))
	assertAppRefused(t, "blocked selection token", h.doJSON(http.MethodPost, "/api/v1/files/download-selection-token", token, map[string]any{
		"paths": []map[string]string{{"relPath": "shared/plan.qdoc"}},
	}))
	assertAppRefused(t, "blocked selection zip", h.doForm(http.MethodPost, "/api/v1/files/download-selection", token, url.Values{
		"paths": {`[{"relPath":"shared/plan.qdoc"}]`},
	}))
	assertAppRefused(t, "blocked retention set", h.doJSON(http.MethodPut, "/api/v1/versions/retention", token, map[string]any{
		"path": "", "maxVersions": 5, "maxAgeDays": 30,
	}))
}

func TestEditorAppGrants_Docs(t *testing.T) {
	h := newAppGrantHarness(t)
	seedEditorFixtures(t, h)

	docsUser := h.createHomeAccount(t, "docs-only", false, []string{authutil.AppDocs})
	docsAdmin := h.createHomeAccount(t, "docs-admin", true, []string{authutil.AppDocs})

	// Save + overwrite .qdoc in authutil.CreateUser home folder without AppFiles.
	homeDoc := docsUser.folderPath + "/home-note.qdoc"
	assertStatus200(t, "home upload qdoc", h.doMultipart(http.MethodPost, "/api/v1/files/upload/"+docsUser.folderPath, docsUser.token, "files", "home-note.qdoc", []byte("v1")))
	assertStatus200(t, "home overwrite qdoc", h.doMultipart(http.MethodPost, "/api/v1/files/upload/"+docsUser.folderPath+"?overwrite=true", docsUser.token, "files", "home-note.qdoc", []byte("v2")))
	dl := h.doJSON(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(homeDoc), docsUser.token, nil)
	assertStatus200(t, "download overwritten home qdoc", dl)
	if body := strings.TrimSpace(dl.Body.String()); body != "v2" {
		t.Fatalf("home qdoc body = %q, want v2", body)
	}

	assertUploadSessionRoundTrip(t, h, docsUser.token, docsUser.folderPath, "chunked.qdoc", []byte("doc-bytes"))
	assertStatus200(t, "stat shared qdoc", h.doJSON(http.MethodGet, "/api/v1/files/stat?filePath=shared/plan.qdoc", docsUser.token, nil))
	assertDownloadTokenWorks(t, h, docsUser.token, "shared/plan.qdoc")
	assertByTypeContains(t, h.doJSON(http.MethodGet, "/api/v1/files/by-type?fileType=qdoc", docsUser.token, nil), "shared/plan.qdoc")
	assertContentSearchPaths(t, h.doJSON(http.MethodGet, "/api/v1/files/search/content?q=unicorn", docsUser.token, nil), "shared/plan.qdoc")
	assertContentSearchPaths(t, h.doJSON(http.MethodGet, "/api/v1/files/search/content?q=unicorn", docsAdmin.token, nil), "shared/plan.qdoc")

	assertStatus200(t, "qdoc modified time", h.doJSON(http.MethodPut, "/api/v1/files/modified-time", docsUser.token, map[string]any{
		"filePath": "shared/plan.qdoc", "modifiedAt": "2026-01-02T03:04:05Z",
	}))
	assertVersionsRoundTrip(t, h, docsUser.token, "shared/plan.qdoc")
	for _, ext := range []string{"docx", "txt", "md", "html"} {
		assertStatus200(t, "export qdoc "+ext, h.doJSON(http.MethodGet, "/api/v1/files/export/"+ext+"?filePath=shared/plan.qdoc", docsUser.token, nil))
		// Anything but a .qdoc needs Files, which this account does not hold.
		assertAppRefused(t, "export qsheet as "+ext, h.doJSON(http.MethodGet, "/api/v1/files/export/"+ext+"?filePath=shared/budget.qsheet", docsUser.token, nil))
	}

	// Move & delete .qdoc are permitted, while changing extensions across types is refused.
	assertStatus200(t, "upload temp qdoc", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared", docsUser.token, "files", "temp.qdoc", []byte("{}")))
	assertAppRefused(t, "move qdoc to txt", h.doJSON(http.MethodPut, "/api/v1/files", docsUser.token, map[string]any{
		"oldFilePath": "shared/temp.qdoc", "newFilePath": "shared/temp.txt",
	}))
	assertAppRefused(t, "move txt to qdoc", h.doJSON(http.MethodPut, "/api/v1/files", docsUser.token, map[string]any{
		"oldFilePath": "shared/notes.txt", "newFilePath": "shared/stolen.qdoc",
	}))
	assertStatus200(t, "rename qdoc to qdoc", h.doJSON(http.MethodPut, "/api/v1/files", docsUser.token, map[string]any{
		"oldFilePath": "shared/temp.qdoc", "newFilePath": "shared/renamed.qdoc",
	}))
	assertStatus200(t, "delete qdoc", h.doJSON(http.MethodDelete, "/api/v1/files?rootDir=shared&filePaths=renamed.qdoc", docsUser.token, nil))

	assertCommonEditorRefusals(t, h, docsUser.token, "shared/docs-blocked")
	for _, req := range []struct {
		method string
		target string
	}{
		{http.MethodGet, "/api/v1/files/by-type?fileType=qsheet"},
		{http.MethodGet, "/api/v1/files/by-type?fileType=pdf"},
		{http.MethodGet, "/api/v1/files/stat?filePath=shared/budget.qsheet"},
		{http.MethodGet, "/api/v1/files/download?filePath=shared/budget.qsheet"},
		{http.MethodGet, "/api/v1/files/download?filePath=shared/manual.pdf"},
		{http.MethodGet, "/api/v1/files/export/xlsx?filePath=shared/budget.qsheet"},
		{http.MethodGet, "/api/v1/files/export/xlsx?filePath=shared/plan.qdoc"},
		{http.MethodGet, "/api/v1/files/export/csv?filePath=shared/budget.qsheet"},
		{http.MethodGet, "/api/v1/files/export/csv?filePath=shared/plan.qdoc"},
		{http.MethodGet, "/api/v1/files/export/pptx?filePath=shared/deck.qslide"},
		{http.MethodDelete, "/api/v1/files?rootDir=shared&filePaths=budget.qsheet"},
		{http.MethodGet, "/api/v1/versions?path=shared/budget.qsheet"},
		{http.MethodGet, "/api/v1/books"},
	} {
		assertAppRefused(t, "docs refused "+req.target, h.doJSON(req.method, req.target, docsUser.token, nil))
	}
	assertAppRefused(t, "docs upload qsheet", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared", docsUser.token, "files", "bad.qsheet", []byte("{}")))
}

func TestEditorAppGrants_Sheets(t *testing.T) {
	h := newAppGrantHarness(t)
	seedEditorFixtures(t, h)

	sheetsUser := h.createHomeAccount(t, "sheets-only", false, []string{authutil.AppSheets})

	assertStatus200(t, "home upload qsheet", h.doMultipart(http.MethodPost, "/api/v1/files/upload/"+sheetsUser.folderPath, sheetsUser.token, "files", "home.qsheet", []byte("s1")))
	assertStatus200(t, "home overwrite qsheet", h.doMultipart(http.MethodPost, "/api/v1/files/upload/"+sheetsUser.folderPath+"?overwrite=true", sheetsUser.token, "files", "home.qsheet", []byte("s2")))
	assertUploadSessionRoundTrip(t, h, sheetsUser.token, sheetsUser.folderPath, "chunked.qsheet", []byte("sheet-bytes"))

	assertStatus200(t, "stat shared qsheet", h.doJSON(http.MethodGet, "/api/v1/files/stat?filePath=shared/budget.qsheet", sheetsUser.token, nil))
	assertDownloadTokenWorks(t, h, sheetsUser.token, "shared/budget.qsheet")
	assertByTypeContains(t, h.doJSON(http.MethodGet, "/api/v1/files/by-type?fileType=qsheet", sheetsUser.token, nil), "shared/budget.qsheet")
	assertContentSearchPaths(t, h.doJSON(http.MethodGet, "/api/v1/files/search/content?q=unicorn", sheetsUser.token, nil), "shared/budget.qsheet")
	assertVersionsRoundTrip(t, h, sheetsUser.token, "shared/budget.qsheet")
	for _, ext := range []string{"docx", "txt", "md", "html"} {
		target := "/api/v1/files/export/" + ext + "?filePath=shared/plan.qdoc"
		assertAppRefused(t, "sheets refused "+target, h.doJSON(http.MethodGet, target, sheetsUser.token, nil))
	}
	assertStatus200(t, "export qsheet xlsx", h.doJSON(http.MethodGet, "/api/v1/files/export/xlsx?filePath=shared/budget.qsheet", sheetsUser.token, nil))
	assertStatus200(t, "export qsheet csv", h.doJSON(http.MethodGet, "/api/v1/files/export/csv?filePath=shared/budget.qsheet", sheetsUser.token, nil))

	assertStatus200(t, "upload temp qsheet", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared", sheetsUser.token, "files", "temp.qsheet", []byte("{}")))
	assertStatus200(t, "rename qsheet", h.doJSON(http.MethodPut, "/api/v1/files", sheetsUser.token, map[string]any{
		"oldFilePath": "shared/temp.qsheet", "newFilePath": "shared/renamed.qsheet",
	}))
	assertStatus200(t, "delete qsheet", h.doJSON(http.MethodDelete, "/api/v1/files?rootDir=shared&filePaths=renamed.qsheet", sheetsUser.token, nil))

	assertCommonEditorRefusals(t, h, sheetsUser.token, "shared/sheets-blocked")
	for _, req := range []struct {
		method string
		target string
	}{
		{http.MethodGet, "/api/v1/files/by-type?fileType=qdoc"},
		{http.MethodGet, "/api/v1/files/stat?filePath=shared/plan.qdoc"},
		{http.MethodGet, "/api/v1/files/download?filePath=shared/plan.qdoc"},
		{http.MethodGet, "/api/v1/files/download?filePath=shared/sheet.xlsx"},
		{http.MethodGet, "/api/v1/files/export/xlsx?filePath=shared/plan.qdoc"},
		{http.MethodGet, "/api/v1/files/export/csv?filePath=shared/plan.qdoc"},
		{http.MethodGet, "/api/v1/files/export/pptx?filePath=shared/deck.qslide"},
		{http.MethodGet, "/api/v1/versions?path=shared/plan.qdoc"},
	} {
		assertAppRefused(t, "sheets refused "+req.target, h.doJSON(req.method, req.target, sheetsUser.token, nil))
	}
	assertAppRefused(t, "sheets upload qdoc", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared", sheetsUser.token, "files", "bad.qdoc", []byte("{}")))
}

func TestEditorAppGrants_Slides(t *testing.T) {
	h := newAppGrantHarness(t)
	seedEditorFixtures(t, h)

	slidesUser := h.createHomeAccount(t, "slides-only", false, []string{authutil.AppSlides})

	assertStatus200(t, "home upload qslide", h.doMultipart(http.MethodPost, "/api/v1/files/upload/"+slidesUser.folderPath, slidesUser.token, "files", "talk.qslide", []byte("{}")))
	assertStatus200(t, "home overwrite qslide", h.doMultipart(http.MethodPost, "/api/v1/files/upload/"+slidesUser.folderPath+"?overwrite=true", slidesUser.token, "files", "talk.qslide", []byte(`{"v":2}`)))
	assertUploadSessionRoundTrip(t, h, slidesUser.token, slidesUser.folderPath, "chunked.qslide", []byte("slide-bytes"))

	assertStatus200(t, "stat shared qslide", h.doJSON(http.MethodGet, "/api/v1/files/stat?filePath=shared/deck.qslide", slidesUser.token, nil))
	assertDownloadTokenWorks(t, h, slidesUser.token, "shared/deck.qslide")
	assertByTypeContains(t, h.doJSON(http.MethodGet, "/api/v1/files/by-type?fileType=qslide", slidesUser.token, nil), "shared/deck.qslide")
	assertContentSearchPaths(t, h.doJSON(http.MethodGet, "/api/v1/files/search/content?q=unicorn", slidesUser.token, nil), "shared/deck.qslide")
	assertVersionsRoundTrip(t, h, slidesUser.token, "shared/deck.qslide")
	assertStatus200(t, "export qslide pptx", h.doJSON(http.MethodGet, "/api/v1/files/export/pptx?filePath=shared/deck.qslide", slidesUser.token, nil))

	// Media folders: sibling <stem>_media beside <stem>.qslide AND MarkDocumentMedia-marked dirs.
	assertStatus200(t, "create home talk_media folder", h.doForm(http.MethodPost, "/api/v1/files/folder/"+slidesUser.folderPath, slidesUser.token, url.Values{"folderName": {"talk_media"}}))
	assertStatus200(t, "upload image into talk_media", h.doMultipart(http.MethodPost, "/api/v1/files/upload/"+slidesUser.folderPath+"/talk_media", slidesUser.token, "files", "pic.jpg", tinyJPEGBytes(t)))
	assertStatus200(t, "list home talk_media", h.doJSON(http.MethodGet, "/api/v1/files?rootDir="+url.QueryEscape(slidesUser.folderPath+"/talk_media"), slidesUser.token, nil))

	assertStatus200(t, "list shared deck_media", h.doJSON(http.MethodGet, "/api/v1/files?rootDir=shared/deck_media", slidesUser.token, nil))
	assertStatus200(t, "stat deck_media image", h.doJSON(http.MethodGet, "/api/v1/files/stat?filePath=shared/deck_media/slide.jpg", slidesUser.token, nil))
	assertStatus200(t, "download deck_media image", h.doJSON(http.MethodGet, "/api/v1/files/download?filePath=shared/deck_media/slide.jpg", slidesUser.token, nil))

	assertStatus200(t, "list marked_assets", h.doJSON(http.MethodGet, "/api/v1/files?rootDir=shared/marked_assets", slidesUser.token, nil))
	assertStatus200(t, "create subfolder inside marked_assets", h.doForm(http.MethodPost, "/api/v1/files/folder/shared/marked_assets", slidesUser.token, url.Values{"folderName": {"sub"}}))
	assertStatus200(t, "upload image into marked_assets", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared/marked_assets/sub", slidesUser.token, "files", "added.jpg", tinyJPEGBytes(t)))
	assertStatus200(t, "download marked_assets image", h.doJSON(http.MethodGet, "/api/v1/files/download?filePath=shared/marked_assets/img.jpg", slidesUser.token, nil))
	assertStatus200(t, "delete marked_assets image", h.doJSON(http.MethodDelete, "/api/v1/files?rootDir=shared/marked_assets/sub&filePaths=added.jpg", slidesUser.token, nil))

	assertCommonEditorRefusals(t, h, slidesUser.token, "shared/slides-blocked")
	assertAppRefused(t, "slides orphan _media folder without .qslide", h.doForm(http.MethodPost, "/api/v1/files/folder/shared", slidesUser.token, url.Values{"folderName": {"orphan_media"}}))
	assertAppRefused(t, "slides upload image outside media dir", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared", slidesUser.token, "files", "photo.jpg", tinyJPEGBytes(t)))
	assertAppRefused(t, "slides export pptx on qdoc", h.doJSON(http.MethodGet, "/api/v1/files/export/pptx?filePath=shared/plan.qdoc", slidesUser.token, nil))
	assertAppRefused(t, "slides download qdoc", h.doJSON(http.MethodGet, "/api/v1/files/download?filePath=shared/plan.qdoc", slidesUser.token, nil))
}

func TestEditorAppGrants_BooksAndFilesFallback(t *testing.T) {
	h := newAppGrantHarness(t)
	seedEditorFixtures(t, h)

	booksUser := h.createHomeAccount(t, "books-only", false, []string{authutil.AppBooks})
	filesOnly := h.createHomeAccount(t, "files-only", false, []string{authutil.AppFiles})

	// Books-only reads PDF/EPUB and /books, with no write or non-book access.
	booksList := h.doJSON(http.MethodGet, "/api/v1/books", booksUser.token, nil)
	assertStatus200(t, "books list", booksList)
	var listed []struct {
		RelPath string `json:"relPath"`
	}
	if err := json.Unmarshal(booksList.Body.Bytes(), &listed); err != nil {
		t.Fatalf("decode /books: %v", err)
	}
	if len(listed) != 2 {
		t.Fatalf("GET /books got %d items, want 2: %+v", len(listed), listed)
	}
	for _, target := range []string{"/api/v1/books/authors", "/api/v1/books/series"} {
		assertStatus200(t, "books-only "+target, h.doJSON(http.MethodGet, target, booksUser.token, nil))
		assertAppRefused(t, "files-only "+target, h.doJSON(http.MethodGet, target, filesOnly.token, nil))
	}
	for _, bookPath := range []string{"shared/manual.pdf", "shared/novel.epub"} {
		assertStatus200(t, "stat "+bookPath, h.doJSON(http.MethodGet, "/api/v1/files/stat?filePath="+url.QueryEscape(bookPath), booksUser.token, nil))
		assertStatus200(t, "download "+bookPath, h.doJSON(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(bookPath), booksUser.token, nil))
		assertDownloadTokenWorks(t, h, booksUser.token, bookPath)
	}
	assertByTypeContains(t, h.doJSON(http.MethodGet, "/api/v1/files/by-type?fileType=pdf", booksUser.token, nil), "shared/manual.pdf")
	assertByTypeContains(t, h.doJSON(http.MethodGet, "/api/v1/files/by-type?fileType=epub", booksUser.token, nil), "shared/novel.epub")
	assertContentSearchPaths(t, h.doJSON(http.MethodGet, "/api/v1/files/search/content?q=unicorn", booksUser.token, nil), "shared/manual.pdf", "shared/novel.epub")

	// The reader routes open a shared EPUB for Books-only (#4839). The fixture
	// is a zip with no package document, so the reader names it malformed.
	manifest := h.doJSON(http.MethodGet, "/api/v1/books/manifest?path=shared/novel.epub", booksUser.token, nil)
	if manifest.Code != http.StatusUnprocessableEntity || !strings.Contains(manifest.Body.String(), `"code":"malformed"`) {
		t.Errorf("books manifest = %d %s, want 422 malformed", manifest.Code, manifest.Body.String())
	}
	writeFixtureFile(t, filepath.Join(h.filesDir, "private", "novel.epub"), zipBytes(t, map[string][]byte{"mimetype": []byte("application/epub+zip")}))
	if w := h.doJSON(http.MethodGet, "/api/v1/books/manifest?path=private/novel.epub", booksUser.token, nil); w.Code != http.StatusNotFound {
		t.Errorf("books manifest outside the share = %d, want 404", w.Code)
	}
	assertCommonEditorRefusals(t, h, booksUser.token, "shared/books-blocked")
	assertAppRefused(t, "books upload pdf", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared", booksUser.token, "files", "book.pdf", []byte("%PDF-1.4\n")))
	assertAppRefused(t, "books upload epub", h.doMultipart(http.MethodPost, "/api/v1/files/upload/shared", booksUser.token, "files", "book.epub", []byte("pk")))
	assertAppRefused(t, "books upload-session pdf", h.doJSON(http.MethodPost, "/api/v1/files/upload-session", booksUser.token, map[string]any{
		"rootDir": "shared", "fileName": "book.pdf", "totalSize": 4,
	}))
	assertAppRefused(t, "books list upload-sessions", h.doJSON(http.MethodGet, "/api/v1/files/upload-sessions", booksUser.token, nil))
	assertAppRefused(t, "books move pdf", h.doJSON(http.MethodPut, "/api/v1/files", booksUser.token, map[string]any{
		"oldFilePath": "shared/manual.pdf", "newFilePath": "shared/manual-copy.pdf",
	}))
	assertAppRefused(t, "books delete pdf", h.doJSON(http.MethodDelete, "/api/v1/files?rootDir=shared&filePaths=manual.pdf", booksUser.token, nil))
	assertAppRefused(t, "books delete epub", h.doJSON(http.MethodDelete, "/api/v1/files?rootDir=shared&filePaths=novel.epub", booksUser.token, nil))
	assertAppRefused(t, "books modified-time pdf", h.doJSON(http.MethodPut, "/api/v1/files/modified-time", booksUser.token, map[string]any{
		"filePath": "shared/manual.pdf", "modifiedAt": "2026-01-02T03:04:05Z",
	}))
	assertAppRefused(t, "books list versions pdf", h.doJSON(http.MethodGet, "/api/v1/versions?path=shared/manual.pdf", booksUser.token, nil))
	assertAppRefused(t, "books create version pdf", h.doJSON(http.MethodPost, "/api/v1/versions", booksUser.token, map[string]any{
		"path": "shared/manual.pdf", "kind": "named", "label": "nope",
	}))
	assertAppRefused(t, "books download qdoc", h.doJSON(http.MethodGet, "/api/v1/files/download?filePath=shared/plan.qdoc", booksUser.token, nil))
	assertAppRefused(t, "books by-type qdoc", h.doJSON(http.MethodGet, "/api/v1/files/by-type?fileType=qdoc", booksUser.token, nil))

	// Files without docs/sheets/slides/books continues to handle all file types.
	for _, relPath := range []string{
		"shared/plan.qdoc",
		"shared/budget.qsheet",
		"shared/deck.qslide",
		"shared/manual.pdf",
		"shared/novel.epub",
	} {
		assertStatus200(t, "files-only download "+relPath, h.doJSON(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(relPath), filesOnly.token, nil))
	}
	assertStatus200(t, "files-only list versions qdoc", h.doJSON(http.MethodGet, "/api/v1/versions?path=shared/plan.qdoc", filesOnly.token, nil))
	assertStatus200(t, "files-only export xlsx", h.doJSON(http.MethodGet, "/api/v1/files/export/xlsx?filePath=shared/budget.qsheet", filesOnly.token, nil))
	assertStatus200(t, "files-only export csv", h.doJSON(http.MethodGet, "/api/v1/files/export/csv?filePath=shared/budget.qsheet", filesOnly.token, nil))
	assertStatus200(t, "files-only export pptx", h.doJSON(http.MethodGet, "/api/v1/files/export/pptx?filePath=shared/deck.qslide", filesOnly.token, nil))
	assertAppRefused(t, "files-only GET /books", h.doJSON(http.MethodGet, "/api/v1/books", filesOnly.token, nil))
	assertAppRefused(t, "files-only GET /books/manifest", h.doJSON(http.MethodGet, "/api/v1/books/manifest?path=shared/novel.epub", filesOnly.token, nil))
}
