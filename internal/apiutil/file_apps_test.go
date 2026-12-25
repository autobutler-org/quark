package apiutil

import (
	"errors"
	"net/http"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestFileAppMappings(t *testing.T) {
	typeCase := []struct {
		fileType storageutil.FileType
		want     []string
	}{
		{storageutil.FileTypeQdoc, []string{authutil.AppFiles, authutil.AppDocs}},
		{storageutil.FileTypeQsheet, []string{authutil.AppFiles, authutil.AppSheets}},
		{storageutil.FileTypeQslide, []string{authutil.AppFiles, authutil.AppSlides}},
		{storageutil.FileTypePDF, []string{authutil.AppFiles, authutil.AppBooks}},
		{storageutil.FileTypeEpub, []string{authutil.AppFiles, authutil.AppBooks}},
		{storageutil.FileTypeCBZ, []string{authutil.AppFiles, authutil.AppBooks}},
		{storageutil.FileTypeFB2, []string{authutil.AppFiles, authutil.AppBooks}},
		{storageutil.FileTypeMobi, []string{authutil.AppFiles, authutil.AppBooks}},
		{storageutil.FileTypeCBR, []string{authutil.AppFiles, authutil.AppBooks}},
		{storageutil.FileTypeCB7, []string{authutil.AppFiles, authutil.AppBooks}},
		{storageutil.FileTypeCBT, []string{authutil.AppFiles, authutil.AppBooks}},
		{storageutil.FileTypeAudio, []string{authutil.AppFiles, authutil.AppMusic}},
		{storageutil.FileTypeVideo, []string{authutil.AppFiles, authutil.AppVideos}},
		{storageutil.FileTypeDocx, []string{authutil.AppFiles}},
		{storageutil.FileTypeXlsx, []string{authutil.AppFiles}},
		{storageutil.FileTypeSlideshow, []string{authutil.AppFiles}},
		{storageutil.FileTypeFolder, []string{authutil.AppFiles}},
		{"", []string{authutil.AppFiles}},
	}
	for _, tc := range typeCase {
		if got := FileTypeReadApps(tc.fileType); !slices.Equal(got, tc.want) {
			t.Errorf("FileTypeReadApps(%q) = %v, want %v", tc.fileType, got, tc.want)
		}
	}

	pathCases := []struct {
		path      string
		wantRead  []string
		wantWrite []string
	}{
		{"notes/plan.qdoc", []string{authutil.AppFiles, authutil.AppDocs}, []string{authutil.AppFiles, authutil.AppDocs}},
		{"notes/PLAN.QDOC", []string{authutil.AppFiles, authutil.AppDocs}, []string{authutil.AppFiles, authutil.AppDocs}},
		{"budget.qsheet", []string{authutil.AppFiles, authutil.AppSheets}, []string{authutil.AppFiles, authutil.AppSheets}},
		{"deck.qslide", []string{authutil.AppFiles, authutil.AppSlides}, []string{authutil.AppFiles, authutil.AppSlides}},
		{"manual.pdf", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"novel.EPUB", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"issue1.CBZ", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"book.m4b", []string{authutil.AppFiles, authutil.AppMusic, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"Audiobooks/Dune/01.mp3", []string{authutil.AppFiles, authutil.AppMusic, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"Movies/Heat.mkv", []string{authutil.AppFiles, authutil.AppVideos}, []string{authutil.AppFiles}},
		{"Music/Band/01.mp3", []string{authutil.AppFiles, authutil.AppMusic}, []string{authutil.AppFiles}},
		{"novel.fb2", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"novel.fb2.zip", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"novel.fbz", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"NOVEL.FB2.ZIP", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"novel.mobi", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"novel.azw3", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"novel.AZW", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"issue2.CBR", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"issue3.CB7", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"issue4.CBT", []string{authutil.AppFiles, authutil.AppBooks}, []string{authutil.AppFiles}},
		{"report.docx", []string{authutil.AppFiles}, []string{authutil.AppFiles}},
		{"photo.jpg", []string{authutil.AppFiles}, []string{authutil.AppFiles}},
		{"folder", []string{authutil.AppFiles}, []string{authutil.AppFiles}},
	}
	for _, tc := range pathCases {
		if got := FileReadApps(tc.path); !slices.Equal(got, tc.wantRead) {
			t.Errorf("FileReadApps(%q) = %v, want %v", tc.path, got, tc.wantRead)
		}
		if got := FileWriteApps(tc.path); !slices.Equal(got, tc.wantWrite) {
			t.Errorf("FileWriteApps(%q) = %v, want %v", tc.path, got, tc.wantWrite)
		}
	}
}

func TestCallerApps(t *testing.T) {
	c := newTestContext("/test")
	apps, unrestricted, resp := CallerApps(c, nil)
	if !unrestricted || resp != nil || len(apps) != 0 {
		t.Fatalf("unauthenticated CallerApps = (%v, %v, %+v); want (nil, true, nil)", apps, unrestricted, resp)
	}

	ctxutil.With(c, "userID", int64(5))
	if _, _, resp := CallerApps(c, nil); resp == nil || resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("nil db got %+v, want 503", resp)
	}

	errDB := &db.DatabaseSqlc{Queries: &stubAppQuerier{err: errors.New("boom")}}
	if _, _, resp := CallerApps(c, errDB); resp == nil || resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("db err got %+v, want 503", resp)
	}

	stubDB := &db.DatabaseSqlc{Queries: &stubAppQuerier{
		byUser: map[int64][]string{
			5: {authutil.AppDocs, authutil.AppBooks},
			6: {authutil.AppFiles, authutil.AppDocs},
		},
	}}
	apps, unrestricted, resp = CallerApps(c, stubDB)
	if resp != nil || unrestricted || !slices.Equal(apps, []string{authutil.AppDocs, authutil.AppBooks}) {
		t.Fatalf("docs+books CallerApps = (%v, %v, %+v); want ([docs books], false, nil)", apps, unrestricted, resp)
	}

	ctxutil.With(c, "userID", int64(6))
	apps, unrestricted, resp = CallerApps(c, stubDB)
	if resp != nil || !unrestricted || !slices.Equal(apps, []string{authutil.AppFiles, authutil.AppDocs}) {
		t.Fatalf("files+docs CallerApps = (%v, %v, %+v); want ([files docs], true, nil)", apps, unrestricted, resp)
	}
}
