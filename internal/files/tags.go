package files

import (
	"cmp"
	"context"
	"errors"
	"net/http"
	"slices"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// File-worded HTTP errors for the /files/tags routes. Validation and limit
// errors whose text does not mention photos are reused from internal/photos.
var (
	// ErrFileTagNotFound reports a tag that is not the caller's, or does not
	// exist, or a file or folder the caller cannot read.
	ErrFileTagNotFound error = serverutil.NewHttpError(http.StatusNotFound, "that tag or file was not found")
	// ErrFileTagTooManyItems reports an apply request naming more than
	// photos.MaxPhotosPerApply files or folders.
	ErrFileTagTooManyItems error = serverutil.NewHttpError(http.StatusBadRequest, "you can tag at most 1,000 files at once")

	errTagBadRequest  = errors.New("the request is not valid")
	errTagBodyTooBig  = errors.New("the request body is too large")
	errTagIDRequired  = errors.New("at least one tag is required")
	errRelPathMissing = errors.New("relPath is required")
)

// maxTagBodyBytes bounds a /files/tags request body.
const maxTagBodyBytes = 2 << 20

// TaggedFile names one file or folder by the device it is on and its path on
// that device.
type TaggedFile struct {
	DeviceSerial string
	RelPath      string
}

// FileTagCount is one of the caller's tags with how many readable files and
// folders carry it.
type FileTagCount struct {
	Tag   db.PhotoTag
	Count int64
}

// ListFileTagsParams lists the caller's tags and counts of tagged items they
// can see in Files.
type ListFileTagsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags listed.
	UserID int64
	// Access leaves out of each count items the caller cannot read.
	Access accessutil.Access
	// Visibility leaves out locked private photos while locked.
	Visibility visibilityutil.View
}

// ListFileTagsResult carries the caller's tags, ordered by name ignoring case.
type ListFileTagsResult struct {
	Tags []FileTagCount
}

// ListFileTags lists the account's own tags, each with how many readable files
// and folders carry it. Another account's tags never appear, for an admin too.
func ListFileTags(params ListFileTagsParams) (ListFileTagsResult, error) {
	if err := checkTagDatabase(params.Database); err != nil {
		return ListFileTagsResult{}, err
	}
	tags, err := params.Database.Queries.ListPhotoTags(params.Ctx, params.UserID)
	if err != nil {
		return ListFileTagsResult{}, err
	}
	items, err := params.Database.Queries.ListPhotoTagItems(params.Ctx, params.UserID)
	if err != nil {
		return ListFileTagsResult{}, err
	}
	seen := make(map[TaggedFile]bool)
	counts := make(map[int64]int64, len(tags))
	for _, item := range items {
		key := canonicalFile(TaggedFile{DeviceSerial: item.DeviceSerial, RelPath: item.RelPath})
		ok, cached := seen[key]
		if !cached {
			ok = canReadTaggedFile(params.Access, params.Visibility, key)
			seen[key] = ok
		}
		if ok {
			counts[item.TagID]++
		}
	}
	out := make([]FileTagCount, 0, len(tags))
	for _, tag := range tags {
		out = append(out, FileTagCount{Tag: tag, Count: counts[tag.ID]})
	}
	return ListFileTagsResult{Tags: out}, nil
}

// TagsOnFileParams lists the caller's own tags on one file or folder.
type TagsOnFileParams struct {
	Ctx        context.Context
	Database   *db.DatabaseSqlc
	UserID     int64
	Access     accessutil.Access
	Visibility visibilityutil.View
	File       TaggedFile
}

// TagsOnFileResult carries the caller's tags on one file or folder.
type TagsOnFileResult struct {
	Tags []db.PhotoTag
}

// TagsOnFile lists only the caller's own tags on a file or folder they can
// read. Another account's tags on the same shared item are never returned.
func TagsOnFile(params TagsOnFileParams) (TagsOnFileResult, error) {
	if err := checkTagDatabase(params.Database); err != nil {
		return TagsOnFileResult{}, err
	}
	file := canonicalFile(params.File)
	if !canReadTaggedFile(params.Access, params.Visibility, file) {
		return TagsOnFileResult{}, ErrFileTagNotFound
	}
	rows, err := params.Database.Queries.ListUserTagsOnItem(params.Ctx, db.ListUserTagsOnItemParams{
		UserID:       params.UserID,
		DeviceSerial: file.DeviceSerial,
		RelPath:      file.RelPath,
	})
	if err != nil {
		return TagsOnFileResult{}, err
	}
	return TagsOnFileResult{Tags: rows}, nil
}

// ApplyFileTagsParams adds and removes the caller's tags on a set of files or
// folders.
type ApplyFileTagsParams struct {
	Ctx        context.Context
	Database   *db.DatabaseSqlc
	UserID     int64
	Access     accessutil.Access
	Visibility visibilityutil.View
	Files      []TaggedFile
	Add        []string
	Remove     []int64
}

// ApplyFileTags adds and removes tags on files or folders in one transaction,
// reusing the shared tag store behind photos and files.
func ApplyFileTags(params ApplyFileTagsParams) (photos.ApplyTagsResult, error) {
	items := make([]photos.TaggedPhoto, 0, len(params.Files))
	for _, f := range params.Files {
		items = append(items, photos.TaggedPhoto(f))
	}
	res, err := photos.ApplyTags(photos.ApplyTagsParams{
		Ctx:        params.Ctx,
		Database:   params.Database,
		UserID:     params.UserID,
		Access:     params.Access,
		Visibility: params.Visibility,
		Photos:     items,
		Add:        params.Add,
		Remove:     params.Remove,
	})
	return res, mapFileTagErr(err)
}

// ListByTagParams lists every readable file and folder carrying all of TagIDs.
type ListByTagParams struct {
	Ctx        context.Context
	Database   *db.DatabaseSqlc
	Registry   vfs.Registry
	UserID     int64
	Access     accessutil.Access
	Visibility visibilityutil.View
	TagIDs     []int64
	Serials    []string
	Index      *indexutil.FileIndex
}

// ListByTagResult carries the files and folders matching every requested tag.
type ListByTagResult struct {
	Files []FileNode
}

// ListByTag returns every readable file and folder carrying every tag in
// TagIDs (AND). Another account's tag id returns ErrFileTagNotFound. Entries
// whose file is missing on disk or whose device is unplugged are skipped.
func ListByTag(params ListByTagParams) (ListByTagResult, error) {
	if err := checkTagDatabase(params.Database); err != nil {
		return ListByTagResult{}, err
	}
	if len(params.TagIDs) == 0 {
		return ListByTagResult{Files: []FileNode{}}, nil
	}
	matched, err := photos.FilterKeys(photos.FilterKeysParams{
		Ctx:      params.Ctx,
		Database: params.Database,
		UserID:   params.UserID,
		TagIDs:   params.TagIDs,
	})
	if err != nil {
		return ListByTagResult{}, mapFileTagErr(err)
	}
	nodes := make([]FileNode, 0, len(matched.Keys))
	for raw := range matched.Keys {
		item := canonicalFile(TaggedFile(raw))
		if len(params.Serials) > 0 && !slices.Contains(params.Serials, item.DeviceSerial) {
			continue
		}
		if !canReadTaggedFile(params.Access, params.Visibility, item) {
			continue
		}
		fsys, err := FilesVFS(params.Registry, item.DeviceSerial)
		if err != nil {
			if errors.Is(err, storageutil.ErrDeviceNotFound) || errors.Is(err, ErrNoFilesNamespace) {
				continue
			}
			return ListByTagResult{}, err
		}
		fi, err := fsys.Stat(params.Ctx, item.RelPath)
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				continue
			}
			return ListByTagResult{}, err
		}
		node := vfsFileNode(fi)
		if node.IsDir && params.Index != nil {
			node.Size, _ = params.Index.FolderSize(node.DeviceSerial, node.DirPath)
		}
		nodes = append(nodes, node)
	}
	slices.SortFunc(nodes, func(a, b FileNode) int {
		if a.IsDir != b.IsDir {
			if a.IsDir {
				return -1
			}
			return 1
		}
		if c := cmp.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name)); c != 0 {
			return c
		}
		if c := cmp.Compare(a.DirPath, b.DirPath); c != 0 {
			return c
		}
		return cmp.Compare(a.DeviceSerial, b.DeviceSerial)
	})
	return ListByTagResult{Files: nodes}, nil
}

func checkTagDatabase(database *db.DatabaseSqlc) error {
	if database == nil || database.Db == nil || database.Queries == nil {
		return accessutil.ErrNoDatabase
	}
	return nil
}

func canonicalFile(file TaggedFile) TaggedFile {
	return TaggedFile{DeviceSerial: file.DeviceSerial, RelPath: accessutil.Canonical(file.RelPath)}
}

func validTaggedFilePath(relPath string) bool {
	relPath = accessutil.Canonical(relPath)
	return relPath != "" && !slices.ContainsFunc(strings.Split(relPath, "/"), storageutil.IsInternalName)
}

func canReadTaggedFile(access accessutil.Access, visibility visibilityutil.View, file TaggedFile) bool {
	return validTaggedFilePath(file.RelPath) &&
		access.Check(file.DeviceSerial, file.RelPath, accessutil.Read).Readable &&
		visibility.Servable(file.DeviceSerial, file.RelPath)
}

func mapFileTagErr(err error) error {
	switch {
	case errors.Is(err, photos.ErrTagNotFound):
		return ErrFileTagNotFound
	case errors.Is(err, photos.ErrTagTooManyPhotos):
		return ErrFileTagTooManyItems
	default:
		return err
	}
}

// TagsDeps holds the dependencies required by the /files/tags router.
type TagsDeps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
}

// NewTagsRouter returns the file tag routes under /api/v1/files/tags.
func NewTagsRouter(deps TagsDeps) serverutil.Router {
	return &tagsRouter{deps: deps}
}

type tagsRouter struct {
	deps TagsDeps
}

func (r *tagsRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/files/tags", r.listTags),
		serverutil.ApiRoute("POST", "/files/tags", r.createTag),
		serverutil.ApiRoute("PATCH", "/files/tags/:id", r.renameTag),
		serverutil.ApiRoute("DELETE", "/files/tags/:id", r.deleteTag),
		serverutil.ApiRoute("POST", "/files/tags/apply", r.applyTags),
		serverutil.ApiRoute("GET", "/files/tags/item", r.listItemTags),
	}, tagsRouteOps)
}

type fileTagNameRequest struct {
	Name string `json:"name"`
}

type fileTagJSON struct {
	ID        int64  `json:"id"`
	Name      string `json:"name"`
	CreatedAt string `json:"createdAt"`
}

type fileTagCountJSON struct {
	ID        int64  `json:"id"`
	Name      string `json:"name"`
	Count     int64  `json:"count"`
	CreatedAt string `json:"createdAt"`
}

type fileRefJSON struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

type applyFileTagsRequest struct {
	Files  []fileRefJSON `json:"files"`
	Add    []string      `json:"add"`
	Remove []int64       `json:"remove"`
}

type applyFileTagsResponse struct {
	Tagged  int           `json:"tagged"`
	Skipped int           `json:"skipped"`
	Tags    []fileTagJSON `json:"tags"`
}

var tagsRouteOps = map[string]serverutil.OperationSpec{
	"GET /files/tags": {
		Summary:     "List the caller's file tags",
		Description: "Returns the caller's own tags, ordered by name ignoring case, each with how many readable files and folders carry it. Another account's tags never appear, for an admin too.",
		Tags:        []string{"file-tags"},
		Response:    []fileTagCountJSON{},
		Errors:      []int{401, 500},
	},
	"POST /files/tags": {
		Summary:         "Create a file tag",
		Description:     "Creates one of the caller's tags. The name is trimmed and must be 1 to 64 characters with no control characters. A name the caller already has, ignoring case, is a 409, as is a caller already at 1,000 tags. Publishes photo_tags_changed to the caller's sessions.",
		Tags:            []string{"file-tags"},
		Request:         fileTagNameRequest{},
		RequestRequired: true,
		RequestDesc:     "Tag name",
		ResponseStatus:  201,
		Response:        fileTagJSON{},
		Errors:          []int{400, 401, 409, 413, 500},
	},
	"POST /files/tags/apply": {
		Summary:         "Add and remove tags on files or folders",
		Description:     "Adds the caller's tags named in add and removes the caller's tags whose ids are in remove, on every file or folder in files (at most 1,000), in one transaction: either every change lands or none does. A name in add the caller does not have yet becomes a new tag. Removals apply before additions. A file or folder the caller cannot read, or a photo in their locked private collection, is skipped and counted. An id in remove that is not the caller's is a 404 and changes nothing. The files on disk are never modified. Publishes photo_tags_changed to the caller's sessions.",
		Tags:            []string{"file-tags"},
		Request:         applyFileTagsRequest{},
		RequestRequired: true,
		RequestDesc:     "Files and the tags to add and remove",
		Response:        applyFileTagsResponse{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
	"GET /files/tags/item": {
		Summary:     "List the caller's tags on one file or folder",
		Description: "Returns only the caller's own tags on a file or folder the caller can read, ordered by name ignoring case. Another account's tags on the same item never appear, for an admin too. An unreadable item is a 404.",
		Tags:        []string{"file-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial; empty for the internal drive"},
			{Name: "relPath", In: "query", Required: true, Description: "File or folder path on the device"},
		},
		Response: []fileTagJSON{},
		Errors:   []int{400, 401, 404, 500},
	},
	"DELETE /files/tags/{id}": {
		Summary:     "Delete a file tag",
		Description: "Deletes one of the caller's tags and takes it off every file and folder; the files themselves are untouched. Another account's id, or one that names nothing, is a 404, for an admin too, and deletes nothing. Publishes photo_tags_changed to the caller's sessions.",
		Tags:        []string{"file-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Tag id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 500},
	},
	"PATCH /files/tags/{id}": {
		Summary:     "Rename a file tag",
		Description: "Renames one of the caller's tags in place; every file and folder carrying it keeps it. Changing only the case of the name is allowed. Renaming onto another of the caller's tags is a 409, never a merge. Another account's id, or one that names nothing, is a 404, for an admin too. Publishes photo_tags_changed to the caller's sessions.",
		Tags:        []string{"file-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Tag id"},
		},
		Request:         fileTagNameRequest{},
		RequestRequired: true,
		RequestDesc:     "New name",
		Response:        fileTagJSON{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
}

func parseTagIDParam(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(ErrFileTagNotFound)
	}
	return id, nil
}

func bindTagBody(c *gin.Context, out any) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxTagBodyBytes)
	err := c.ShouldBindJSON(out)
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errTagBodyTooBig)
	}
	if err != nil {
		return serverutil.BadRequest(errTagBadRequest)
	}
	return nil
}

func (r *tagsRouter) publish(userID int64) {
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{
			Kind: eventbus.EventPhotoTagsChanged,
			Data: eventbus.PhotoTagsChanged{UserID: userID},
		})
	}
}

func toFileTagJSON(tag db.PhotoTag) fileTagJSON {
	return fileTagJSON{ID: tag.ID, Name: tag.Name, CreatedAt: sqlutil.FormatTime(tag.CreatedAt)}
}

func (r *tagsRouter) listTags(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	access, view, failed := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if failed != nil {
		return failed
	}
	result, err := ListFileTags(ListFileTagsParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	tags := make([]fileTagCountJSON, 0, len(result.Tags))
	for _, tag := range result.Tags {
		tags = append(tags, fileTagCountJSON{
			ID:        tag.Tag.ID,
			Name:      tag.Tag.Name,
			Count:     tag.Count,
			CreatedAt: sqlutil.FormatTime(tag.Tag.CreatedAt),
		})
	}
	return serverutil.Ok().WithData(tags)
}

func (r *tagsRouter) createTag(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	var req fileTagNameRequest
	if failed := bindTagBody(c, &req); failed != nil {
		return failed
	}
	result, err := photos.CreateTag(photos.CreateTagParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		Name:     req.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(mapFileTagErr(err))
	}
	r.publish(principal.UserID)
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(toFileTagJSON(result))
}

func (r *tagsRouter) renameTag(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	id, failed := parseTagIDParam(c)
	if failed != nil {
		return failed
	}
	var req fileTagNameRequest
	if failed := bindTagBody(c, &req); failed != nil {
		return failed
	}
	result, err := photos.RenameTag(photos.RenameTagParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		ID:       id,
		Name:     req.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(mapFileTagErr(err))
	}
	r.publish(principal.UserID)
	return serverutil.Ok().WithData(toFileTagJSON(result))
}

func (r *tagsRouter) deleteTag(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	id, failed := parseTagIDParam(c)
	if failed != nil {
		return failed
	}
	if err := photos.DeleteTag(photos.DeleteTagParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		ID:       id,
	}); err != nil {
		return serverutil.ErrorResponse(mapFileTagErr(err))
	}
	r.publish(principal.UserID)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *tagsRouter) applyTags(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	var req applyFileTagsRequest
	if failed := bindTagBody(c, &req); failed != nil {
		return failed
	}
	access, view, failed := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if failed != nil {
		return failed
	}
	files := make([]TaggedFile, 0, len(req.Files))
	for _, f := range req.Files {
		files = append(files, TaggedFile(f))
	}
	result, err := ApplyFileTags(ApplyFileTagsParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
		Files:      files,
		Add:        req.Add,
		Remove:     req.Remove,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publish(principal.UserID)
	response := applyFileTagsResponse{
		Tagged:  result.Updated,
		Skipped: result.Skipped,
		Tags:    make([]fileTagJSON, 0, len(result.Added)),
	}
	for _, tag := range result.Added {
		response.Tags = append(response.Tags, toFileTagJSON(tag))
	}
	return serverutil.Ok().WithData(response)
}

func (r *tagsRouter) listItemTags(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(errRelPathMissing)
	}
	access, view, failed := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if failed != nil {
		return failed
	}
	result, err := TagsOnFile(TagsOnFileParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
		File:       TaggedFile{DeviceSerial: c.Query("serial"), RelPath: relPath},
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	tags := make([]fileTagJSON, 0, len(result.Tags))
	for _, tag := range result.Tags {
		tags = append(tags, toFileTagJSON(tag))
	}
	return serverutil.Ok().WithData(tags)
}
