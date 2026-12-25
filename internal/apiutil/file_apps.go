package apiutil

import (
	"errors"
	"log/slog"
	"slices"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

func editorAppForFileType(fileType storageutil.FileType) string {
	switch fileType {
	case storageutil.FileTypeQdoc:
		return authutil.AppDocs
	case storageutil.FileTypeQsheet:
		return authutil.AppSheets
	case storageutil.FileTypeQslide:
		return authutil.AppSlides
	default:
		return ""
	}
}

// FileTypeReadApps returns the app grants allowed to read files of fileType,
// always including [authutil.AppFiles] (#4121). Music and Videos open the audio
// and video files they list without Files (#5325).
func FileTypeReadApps(fileType storageutil.FileType) []string {
	if app := editorAppForFileType(fileType); app != "" {
		return []string{authutil.AppFiles, app}
	}
	if storageutil.IsBookFileType(fileType) {
		return []string{authutil.AppFiles, authutil.AppBooks}
	}
	switch fileType {
	case storageutil.FileTypeAudio:
		return []string{authutil.AppFiles, authutil.AppMusic}
	case storageutil.FileTypeVideo:
		return []string{authutil.AppFiles, authutil.AppVideos}
	default:
		return []string{authutil.AppFiles}
	}
}

// FileReadApps returns the app grants allowed to read filePath by extension
// (#4121), also granting Books read access to .m4b audiobooks and audio files
// inside Audiobooks/Books folders (#4932).
func FileReadApps(filePath string) []string {
	if audiobookutil.IsSingleFileAudiobook(filePath) ||
		(audiobookutil.IsAudioFile(filePath) && audiobookutil.InAudiobookLibraryDir(audiobookutil.FolderOf(filePath))) {
		return append(FileTypeReadApps(storageutil.FileTypeAudio), authutil.AppBooks)
	}
	return FileTypeReadApps(storageutil.DetermineFileTypeFromPath(filePath))
}

// FileWriteApps returns the app grants allowed to create, modify, move, or
// delete filePath by extension (#4121). Books grants read-only access to books,
// as Music and Videos do to their media, so those files still require [authutil.AppFiles] for writes.
func FileWriteApps(filePath string) []string {
	if app := editorAppForFileType(storageutil.DetermineFileTypeFromPath(filePath)); app != "" {
		return []string{authutil.AppFiles, app}
	}
	return []string{authutil.AppFiles}
}

// CallerApps returns the signed-in caller's granted apps (#4121). Requests
// without an authenticated caller return unrestricted=true so isolated tests
// without an account behave like [RequireApp]. Failed lookups fail closed with
// 503.
func CallerApps(c *gin.Context, database *db.DatabaseSqlc) (apps []string, unrestricted bool, resp *serverutil.Response) {
	userID := OptionalCallerID(c)
	if userID == 0 {
		return nil, true, nil
	}
	if database == nil || database.Queries == nil {
		return nil, false, serverutil.ServiceUnavailable(errors.New("service unavailable"))
	}
	apps, err := authutil.ListUserApps(c.Request.Context(), database.Queries, userID)
	if err != nil {
		slog.Warn("app grant lookup failed", "error", err)
		return nil, false, serverutil.ServiceUnavailable(errors.New("service unavailable"))
	}
	return apps, slices.Contains(apps, authutil.AppFiles), nil
}
