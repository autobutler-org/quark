package albums

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"path"
	"path/filepath"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/shares"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"golang.org/x/time/rate"
)

const (
	// GuestUploadPublicPrefix is the unauthenticated URL prefix serving
	// write-only album guest upload links (#4183). Separate from /s/ so a
	// guest upload token can never download files and a share token can never
	// accept uploads.
	GuestUploadPublicPrefix = "/u/"

	// DefaultGuestMaxUploads is the default maximum number of photos or videos
	// accepted through one guest upload link.
	DefaultGuestMaxUploads int64 = 200

	// MaxGuestMaxUploads caps owner-configured per-link photo counts.
	MaxGuestMaxUploads int64 = 1000

	// DefaultGuestMaxBytes is the default total byte cap (4 GiB) for one guest
	// upload link.
	DefaultGuestMaxBytes int64 = 4 << 30

	// MaxGuestMaxBytes caps owner-configured per-link byte totals (20 GiB).
	MaxGuestMaxBytes int64 = 20 << 30

	// DefaultMaxGuestFileBytes caps a single guest-uploaded photo or video at
	// 512 MiB, generous for 4K phone clips while keeping one connection bounded.
	DefaultMaxGuestFileBytes int64 = 512 << 20

	// GuestUploadRate is the sustained per-IP / per-link upload rate (1 upload
	// every 2 seconds) for unauthenticated guest uploads.
	GuestUploadRate rate.Limit = 0.5

	// GuestUploadBurst allows a guest selecting a batch of photos at once to
	// upload smoothly before sustained throttling applies.
	GuestUploadBurst = 15

	// MaxGuestNameRunes bounds the optional display name a guest types.
	MaxGuestNameRunes = 80

	guestUploadsFolderName = "Guest uploads"
	guestPhotosDirName     = "Photos"
	guestSniffBytes        = 512
	maxCollisionRetries    = 1000
)

var (
	errGuestInvalidBody     error = serverutil.NewHttpError(http.StatusBadRequest, "invalid guest upload link request")
	errGuestInvalidID       error = serverutil.NewHttpError(http.StatusBadRequest, "invalid guest upload link id")
	errGuestInvalidFolder   error = serverutil.NewHttpError(http.StatusBadRequest, "choose a folder you own inside your files; whole drives, home folders, and trash can't be used")
	errGuestFolderNotDir    error = serverutil.NewHttpError(http.StatusBadRequest, "that path is a file, not a folder")
	errGuestInvalidMaxFiles error = serverutil.NewHttpError(http.StatusBadRequest, "choose a photo limit between 1 and 1000")
	errGuestInvalidMaxBytes error = serverutil.NewHttpError(http.StatusBadRequest, "choose a size limit up to 20 GB")
	errGuestLinkNotFound    error = serverutil.NewHttpError(http.StatusNotFound, "guest upload link not found")
	errGuestLinkExpired     error = serverutil.NewHttpError(http.StatusGone, "this upload link has expired")
	errGuestUnsupportedType error = serverutil.NewHttpError(http.StatusUnsupportedMediaType, "only photos and videos can be added through this link")
	errGuestEmptyFile       error = serverutil.NewHttpError(http.StatusBadRequest, "empty files can't be uploaded")
	errGuestFileTooLarge    error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, "that file is too large for this upload link")
	errGuestQuotaReached    error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, "this upload link has reached its photo or storage limit")
	errGuestRequestTooLarge error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, "that is too much to send at once, so please add fewer photos at a time")
	errGuestTooManyFields   error = serverutil.NewHttpError(http.StatusBadRequest, "this upload has too many form fields")
	errGuestDriveMissing    error = serverutil.NewHttpError(http.StatusNotFound, "the album's storage drive isn't connected right now")
	errGuestStreamLimit           = errors.New("guest upload byte limit exceeded")
)

// GuestUploadContributorJSON summarizes one guest's uploads through a link.
type GuestUploadContributorJSON struct {
	// Name is the optional name the guest typed; empty means unnamed ("A guest").
	Name           string `json:"name"`
	PhotoCount     int64  `json:"photoCount"`
	TotalBytes     int64  `json:"totalBytes"`
	LastUploadedAt string `json:"lastUploadedAt"`
}

// GuestUploadLinkJSON is one album guest upload link returned by the management API.
type GuestUploadLinkJSON struct {
	ID             int64                        `json:"id"`
	AlbumID        int64                        `json:"albumId"`
	Path           string                       `json:"path"`
	DeviceSerial   string                       `json:"deviceSerial"`
	RelPath        string                       `json:"relPath"`
	ExpiresAt      *time.Time                   `json:"expiresAt"`
	Expired        bool                         `json:"expired"`
	CreatedAt      time.Time                    `json:"createdAt"`
	LastAccessedAt *time.Time                   `json:"lastAccessedAt"`
	MaxUploads     int64                        `json:"maxUploads"`
	MaxBytes       int64                        `json:"maxBytes"`
	UploadedCount  int64                        `json:"uploadedCount"`
	UploadedBytes  int64                        `json:"uploadedBytes"`
	Contributors   []GuestUploadContributorJSON `json:"contributors"`
}

// GuestUploadLinksResponse wraps an album's guest upload links and the default
// album folder path shown when creating a new link.
type GuestUploadLinksResponse struct {
	AlbumID       int64                 `json:"albumId"`
	DefaultFolder string                `json:"defaultFolder"`
	Items         []GuestUploadLinkJSON `json:"items"`
}

// CreateGuestUploadLinkParams holds inputs for creating a new album guest upload link.
type CreateGuestUploadLinkParams struct {
	Access           accessutil.Access
	AlbumID          int64
	DeviceSerial     string
	RelPath          string
	ExpiresInSeconds *int64
	MaxUploads       *int64
	MaxBytes         *int64
}

// ListGuestUploadLinks returns every guest upload link on albumID, newest first,
// together with its contributor summary. Only the owner of an ordinary album
// may call it (403 for recipients/system/collection, 404 for non-members).
func ListGuestUploadLinks(ctx context.Context, deps Deps, access accessutil.Access, albumID int64) (GuestUploadLinksResponse, error) {
	album, err := requireGuestLinkOwner(ctx, deps.Database.Queries, access.Principal().UserID, albumID)
	if err != nil {
		return GuestUploadLinksResponse{}, err
	}
	rows, err := deps.Database.Queries.ListGuestUploadLinksByAlbum(ctx, albumID)
	if err != nil {
		return GuestUploadLinksResponse{}, err
	}
	contributions, err := deps.Database.Queries.ListGuestUploadContributionsByAlbum(ctx, albumID)
	if err != nil {
		return GuestUploadLinksResponse{}, err
	}
	byLink := make(map[int64][]GuestUploadContributorJSON)
	for _, c := range contributions {
		byLink[c.LinkID] = append(byLink[c.LinkID], GuestUploadContributorJSON{
			Name:           c.GuestName,
			PhotoCount:     c.PhotoCount,
			TotalBytes:     c.TotalBytes,
			LastUploadedAt: sqlutil.FormatTime(c.LastUploadedAt),
		})
	}
	now := deps.now()
	items := make([]GuestUploadLinkJSON, 0, len(rows))
	for _, row := range rows {
		items = append(items, guestUploadLinkFromRow(
			now,
			row.ID,
			row.AlbumID.Int64,
			row.Token,
			row.DeviceSerial,
			row.RelPath,
			row.ExpiresAt,
			row.CreatedAt,
			row.LastAccessedAt,
			row.MaxUploads,
			row.MaxBytes,
			row.UploadedCount,
			row.UploadedBytes,
			byLink[row.ID],
		))
	}
	defaultFolder := defaultGuestUploadFolder(ctx, deps.Database.Queries, access.Principal().UserID, album.Name)
	return GuestUploadLinksResponse{
		AlbumID:       albumID,
		DefaultFolder: defaultFolder,
		Items:         items,
	}, nil
}

// CreateGuestUploadLink creates a write-only guest upload link for one ordinary
// album owned by the caller, reusing share_links expiry and token generation.
func CreateGuestUploadLink(ctx context.Context, deps Deps, params CreateGuestUploadLinkParams) (GuestUploadLinkJSON, error) {
	album, err := requireGuestLinkOwner(ctx, deps.Database.Queries, params.Access.Principal().UserID, params.AlbumID)
	if err != nil {
		return GuestUploadLinkJSON{}, err
	}
	now := deps.now()
	expiresAt, err := shares.ResolveExpiry(now, params.ExpiresInSeconds, true)
	if err != nil {
		return GuestUploadLinkJSON{}, err
	}
	maxUploads := DefaultGuestMaxUploads
	if params.MaxUploads != nil {
		if *params.MaxUploads <= 0 || *params.MaxUploads > MaxGuestMaxUploads {
			return GuestUploadLinkJSON{}, errGuestInvalidMaxFiles
		}
		maxUploads = *params.MaxUploads
	}
	maxBytes := DefaultGuestMaxBytes
	if params.MaxBytes != nil {
		if *params.MaxBytes <= 0 || *params.MaxBytes > MaxGuestMaxBytes {
			return GuestUploadLinkJSON{}, errGuestInvalidMaxBytes
		}
		maxBytes = *params.MaxBytes
	}

	serial, relPath, err := resolveGuestUploadFolder(ctx, deps, params.Access, album.Name, params.DeviceSerial, params.RelPath)
	if err != nil {
		return GuestUploadLinkJSON{}, err
	}

	token, err := shares.GenerateToken()
	if err != nil {
		return GuestUploadLinkJSON{}, fmt.Errorf("generate guest upload token: %w", err)
	}

	created, err := deps.Database.Queries.CreateGuestUploadLink(ctx, db.CreateGuestUploadLinkParams{
		Token:        token,
		AlbumID:      params.AlbumID,
		DeviceSerial: serial,
		RelPath:      relPath,
		CreatedBy:    params.Access.Principal().UserID,
		ExpiresAt:    expiresAt,
		MaxUploads:   maxUploads,
		MaxBytes:     maxBytes,
	})
	if err != nil {
		return GuestUploadLinkJSON{}, err
	}

	shares.PublishChanged(deps.EventBus, eventbus.ShareLinksChanged{
		LinkID:       created.ID,
		DeviceSerial: created.DeviceSerial,
		RelPath:      created.RelPath,
		UserID:       created.CreatedBy,
	})
	return guestUploadLinkFromRow(
		now,
		created.ID,
		created.AlbumID.Int64,
		created.Token,
		created.DeviceSerial,
		created.RelPath,
		created.ExpiresAt,
		created.CreatedAt,
		created.LastAccessedAt,
		created.MaxUploads,
		created.MaxBytes,
		created.UploadedCount,
		created.UploadedBytes,
		nil,
	), nil
}

// UpdateGuestUploadLinkExpiry extends or changes a guest upload link's expiry,
// reusing share_links expiry validation and update queries.
func UpdateGuestUploadLinkExpiry(
	ctx context.Context,
	deps Deps,
	access accessutil.Access,
	albumID, linkID int64,
	expiresInSeconds *int64,
) (GuestUploadLinkJSON, error) {
	if linkID <= 0 {
		return GuestUploadLinkJSON{}, errGuestInvalidID
	}
	if _, err := requireGuestLinkOwner(ctx, deps.Database.Queries, access.Principal().UserID, albumID); err != nil {
		return GuestUploadLinkJSON{}, err
	}
	existing, err := deps.Database.Queries.GetGuestUploadLinkByID(ctx, db.GetGuestUploadLinkByIDParams{
		ID:      linkID,
		AlbumID: albumID,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return GuestUploadLinkJSON{}, errGuestLinkNotFound
	}
	if err != nil {
		return GuestUploadLinkJSON{}, err
	}

	now := deps.now()
	expiresAt, err := shares.ResolveExpiry(now, expiresInSeconds, false)
	if err != nil {
		return GuestUploadLinkJSON{}, err
	}

	updated, err := deps.Database.Queries.UpdateShareLinkExpiry(ctx, db.UpdateShareLinkExpiryParams{
		ID:        linkID,
		ExpiresAt: expiresAt,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return GuestUploadLinkJSON{}, errGuestLinkNotFound
	}
	if err != nil {
		return GuestUploadLinkJSON{}, err
	}

	shares.PublishChanged(deps.EventBus, eventbus.ShareLinksChanged{
		LinkID:       updated.ID,
		DeviceSerial: updated.DeviceSerial,
		RelPath:      updated.RelPath,
		UserID:       updated.CreatedBy,
	})
	contributions, _ := loadLinkContributors(ctx, deps.Database.Queries, albumID, linkID)
	return guestUploadLinkFromRow(
		now,
		updated.ID,
		albumID,
		updated.Token,
		updated.DeviceSerial,
		updated.RelPath,
		updated.ExpiresAt,
		updated.CreatedAt,
		updated.LastAccessedAt,
		existing.MaxUploads,
		existing.MaxBytes,
		existing.UploadedCount,
		existing.UploadedBytes,
		contributions,
	), nil
}

// RevokeGuestUploadLink deletes a guest upload link immediately so no further
// uploads are accepted. Photos already uploaded stay in the album and folder.
func RevokeGuestUploadLink(ctx context.Context, deps Deps, access accessutil.Access, albumID, linkID int64) error {
	if linkID <= 0 {
		return errGuestInvalidID
	}
	if _, err := requireGuestLinkOwner(ctx, deps.Database.Queries, access.Principal().UserID, albumID); err != nil {
		return err
	}
	existing, err := deps.Database.Queries.GetGuestUploadLinkByID(ctx, db.GetGuestUploadLinkByIDParams{
		ID:      linkID,
		AlbumID: albumID,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return errGuestLinkNotFound
	}
	if err != nil {
		return err
	}
	deleted, err := deps.Database.Queries.DeleteShareLink(ctx, linkID)
	if err != nil {
		return err
	}
	if deleted == 0 {
		return errGuestLinkNotFound
	}
	shares.PublishChanged(deps.EventBus, eventbus.ShareLinksChanged{
		LinkID:       existing.ID,
		DeviceSerial: existing.DeviceSerial,
		RelPath:      existing.RelPath,
		UserID:       existing.CreatedBy,
	})
	return nil
}

// GuestUploadResult describes one photo or video accepted through a guest link.
// It intentionally omits internal storage paths and device serials.
type GuestUploadResult struct {
	FileName      string `json:"fileName"`
	Size          int64  `json:"size"`
	UploadedCount int64  `json:"uploadedCount"`
	MaxUploads    int64  `json:"maxUploads"`
}

// SaveGuestUpload streams one photo or video part from a guest upload link into
// the link's target folder without buffering the file in memory, enforces file
// type (extension + magic header), per-file size, and atomic per-link quotas,
// and adds the photo to the album attributed to the guest.
func SaveGuestUpload(
	ctx context.Context,
	deps Deps,
	link db.GetGuestUploadLinkByTokenRow,
	rawFileName string,
	rawGuestName string,
	body io.Reader,
) (GuestUploadResult, error) {
	now := deps.now()
	if shares.IsExpiredAt(now, link.ExpiresAt) {
		return GuestUploadResult{}, errGuestLinkExpired
	}
	if link.OwnerStatus != authutil.StatusActive || link.AlbumSmartType.Valid || link.AlbumRules.Valid {
		return GuestUploadResult{}, errGuestLinkNotFound
	}
	if storageutil.IsTrashPath(link.RelPath) || shares.IsBroadRoot(link.DeviceSerial, link.RelPath) {
		return GuestUploadResult{}, errGuestLinkNotFound
	}

	// Quick pre-check before reading body bytes so a full link rejects immediately.
	if link.UploadedCount >= link.MaxUploads || link.UploadedBytes >= link.MaxBytes {
		return GuestUploadResult{}, errGuestQuotaReached
	}

	// Sanitize filename so guests can never traverse outside link.RelPath.
	safeName := storageutil.SafeFileName(filepath.Base(strings.TrimSpace(rawFileName)))
	if safeName == "" || safeName == "." || safeName == ".." {
		return GuestUploadResult{}, errGuestUnsupportedType
	}
	ft := storageutil.DetermineFileTypeFromPath(safeName)
	if ft != storageutil.FileTypeImage && ft != storageutil.FileTypeVideo {
		return GuestUploadResult{}, errGuestUnsupportedType
	}

	// Read only the first 512 bytes to verify the media signature without buffering.
	head := make([]byte, guestSniffBytes)
	nHead, readErr := io.ReadFull(body, head)
	if readErr != nil && !errors.Is(readErr, io.EOF) && !errors.Is(readErr, io.ErrUnexpectedEOF) {
		return GuestUploadResult{}, readErr
	}
	head = head[:nHead]
	if len(head) == 0 {
		return GuestUploadResult{}, errGuestEmptyFile
	}
	if !isAllowedMediaHeader(ft, head) {
		return GuestUploadResult{}, errGuestUnsupportedType
	}

	fsys, err := vfs.FilesFS(deps.VFSRegistry, link.DeviceSerial)
	if err != nil {
		return GuestUploadResult{}, errGuestDriveMissing
	}

	// Checked before the folder is made or a byte is written, and again as the
	// file streams in.
	space := deps.guestSpace.reader(ctx, fsys, link.DeviceSerial, io.MultiReader(bytes.NewReader(head), body))
	defer space.Close()
	if err := space.check(); err != nil {
		return GuestUploadResult{}, err
	}

	maxFileBytes := deps.maxGuestFileBytes()
	remainingLinkBytes := link.MaxBytes - link.UploadedBytes
	streamLimit := min(maxFileBytes, remainingLinkBytes)
	exceededByQuota := remainingLinkBytes < maxFileBytes

	// space joins the sniffed header to the rest of the network stream, so the
	// file streams directly from wire to VFS without buffering in memory.
	lr := &guestLimitedReader{r: space, limit: streamLimit}
	digest := sha256.New()
	teed := io.TeeReader(lr, digest)

	targetRelPath, writtenName, err := streamGuestFileToVFS(ctx, fsys, link.RelPath, safeName, teed, lr)
	if err != nil {
		if errors.Is(err, errGuestStreamLimit) || lr.exceeded {
			if exceededByQuota {
				return GuestUploadResult{}, errGuestQuotaReached
			}
			return GuestUploadResult{}, errGuestFileTooLarge
		}
		if space.full || storageutil.IsNoSpace(err) {
			return GuestUploadResult{}, errGuestNoSpace
		}
		return GuestUploadResult{}, err
	}
	size := lr.n
	shaHex := hex.EncodeToString(digest.Sum(nil))
	guestName := sanitizeGuestName(rawGuestName)

	// Atomically reserve quota and verify the link has not expired or been
	// revoked while the file was streaming in. If another upload beat us to the
	// cap or the link was revoked/expired, delete the just-written file cleanly.
	reserved, err := deps.Database.Queries.ReserveGuestUploadQuota(ctx, db.ReserveGuestUploadQuotaParams{
		ID:        link.ID,
		FileBytes: size,
		Now:       sql.NullTime{Time: deps.now(), Valid: true},
	})
	if err != nil {
		_ = fsys.Delete(ctx, targetRelPath, vfs.DeleteOptions{})
		return GuestUploadResult{}, err
	}
	if reserved == 0 {
		_ = fsys.Delete(ctx, targetRelPath, vfs.DeleteOptions{})
		current, checkErr := deps.Database.Queries.GetGuestUploadLinkByToken(ctx, link.Token)
		if errors.Is(checkErr, sql.ErrNoRows) {
			return GuestUploadResult{}, errGuestLinkNotFound
		}
		if checkErr == nil && shares.IsExpiredAt(deps.now(), current.ExpiresAt) {
			return GuestUploadResult{}, errGuestLinkExpired
		}
		return GuestUploadResult{}, errGuestQuotaReached
	}

	if err := deps.Database.Queries.RecordGuestUploadContribution(ctx, db.RecordGuestUploadContributionParams{
		LinkID:    link.ID,
		GuestName: guestName,
		FileBytes: size,
	}); err != nil {
		slog.Warn("guest_upload: failed to record contributor summary", "linkId", link.ID, "err", err)
	}

	canonicalTarget := accessutil.Canonical(targetRelPath)
	if _, err := deps.Database.Queries.AddGuestPhotoToAlbum(ctx, db.AddGuestPhotoToAlbumParams{
		AlbumID:      link.AlbumID.Int64,
		DeviceSerial: link.DeviceSerial,
		RelPath:      canonicalTarget,
		GuestName:    guestName,
	}); err != nil {
		slog.Error("guest_upload: failed to attach uploaded photo to album", "albumId", link.AlbumID.Int64, "path", canonicalTarget, "err", err)
		return GuestUploadResult{}, err
	}

	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx:         ctx,
		Queries:     deps.Database.Queries,
		FS:          fsys,
		Serial:      link.DeviceSerial,
		RelPath:     canonicalTarget,
		ContentHash: shaHex,
	}); err != nil {
		slog.Warn("guest_upload: failed to store content hash", "path", canonicalTarget, "err", err)
	}

	if deps.EventBus != nil {
		deps.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         link.RelPath,
			DeviceSerial: link.DeviceSerial,
		})
		publishAlbumChanged(ctx, deps.Database.Queries, deps.EventBus, link.AlbumID.Int64)
		shares.PublishChanged(deps.EventBus, eventbus.ShareLinksChanged{
			LinkID:       link.ID,
			DeviceSerial: link.DeviceSerial,
			RelPath:      link.RelPath,
			UserID:       link.CreatedBy,
		})
	}

	return GuestUploadResult{
		FileName:      writtenName,
		Size:          size,
		UploadedCount: link.UploadedCount + 1,
		MaxUploads:    link.MaxUploads,
	}, nil
}

// requireGuestLinkOwner verifies callerID owns an ordinary album (never
// Favorites, To-Do, collections, or shared-with-me albums).
func requireGuestLinkOwner(ctx context.Context, q db.Querier, callerID, albumID int64) (db.PhotoAlbum, error) {
	acc, err := ResolveAlbumAccess(ctx, q, callerID, albumID)
	if err != nil {
		return db.PhotoAlbum{}, err
	}
	switch acc.Role {
	case RoleNone:
		return db.PhotoAlbum{}, sql.ErrNoRows
	case RoleOwner:
		if !ShareableAlbum(acc.Album) {
			return db.PhotoAlbum{}, ErrAlbumNotShareable
		}
		return acc.Album, nil
	default:
		return db.PhotoAlbum{}, ErrShareForbidden
	}
}

func defaultGuestUploadFolder(ctx context.Context, q db.Querier, ownerID int64, albumName string) string {
	user, err := q.GetUserByID(ctx, ownerID)
	if err != nil || user.Username == "" {
		return ""
	}
	folderName := storageutil.SafeFileName(strings.TrimSpace(albumName))
	if folderName == "" || folderName == "." || folderName == ".." {
		folderName = "Album"
	}
	return accessutil.Canonical(path.Join(authutil.UsersDirName, user.Username, guestPhotosDirName, guestUploadsFolderName, folderName))
}

func resolveGuestUploadFolder(
	ctx context.Context,
	deps Deps,
	access accessutil.Access,
	albumName, rawSerial, rawRelPath string,
) (string, string, error) {
	serial := strings.TrimSpace(rawSerial)
	trimmedRel := strings.TrimSpace(rawRelPath)
	if trimmedRel == "" {
		if serial != "" {
			return "", "", errGuestInvalidFolder
		}
		trimmedRel = defaultGuestUploadFolder(ctx, deps.Database.Queries, access.Principal().UserID, albumName)
	}
	if hasPathTraversal(trimmedRel) {
		return "", "", errGuestInvalidFolder
	}
	rel := accessutil.Canonical(trimmedRel)
	if rel == "" || storageutil.IsTrashPath(rel) || shares.IsBroadRoot(serial, rel) {
		return "", "", errGuestInvalidFolder
	}
	if !access.Check(serial, rel, accessutil.Owner).Allowed {
		return "", "", errGuestInvalidFolder
	}
	fsys, err := vfs.FilesFS(deps.VFSRegistry, serial)
	if err != nil {
		return "", "", errGuestDriveMissing
	}
	if info, statErr := fsys.Stat(ctx, rel); statErr == nil {
		if !info.IsDir {
			return "", "", errGuestFolderNotDir
		}
		return serial, rel, nil
	} else if !errors.Is(statErr, vfs.ErrNotFound) {
		return "", "", statErr
	}
	if err := fsys.MkdirAll(ctx, rel); err != nil {
		return "", "", err
	}
	if deps.EventBus != nil {
		deps.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventNewFolder,
			Path:         rel,
			DeviceSerial: serial,
		})
	}
	return serial, rel, nil
}

func hasPathTraversal(raw string) bool {
	if strings.ContainsRune(raw, '\x00') {
		return true
	}
	for seg := range strings.SplitSeq(filepath.ToSlash(raw), "/") {
		if seg == ".." {
			return true
		}
	}
	return false
}

// streamGuestFileToVFS streams r directly into targetDir under safeName (or a
// numbered variant if taken) using IfNoneMatch "*" so a guest can never
// overwrite an existing file or escape targetDir.
func streamGuestFileToVFS(
	ctx context.Context,
	fsys vfs.VFS,
	targetDir, safeName string,
	r io.Reader,
	lr *guestLimitedReader,
) (string, string, error) {
	if err := fsys.MkdirAll(ctx, targetDir); err != nil {
		return "", "", err
	}
	// Pick the first free filename before consuming stream bytes.
	startIdx := 0
	for i := 0; i <= maxCollisionRetries; i++ {
		candidate := numberedGuestName(safeName, i)
		candidatePath := path.Join(targetDir, candidate)
		_, err := fsys.Stat(ctx, candidatePath)
		if errors.Is(err, vfs.ErrNotFound) {
			startIdx = i
			break
		}
		if err != nil {
			return "", "", err
		}
		if i == maxCollisionRetries {
			return "", "", vfs.ErrConflict
		}
	}
	opts := vfs.WriteOptions{IfNoneMatch: "*"}
	for i := startIdx; i <= maxCollisionRetries; i++ {
		candidate := numberedGuestName(safeName, i)
		candidatePath := path.Join(targetDir, candidate)
		err := fsys.Write(ctx, candidatePath, r, opts)
		if err == nil {
			return candidatePath, candidate, nil
		}
		if errors.Is(err, vfs.ErrConflict) && lr.n == 0 {
			continue
		}
		return "", "", err
	}
	return "", "", vfs.ErrConflict
}

func numberedGuestName(name string, n int) string {
	if n <= 0 {
		return name
	}
	return storageutil.NumberedName(name, n)
}

type guestLimitedReader struct {
	r        io.Reader
	limit    int64
	n        int64
	exceeded bool
}

func (l *guestLimitedReader) Read(p []byte) (int, error) {
	remaining := l.limit - l.n
	if remaining <= 0 {
		var probe [1]byte
		n, err := l.r.Read(probe[:])
		if n > 0 {
			l.exceeded = true
			return 0, errGuestStreamLimit
		}
		if err != nil {
			return 0, err
		}
		return 0, nil
	}
	if int64(len(p)) > remaining+1 {
		p = p[:remaining+1]
	}
	n, err := l.r.Read(p)
	if int64(n) > remaining {
		l.n += remaining
		l.exceeded = true
		return 0, errGuestStreamLimit
	}
	l.n += int64(n)
	return n, err
}

// sanitizeGuestName cleans an optional guest display name: trims whitespace,
// collapses internal whitespace, removes control characters, and bounds length.
func sanitizeGuestName(raw string) string {
	var b strings.Builder
	prevSpace := false
	runes := 0
	for _, r := range strings.TrimSpace(raw) {
		if unicode.IsControl(r) {
			continue
		}
		if unicode.IsSpace(r) {
			if prevSpace {
				continue
			}
			r = ' '
			prevSpace = true
		} else {
			prevSpace = false
		}
		if runes >= MaxGuestNameRunes {
			break
		}
		b.WriteRune(r)
		runes++
	}
	return strings.TrimSpace(b.String())
}

// isAllowedMediaHeader validates the leading bytes of an uploaded file against
// known raster/RAW image or video container signatures so spoofed scripts,
// HTML, executables, or archives renamed to .jpg/.mp4 are rejected.
func isAllowedMediaHeader(ft storageutil.FileType, head []byte) bool {
	if len(head) == 0 {
		return false
	}
	trimmed := bytes.TrimLeftFunc(head, func(r rune) bool {
		return r == ' ' || r == '\t' || r == '\r' || r == '\n'
	})
	lowerPrefix := strings.ToLower(string(trimmed[:min(len(trimmed), 32)]))
	for _, bad := range []string{"<!doctype", "<html", "<script", "<svg", "<?xml", "#!", "%pdf-"} {
		if strings.HasPrefix(lowerPrefix, bad) {
			return false
		}
	}
	if bytes.HasPrefix(head, []byte{0x7f, 'E', 'L', 'F'}) ||
		bytes.HasPrefix(head, []byte{'M', 'Z'}) ||
		bytes.HasPrefix(head, []byte{'P', 'K', 0x03, 0x04}) {
		return false
	}

	if ft == storageutil.FileTypeImage {
		if strings.HasPrefix(http.DetectContentType(head), "image/") {
			return true
		}
		// TIFF & camera RAW variants (DNG, CR2, NEF, ARW, PEF, SRW, ORF, RW2, BigTIFF).
		if hasAnyPrefix(head,
			[]byte{'I', 'I', '*', 0x00},
			[]byte{'M', 'M', 0x00, '*'},
			[]byte{'I', 'I', 'R', 'O'},
			[]byte{'I', 'I', 'U', 0x00},
			[]byte{'I', 'I', '+', 0x00},
			[]byte{'M', 'M', 0x00, '+'},
			[]byte{0xFF, 0x0A},                                           // JPEG XL bare codestream
			[]byte{0x00, 0x00, 0x00, 0x0C, 'J', 'X', 'L', ' '},           // JPEG XL container
			[]byte{0x00, 0x00, 0x00, 0x0C, 'j', 'P', ' ', ' '},           // JPEG 2000
			[]byte("FUJIFILMCCD-RAW"),                                    // Fujifilm RAF
			[]byte{'I', 'I', 0x1A, 0x00, 0x00, 0x00, 'H', 'E', 'A', 'P'}, // Canon CRW
			[]byte("FOVb"),                                               // Sigma X3F
			[]byte("8BPS"),                                               // PSD
			[]byte{0x76, 0x2F, 0x31, 0x01},                               // OpenEXR
		) {
			return true
		}
		// ISO BMFF image containers (HEIC, HEIF, AVIF, CR3).
		if len(head) >= 8 && bytes.Equal(head[4:8], []byte("ftyp")) {
			return true
		}
		return false
	}

	if ft == storageutil.FileTypeVideo {
		// ISO BMFF / QuickTime (MP4, MOV, M4V, 3GP, 3G2).
		if len(head) >= 8 {
			box := head[4:8]
			if bytes.Equal(box, []byte("ftyp")) ||
				bytes.Equal(box, []byte("moov")) ||
				bytes.Equal(box, []byte("mdat")) ||
				bytes.Equal(box, []byte("free")) ||
				bytes.Equal(box, []byte("wide")) {
				return true
			}
		}
		// Matroska / WebM, Ogg, FLV, ASF/WMV, MPEG-PS.
		if hasAnyPrefix(head,
			[]byte{0x1A, 0x45, 0xDF, 0xA3},
			[]byte("OggS"),
			[]byte{'F', 'L', 'V', 0x01},
			[]byte{0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11},
			[]byte{0x00, 0x00, 0x01, 0xBA},
			[]byte{0x00, 0x00, 0x01, 0xB3},
		) {
			return true
		}
		// AVI (RIFF....AVI ).
		if len(head) >= 12 && bytes.Equal(head[0:4], []byte("RIFF")) && bytes.Equal(head[8:12], []byte("AVI ")) {
			return true
		}
		// MPEG-TS sync byte 0x47 (every 188 bytes when large enough).
		if head[0] == 0x47 && (len(head) < 189 || head[188] == 0x47) && !utf8.Valid(head) {
			return true
		}
		return false
	}

	return false
}

func hasAnyPrefix(b []byte, prefixes ...[]byte) bool {
	for _, p := range prefixes {
		if bytes.HasPrefix(b, p) {
			return true
		}
	}
	return false
}

func loadLinkContributors(ctx context.Context, q db.Querier, albumID, linkID int64) ([]GuestUploadContributorJSON, error) {
	rows, err := q.ListGuestUploadContributionsByAlbum(ctx, albumID)
	if err != nil {
		return nil, err
	}
	out := make([]GuestUploadContributorJSON, 0)
	for _, row := range rows {
		if row.LinkID != linkID {
			continue
		}
		out = append(out, GuestUploadContributorJSON{
			Name:           row.GuestName,
			PhotoCount:     row.PhotoCount,
			TotalBytes:     row.TotalBytes,
			LastUploadedAt: sqlutil.FormatTime(row.LastUploadedAt),
		})
	}
	return out, nil
}

func guestUploadLinkFromRow(
	now time.Time,
	id, albumID int64,
	token, deviceSerial, relPath string,
	expiresAt sql.NullTime,
	createdAt time.Time,
	lastAccessedAt sql.NullTime,
	maxUploads, maxBytes, uploadedCount, uploadedBytes int64,
	contributors []GuestUploadContributorJSON,
) GuestUploadLinkJSON {
	var expPtr *time.Time
	if expiresAt.Valid {
		t := expiresAt.Time.UTC()
		expPtr = &t
	}
	var lastPtr *time.Time
	if lastAccessedAt.Valid {
		t := lastAccessedAt.Time.UTC()
		lastPtr = &t
	}
	if contributors == nil {
		contributors = []GuestUploadContributorJSON{}
	}
	return GuestUploadLinkJSON{
		ID:             id,
		AlbumID:        albumID,
		Path:           GuestUploadPublicPrefix + token,
		DeviceSerial:   deviceSerial,
		RelPath:        relPath,
		ExpiresAt:      expPtr,
		Expired:        shares.IsExpiredAt(now, expiresAt),
		CreatedAt:      createdAt.UTC(),
		LastAccessedAt: lastPtr,
		MaxUploads:     maxUploads,
		MaxBytes:       maxBytes,
		UploadedCount:  uploadedCount,
		UploadedBytes:  uploadedBytes,
		Contributors:   contributors,
	}
}
