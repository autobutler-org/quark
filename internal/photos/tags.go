package photos

import (
	"context"
	"database/sql"
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

func (r *tagsRouter) applyTags(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	var req applyTagsRequest
	if failed := bindBody(c, &req); failed != nil {
		return failed
	}
	access, view, failed := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if failed != nil {
		return failed
	}
	photos := make([]TaggedPhoto, 0, len(req.Photos))
	for _, photo := range req.Photos {
		photos = append(photos, TaggedPhoto(photo))
	}
	result, err := ApplyTags(ApplyTagsParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
		Photos:     photos,
		Add:        req.Add,
		Remove:     req.Remove,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publish(principal.UserID)
	response := applyTagsResponse{Tagged: result.Updated, Skipped: result.Skipped, Tags: make([]tagJSON, 0, len(result.Added))}
	for _, tag := range result.Added {
		response.Tags = append(response.Tags, toTagJSON(tag))
	}
	return serverutil.Ok().WithData(response)
}

func (r *tagsRouter) createTag(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	var req tagNameRequest
	if failed := bindBody(c, &req); failed != nil {
		return failed
	}
	result, err := CreateTag(CreateTagParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		Name:     req.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publish(principal.UserID)
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(toTagJSON(result))
}

func (r *tagsRouter) deleteTag(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	id, failed := tagID(c)
	if failed != nil {
		return failed
	}
	if err := DeleteTag(DeleteTagParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		ID:       id,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publish(principal.UserID)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

// errBadRequest is the 400 a malformed body gets.
var errBadRequest = errors.New("the request is not valid")

// errBodyTooLarge is the 413 a body over its limit gets.

// maxBodyBytes bounds a request body. An apply names up to
// phototagutil.MaxPhotosPerApply photos, each a serial and a path.
const maxBodyBytes = 2 << 20

// tagID reads the :id path parameter. One that isn't a positive integer
// names no tag.
func tagID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(ErrTagNotFound)
	}
	return id, nil
}

// bindBody decodes a JSON body of at most maxBodyBytes into out. A body over
// the limit is a 413; any other malformed body is a 400.
func bindBody(c *gin.Context, out any) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxBodyBytes)
	err := c.ShouldBindJSON(out)
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errBodyTooLarge)
	}
	if err != nil {
		return serverutil.BadRequest(errBadRequest)
	}
	return nil
}

// publish tells the account's sessions its tags changed.
func (r *tagsRouter) publish(userID int64) {
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventPhotoTagsChanged, Data: eventbus.PhotoTagsChanged{UserID: userID}})
	}
}

// toTagJSON is the wire form of one of the caller's tags.
func toTagJSON(tag db.PhotoTag) tagJSON {
	return tagJSON{ID: tag.ID, Name: tag.Name, CreatedAt: sqlutil.FormatTime(tag.CreatedAt)}
}

func (r *tagsRouter) listPhotoTags(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}
	access, view, failed := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if failed != nil {
		return failed
	}
	result, err := TagsOnPhoto(TagsOnPhotoParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
		Photo:      TaggedPhoto{DeviceSerial: c.Query("serial"), RelPath: relPath},
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	tags := make([]photoTagJSON, 0, len(result.Tags))
	for _, tag := range result.Tags {
		tags = append(tags, photoTagJSON{ID: tag.ID, Name: tag.Name, Owner: tag.Username, Mine: tag.Owned})
	}
	return serverutil.Ok().WithData(tags)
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
	result, err := ListTags(ListTagsParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	tags := make([]tagCountJSON, 0, len(result.Tags))
	for _, tag := range result.Tags {
		tags = append(tags, tagCountJSON{
			ID:        tag.Tag.ID,
			Name:      tag.Tag.Name,
			Count:     tag.Count,
			CreatedAt: sqlutil.FormatTime(tag.Tag.CreatedAt),
		})
	}
	return serverutil.Ok().WithData(tags)
}

var tagsRouteOps = map[string]serverutil.OperationSpec{
	"GET /photos/tags": {
		Summary:     "List the caller's photo tags",
		Description: "Returns the caller's own tags, ordered by name ignoring case, each with how many photos carry it. A count leaves out photos the caller cannot read and photos in the caller's archive or private collection. Another account's tags never appear, for an admin too.",
		Tags:        []string{"photo-tags"},
		Response:    []tagCountJSON{},
		Errors:      []int{401, 500},
	},
	"POST /photos/tags": {
		Summary:         "Create a photo tag",
		Description:     "Creates one of the caller's tags. The name is trimmed and must be 1 to 64 characters with no control characters. A name the caller already has, ignoring case, is a 409, as is a caller already at 1,000 tags. Publishes photo_tags_changed to the caller's sessions.",
		Tags:            []string{"photo-tags"},
		Request:         tagNameRequest{},
		RequestRequired: true,
		RequestDesc:     "Tag name",
		ResponseStatus:  201,
		Response:        tagJSON{},
		Errors:          []int{400, 401, 409, 413, 500},
	},
	"POST /photos/tags/apply": {
		Summary:         "Add and remove photo tags on photos",
		Description:     "Adds the caller's tags named in add and removes the caller's tags whose ids are in remove, on every photo in photos (at most 1,000), in one transaction: either every change lands or none does. A name in add the caller does not have yet becomes a new tag. Removals apply before additions. A photo the caller cannot read, or one in their locked private collection, is skipped and counted. An id in remove that is not the caller's is a 404 and changes nothing. The photo files are never modified. Publishes photo_tags_changed to the caller's sessions.",
		Tags:            []string{"photo-tags"},
		Request:         applyTagsRequest{},
		RequestRequired: true,
		RequestDesc:     "Photos and the tags to add and remove",
		Response:        applyTagsResponse{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
	"GET /photos/tags/photo": {
		Summary:     "List every account's tags on one photo",
		Description: "Returns every account's tags on a photo the caller can read, ordered by name ignoring case, each with its owner's username and whether the caller owns it. Only the owner may rename, remove or apply a tag; the others are read-only here. A photo the caller cannot read, or one in their locked private collection, is a 404, the same as one that does not exist.",
		Tags:        []string{"photo-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial; empty for the internal drive"},
			{Name: "relPath", In: "query", Required: true, Description: "Photo path on the device"},
		},
		Response: []photoTagJSON{},
		Errors:   []int{400, 401, 404, 500},
	},
	"DELETE /photos/tags/{id}": {
		Summary:     "Delete a photo tag",
		Description: "Deletes one of the caller's tags and takes it off every photo; the photos themselves are untouched. Another account's id, or one that names nothing, is a 404, for an admin too, and deletes nothing. Publishes photo_tags_changed to the caller's sessions.",
		Tags:        []string{"photo-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Tag id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 500},
	},
	"PATCH /photos/tags/{id}": {
		Summary:     "Rename a photo tag",
		Description: "Renames one of the caller's tags in place; the photos carrying it keep it. Changing only the case of the name is allowed. Renaming onto another of the caller's tags is a 409, never a merge. Another account's id, or one that names nothing, is a 404, for an admin too. Publishes photo_tags_changed to the caller's sessions.",
		Tags:        []string{"photo-tags"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Tag id"},
		},
		Request:         tagNameRequest{},
		RequestRequired: true,
		RequestDesc:     "New name",
		Response:        tagJSON{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
}

func (r *tagsRouter) renameTag(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	id, failed := tagID(c)
	if failed != nil {
		return failed
	}
	var req tagNameRequest
	if failed := bindBody(c, &req); failed != nil {
		return failed
	}
	result, err := RenameTag(RenameTagParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		ID:       id,
		Name:     req.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publish(principal.UserID)
	return serverutil.Ok().WithData(toTagJSON(result))
}

// TagsDeps holds the dependencies required by the photo tags tagsRouter.
type TagsDeps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	PhotoUnlocks *visibilityutil.UnlockStore
	Storage      *storageutil.StorageService
}

// NewTagsRouter returns the photo tag routes.
func NewTagsRouter(deps TagsDeps) serverutil.Router {
	return &tagsRouter{deps: deps}
}

type tagsRouter struct {
	deps TagsDeps
}

func (r *tagsRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/photos/tags", r.listTags),
		serverutil.ApiRoute("POST", "/photos/tags", r.createTag),
		serverutil.ApiRoute("PATCH", "/photos/tags/:id", r.renameTag),
		serverutil.ApiRoute("DELETE", "/photos/tags/:id", r.deleteTag),
		serverutil.ApiRoute("POST", "/photos/tags/apply", r.applyTags),
		serverutil.ApiRoute("GET", "/photos/tags/photo", r.listPhotoTags),
	}, tagsRouteOps)
}

// tagNameRequest is the body of a create or a rename.
type tagNameRequest struct {
	Name string `json:"name"`
}

// tagJSON is one of the caller's tags.
type tagJSON struct {
	ID        int64  `json:"id"`
	Name      string `json:"name"`
	CreatedAt string `json:"createdAt"`
}

// tagCountJSON is one of the caller's tags with how many photos the caller
// can read carry it.
type tagCountJSON struct {
	ID        int64  `json:"id"`
	Name      string `json:"name"`
	Count     int64  `json:"count"`
	CreatedAt string `json:"createdAt"`
}

// photoRefJSON names one photo by its device and its path on that device.
type photoRefJSON struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

// applyTagsRequest adds tags by name and removes them by id on a set of
// photos.
type applyTagsRequest struct {
	Photos []photoRefJSON `json:"photos"`
	// Add names the tags to put on every photo; a new name creates the tag.
	Add []string `json:"add"`
	// Remove holds the ids of the caller's tags to take off every photo.
	Remove []int64 `json:"remove"`
}

// applyTagsResponse says what an apply did.
type applyTagsResponse struct {
	// Tagged is how many photos were changed.
	Tagged int `json:"tagged"`
	// Skipped is how many photos were left alone because the caller cannot
	// read them.
	Skipped int `json:"skipped"`
	// Tags are the tags add named, created ones included, so the caller
	// learns their ids.
	Tags []tagJSON `json:"tags"`
}

// photoTagJSON is one tag on a photo, from any account.
type photoTagJSON struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
	// Owner is the username of the account that owns the tag.
	Owner string `json:"owner"`
	// Mine reports whether the caller owns the tag, and so may change it.
	Mine bool `json:"mine"`
}

// inTx is db.InTx, replaceable in tests to exercise a concurrent conflict
// between ListPhotoTags and CreatePhotoTag on SQLite.
var inTx = db.InTx

// checkDatabase rejects a missing or uninitialized database before any query
// or transaction touches it.
func checkDatabase(database *db.DatabaseSqlc) error {
	if database == nil || database.Db == nil || database.Queries == nil {
		return accessutil.ErrNoDatabase
	}
	return nil
}

// normalizeName applies the name rules: trimmed, 1 to MaxNameLength
// characters, no control characters. It returns the name as it is shown and
// its key, the lowercased name the account's tags are unique on.
func normalizeName(raw string) (name, key string, err error) {
	name = strings.TrimSpace(raw)
	if name == "" || !utf8.ValidString(name) || utf8.RuneCountInString(name) > MaxNameLength ||
		strings.IndexFunc(name, unicode.IsControl) >= 0 {
		return "", "", ErrTagInvalidName
	}
	return name, strings.ToLower(name), nil
}

// normalizeNames applies normalizeName to each name and drops the ones whose
// key repeats an earlier one, keeping the first spelling.
func normalizeNames(raw []string) ([]string, error) {
	names := make([]string, 0, len(raw))
	seen := make(map[string]bool, len(raw))
	for _, r := range raw {
		name, key, err := normalizeName(r)
		if err != nil {
			return nil, err
		}
		if !seen[key] {
			seen[key] = true
			names = append(names, name)
		}
	}
	return names, nil
}

// tagErr turns a missing row into ErrTagNotFound and a taken name key into
// ErrNameConflict, and passes any other error through.
func tagErr(err error) error {
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return ErrTagNotFound
	case sqlutil.IsUniqueConstraintErr(err):
		return ErrNameConflict
	}
	return err
}

// createTag inserts one tag. The caller has checked the account's limit.
func createTag(ctx context.Context, q db.Querier, userID int64, name, key string) (db.PhotoTag, error) {
	tag, err := q.CreatePhotoTag(ctx, db.CreatePhotoTagParams{UserID: userID, Name: name, NameKey: key})
	return tag, tagErr(err)
}

// ownedTagIDs checks that every id is one of the account's tags and returns
// them without repeats. One that is not is ErrTagNotFound.
func ownedTagIDs(ctx context.Context, q db.Querier, userID int64, ids []int64) ([]int64, error) {
	owned := make([]int64, 0, len(ids))
	seen := make(map[int64]bool, len(ids))
	for _, id := range ids {
		if seen[id] {
			continue
		}
		seen[id] = true
		if _, err := q.GetPhotoTag(ctx, db.GetPhotoTagParams{ID: id, UserID: userID}); err != nil {
			return nil, tagErr(err)
		}
		owned = append(owned, id)
	}
	return owned, nil
}

// resolveTags finds the account's tag for each name, creating the ones it
// does not have yet as long as the account stays within MaxTagsPerAccount.
// It returns every tag in the order named, and the ones it created.
func resolveTags(ctx context.Context, q db.Querier, userID int64, names []string) (tags, created []db.PhotoTag, err error) {
	if len(names) == 0 {
		return nil, nil, nil
	}
	existing, err := q.ListPhotoTags(ctx, userID)
	if err != nil {
		return nil, nil, err
	}
	byKey := make(map[string]db.PhotoTag, len(existing))
	for _, tag := range existing {
		byKey[tag.NameKey] = tag
	}
	for _, name := range names {
		key := strings.ToLower(name)
		tag, ok := byKey[key]
		if !ok {
			if len(existing)+len(created) >= MaxTagsPerAccount {
				return nil, nil, ErrTooManyTags
			}
			if tag, err = createTag(ctx, q, userID, name, key); err != nil {
				return nil, nil, err
			}
			created = append(created, tag)
		}
		tags = append(tags, tag)
	}
	return tags, created, nil
}

// canonicalPhoto spells a photo's path the way the access table keys it, so
// "/a.jpg" and "a.jpg" are one photo.
func canonicalPhoto(photo TaggedPhoto) TaggedPhoto {
	return TaggedPhoto{DeviceSerial: photo.DeviceSerial, RelPath: accessutil.Canonical(photo.RelPath)}
}

// uniquePhotos canonicalizes each photo and drops repeats, keeping the order.
func uniquePhotos(photos []TaggedPhoto) []TaggedPhoto {
	out := make([]TaggedPhoto, 0, len(photos))
	seen := make(map[TaggedPhoto]bool, len(photos))
	for _, photo := range photos {
		photo = canonicalPhoto(photo)
		if !seen[photo] {
			seen[photo] = true
			out = append(out, photo)
		}
	}
	return out
}

// validPhotoPath reports whether a canonical path names a user file rather
// than the device root or Quark's own bookkeeping (trash, versions, originals,
// or in-flight writes).
func validPhotoPath(relPath string) bool {
	relPath = accessutil.Canonical(relPath)
	return relPath != "" && !slices.ContainsFunc(strings.Split(relPath, "/"), storageutil.IsInternalName)
}

// canReadPhoto reports whether the caller may read or tag photo on this
// request: a valid user path, readable under access, and not locked in the
// caller's private collection.
func canReadPhoto(access accessutil.Access, visibility visibilityutil.View, photo TaggedPhoto) bool {
	return validPhotoPath(photo.RelPath) &&
		access.Check(photo.DeviceSerial, photo.RelPath, accessutil.Read).Readable &&
		visibility.Servable(photo.DeviceSerial, photo.RelPath)
}

// isPhotoOrVideoPath reports whether relPath is a photo or video that the
// Photos library lists, so non-media files tagged from Files do not inflate
// Photos tag counts.
func isPhotoOrVideoPath(relPath string) bool {
	ft := storageutil.DetermineFileTypeFromPath(relPath)
	return ft == storageutil.FileTypeImage || ft == storageutil.FileTypeVideo
}

// readableCache answers whether a tagged item counts in the caller's library,
// checking each photo once however many tags it carries.
func readableCache(access accessutil.Access, visibility visibilityutil.View) func(TaggedPhoto) bool {
	known := make(map[TaggedPhoto]bool)
	return func(photo TaggedPhoto) bool {
		photo = canonicalPhoto(photo)
		readable, ok := known[photo]
		if !ok {
			readable = validPhotoPath(photo.RelPath) &&
				isPhotoOrVideoPath(photo.RelPath) &&
				access.Check(photo.DeviceSerial, photo.RelPath, accessutil.Read).Readable &&
				visibility.InLibrary(photo.DeviceSerial, photo.RelPath)
			known[photo] = readable
		}
		return readable
	}
}

// canonicalSet respells every photo in keys the way the access table keys it,
// so a listing's path matches however the tag was stored.
func canonicalSet(keys map[TaggedPhoto]struct{}) map[TaggedPhoto]struct{} {
	out := make(map[TaggedPhoto]struct{}, len(keys))
	for photo := range keys {
		out[canonicalPhoto(photo)] = struct{}{}
	}
	return out
}

// Limits on what one account and one request may hold.
const (
	// MaxNameLength is the longest tag name, in characters, after trimming.
	MaxNameLength = 64
	// MaxTagsPerAccount is how many tags one account may have.
	MaxTagsPerAccount = 1000
	// MaxPhotosPerApply is how many photos one ApplyTags call may name.
	MaxPhotosPerApply = 1000
)

// Sentinel errors the caller maps onto a status code. Their text is the copy a
// client shows, so it must not be rewrapped in a way that changes it.
var (
	// ErrTagNotFound reports a tag that is not the caller's, or does not exist,
	// or a photo the caller cannot read. The two cases are not told apart.
	ErrTagNotFound error = serverutil.NewHttpError(http.StatusNotFound, "that tag or photo was not found")
	// ErrNameConflict reports that the account already has a tag with the
	// same name ignoring case.
	ErrNameConflict error = serverutil.NewHttpError(http.StatusConflict, "you already have a tag with that name")
	// ErrTagInvalidName reports a name that is empty after trimming, longer
	// than MaxNameLength characters, or holds a control character.
	ErrTagInvalidName error = serverutil.NewHttpError(http.StatusBadRequest, "a tag name must be 1 to 64 characters, with no control characters")
	// ErrTooManyTags reports that the account would pass MaxTagsPerAccount.
	ErrTooManyTags error = serverutil.NewHttpError(http.StatusConflict, "you can have at most 1,000 tags")
	// ErrTagTooManyPhotos reports a request naming more than MaxPhotosPerApply
	// photos.
	ErrTagTooManyPhotos error = serverutil.NewHttpError(http.StatusBadRequest, "you can tag at most 1,000 photos at once")
)

// TaggedPhoto names one photo by the device it is on and its path on that device.
// It is also the key of a filter's set.
type TaggedPhoto struct {
	DeviceSerial string
	RelPath      string
}

// TagCount is one of the caller's tags with how many photos the caller can
// read carry it.
type TagCount struct {
	Tag   db.PhotoTag
	Count int64
}

// TagOnPhoto is one tag on a photo, from any account.
type TagOnPhoto struct {
	ID   int64
	Name string
	// Username is the account that owns the tag.
	Username string
	// Owned reports whether the caller owns the tag, and so may change it.
	Owned bool
}

// CreateTagParams creates a tag.
type CreateTagParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tag.
	UserID int64
	Name   string
}

// CreateTagResult carries the created tag.

// CreateTag creates one of the account's tags. A name the account already
// has, in any case, is ErrNameConflict.
func CreateTag(params CreateTagParams) (db.PhotoTag,

	error) {
	if err := checkDatabase(params.Database); err != nil {
		return db.PhotoTag{},

			err
	}
	name, key, err := normalizeName(params.Name)
	if err != nil {
		return db.PhotoTag{},

			err
	}
	var tag db.PhotoTag
	err = db.InTx(params.Ctx, params.Database.Db, func(q db.Querier) error {
		existing, err := q.ListPhotoTags(params.Ctx, params.UserID)
		if err != nil {
			return err
		}
		if len(existing) >= MaxTagsPerAccount {
			return ErrTooManyTags
		}
		tag, err = createTag(params.Ctx, q, params.UserID, name, key)
		return err
	})
	return tag, err
}

// RenameTagParams renames one of the caller's tags.
type RenameTagParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tag. Another account's tag is ErrTagNotFound.
	UserID int64
	ID     int64
	Name   string
}

// RenameTagResult carries the renamed tag.

// RenameTag renames a tag in place. Renaming onto another of the account's
// tags is ErrNameConflict, never a merge; changing only the case of a name is
// allowed.
func RenameTag(params RenameTagParams) (db.PhotoTag,

	error) {
	if err := checkDatabase(params.Database); err != nil {
		return db.PhotoTag{},

			err
	}
	name, key, err := normalizeName(params.Name)
	if err != nil {
		return db.PhotoTag{},

			err
	}
	tag, err := params.Database.Queries.RenamePhotoTag(params.Ctx, db.RenamePhotoTagParams{
		Name:    name,
		NameKey: key,
		ID:      params.ID,
		UserID:  params.UserID,
	})
	return tag, tagErr(err)
}

// DeleteTagParams deletes one of the caller's tags.
type DeleteTagParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tag. Another account's tag is ErrTagNotFound.
	UserID int64
	ID     int64
}

// DeleteTagResult is empty: a delete either happened or returned an error.

// DeleteTag deletes a tag and takes it off every photo. The photos stay.
func DeleteTag(params DeleteTagParams) error {
	if err := checkDatabase(params.Database); err != nil {
		return err
	}
	deleted, err := params.Database.Queries.DeletePhotoTag(params.Ctx, db.DeletePhotoTagParams{
		ID:     params.ID,
		UserID: params.UserID,
	})
	if err != nil {
		return err
	}
	if deleted == 0 {
		return ErrTagNotFound
	}
	return nil
}

// ListTagsParams lists the caller's tags.
type ListTagsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags listed.
	UserID int64
	// Access leaves out of each count the photos the caller cannot read.
	Access accessutil.Access
	// Visibility leaves out the caller's archived and private photos from each
	// count, as the library does (#3499). The zero View hides nothing.
	Visibility visibilityutil.View
}

// ListTagsResult carries the caller's tags, ordered by name ignoring case.
type ListTagsResult struct {
	Tags []TagCount
}

// ListTags lists the account's own tags, each with how many library photos it
// can read carry it. Another account's tags never appear.
func ListTags(params ListTagsParams) (ListTagsResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return ListTagsResult{}, err
	}
	tags, err := params.Database.Queries.ListPhotoTags(params.Ctx, params.UserID)
	if err != nil {
		return ListTagsResult{}, err
	}
	items, err := params.Database.Queries.ListPhotoTagItems(params.Ctx, params.UserID)
	if err != nil {
		return ListTagsResult{}, err
	}
	readable := readableCache(params.Access, params.Visibility)
	counts := make(map[int64]int64, len(tags))
	for _, item := range items {
		if readable(TaggedPhoto{DeviceSerial: item.DeviceSerial, RelPath: item.RelPath}) {
			counts[item.TagID]++
		}
	}
	result := ListTagsResult{Tags: make([]TagCount, 0, len(tags))}
	for _, tag := range tags {
		result.Tags = append(result.Tags, TagCount{Tag: tag, Count: counts[tag.ID]})
	}
	return result, nil
}

// ApplyTagsParams adds and removes the caller's tags on a set of photos.
type ApplyTagsParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags applied.
	UserID int64
	// Access decides which photos may be tagged. A photo the caller cannot
	// read is skipped.
	Access accessutil.Access
	// Visibility skips photos in the caller's private collection while that
	// collection is locked (#3499). The zero View hides nothing.
	Visibility visibilityutil.View
	// Photos are the photos to change, at most MaxPhotosPerApply.
	Photos []TaggedPhoto
	// Add names the tags to put on every photo. A name the account does not
	// have yet becomes a new tag.
	Add []string
	// Remove holds the ids of tags to take off every photo. An id that is not
	// the caller's fails the whole call with ErrTagNotFound.
	Remove []int64
}

// ApplyTagsResult says what ApplyTags did.
type ApplyTagsResult struct {
	// Added is each tag Add named, in the order named, without repeats.
	Added []db.PhotoTag
	// Created is the tags among Added that did not exist before this call.
	Created []db.PhotoTag
	// Updated is how many photos the tags were applied to.
	Updated int
	// Skipped is how many photos were left alone because the caller cannot
	// read them.
	Skipped int
}

// ApplyTags adds and removes tags on photos in one transaction: either every
// change lands or none does. Removals are applied before additions, so a tag
// both added and removed ends up on the photos.
func ApplyTags(params ApplyTagsParams) (ApplyTagsResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return ApplyTagsResult{}, err
	}
	if len(params.Photos) > MaxPhotosPerApply {
		return ApplyTagsResult{}, ErrTagTooManyPhotos
	}
	photos := uniquePhotos(params.Photos)
	names, err := normalizeNames(params.Add)
	if err != nil {
		return ApplyTagsResult{}, err
	}
	var readable []TaggedPhoto
	for _, photo := range photos {
		if canReadPhoto(params.Access, params.Visibility, photo) {
			readable = append(readable, photo)
		}
	}

	var added, created []db.PhotoTag
	run := func(q db.Querier) error {
		remove, err := ownedTagIDs(params.Ctx, q, params.UserID, params.Remove)
		if err != nil {
			return err
		}
		added, created, err = resolveTags(params.Ctx, q, params.UserID, names)
		if err != nil {
			return err
		}
		for _, photo := range readable {
			for _, id := range remove {
				if err := q.RemovePhotoTagItem(params.Ctx, db.RemovePhotoTagItemParams{
					TagID: id, DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
				}); err != nil {
					return err
				}
			}
			for _, tag := range added {
				if err := q.AddPhotoTagItem(params.Ctx, db.AddPhotoTagItemParams{
					TagID: tag.ID, DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
				}); err != nil {
					return err
				}
			}
		}
		return nil
	}
	err = inTx(params.Ctx, params.Database.Db, run)
	if errors.Is(err, ErrNameConflict) {
		err = inTx(params.Ctx, params.Database.Db, run)
	}
	if err != nil {
		return ApplyTagsResult{}, err
	}
	return ApplyTagsResult{
		Added:   added,
		Created: created,
		Updated: len(readable),
		Skipped: len(photos) - len(readable),
	}, nil
}

// TagsOnPhotoParams lists every account's tags on one photo.
type TagsOnPhotoParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID is the caller, whose own tags come back Owned.
	UserID int64
	// Access decides whether the caller may see the photo at all.
	Access accessutil.Access
	// Visibility refuses a photo in the caller's private collection while that
	// collection is locked (#3499). The zero View hides nothing.
	Visibility visibilityutil.View
	Photo      TaggedPhoto
}

// TagsOnPhotoResult carries the tags on the photo, ordered by name ignoring
// case.
type TagsOnPhotoResult struct {
	Tags []TagOnPhoto
}

// TagsOnPhoto lists every account's tags on a photo the caller can read, each
// marked with whether the caller owns it. A photo the caller cannot read is
// ErrTagNotFound.
func TagsOnPhoto(params TagsOnPhotoParams) (TagsOnPhotoResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return TagsOnPhotoResult{}, err
	}
	photo := canonicalPhoto(params.Photo)
	if !canReadPhoto(params.Access, params.Visibility, photo) {
		return TagsOnPhotoResult{}, ErrTagNotFound
	}
	rows, err := params.Database.Queries.ListPhotoTagsOnPhoto(params.Ctx, db.ListPhotoTagsOnPhotoParams{
		DeviceSerial: photo.DeviceSerial,
		RelPath:      photo.RelPath,
	})
	if err != nil {
		return TagsOnPhotoResult{}, err
	}
	result := TagsOnPhotoResult{Tags: make([]TagOnPhoto, 0, len(rows))}
	for _, row := range rows {
		result.Tags = append(result.Tags, TagOnPhoto{
			ID:       row.ID,
			Name:     row.Name,
			Username: row.Username,
			Owned:    row.UserID == params.UserID,
		})
	}
	return result, nil
}

// FilterKeysParams asks which photos carry a set of the caller's tags.
type FilterKeysParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags. Another account's tag id is ErrTagNotFound.
	UserID int64
	TagIDs []int64
}

// FilterKeysResult is the photos carrying every tag asked for.
type FilterKeysResult struct {
	Keys map[TaggedPhoto]struct{}
}

// FilterKeys returns the photos that carry every one of the tags (AND). It
// does not check access: a listing intersects the keys with the photos it
// already shows the caller. With no tag ids it returns an empty set, and a
// caller with no tag chosen does not filter at all.
func FilterKeys(params FilterKeysParams) (FilterKeysResult, error) {
	if err := checkDatabase(params.Database); err != nil {
		return FilterKeysResult{}, err
	}
	ids, err := ownedTagIDs(params.Ctx, params.Database.Queries, params.UserID, params.TagIDs)
	if err != nil || len(ids) == 0 {
		return FilterKeysResult{Keys: map[TaggedPhoto]struct{}{}}, err
	}
	items, err := params.Database.Queries.ListPhotoTagItems(params.Ctx, params.UserID)
	if err != nil {
		return FilterKeysResult{}, err
	}
	matched := make(map[TaggedPhoto]int)
	for _, item := range items {
		if slices.Contains(ids, item.TagID) {
			matched[TaggedPhoto{DeviceSerial: item.DeviceSerial, RelPath: item.RelPath}]++
		}
	}
	keys := make(map[TaggedPhoto]struct{})
	for photo, count := range matched {
		if count == len(ids) {
			keys[photo] = struct{}{}
		}
	}
	return FilterKeysResult{Keys: keys}, nil
}

// NormalizeName applies the rules a tag name follows: trimmed, 1 to
// MaxNameLength characters, no control characters, else ErrTagInvalidName. It
// returns the name as typed and its key, the lowercased name an account's
// tags are unique on, so a caller naming tags matches them the way the
// service does.
func NormalizeName(raw string) (name, key string, err error) {
	return normalizeName(raw)
}

// TaggedWithAnyParams asks which photos carry any of an account's tags,
// named rather than by id.
type TaggedWithAnyParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags. Only this account's tags are read, so another
	// account's tag of the same name never matches.
	UserID int64
	// Names are tag names, matched by their key. A name the account has no
	// tag for matches nothing.
	Names []string
}

// TaggedWithAnyResult is the photos carrying at least one of the tags, each
// spelled the way the access table keys it.
type TaggedWithAnyResult struct {
	Photos map[TaggedPhoto]struct{}
}

// TaggedWithAny returns the photos that carry any one of the named tags (OR),
// the source of an album that fills itself by tag (#4568). Like FilterKeys it
// does not check access: the caller intersects the set with the photos the
// account can already see.
func TaggedWithAny(params TaggedWithAnyParams) (TaggedWithAnyResult, error) {
	result := TaggedWithAnyResult{Photos: map[TaggedPhoto]struct{}{}}
	if len(params.Names) == 0 {
		return result, nil
	}
	if err := checkDatabase(params.Database); err != nil {
		return TaggedWithAnyResult{}, err
	}
	keys := make(map[string]bool, len(params.Names))
	for _, name := range params.Names {
		if _, key, err := normalizeName(name); err == nil {
			keys[key] = true
		}
	}
	tags, err := params.Database.Queries.ListPhotoTags(params.Ctx, params.UserID)
	if err != nil {
		return TaggedWithAnyResult{}, err
	}
	ids := make(map[int64]bool, len(keys))
	for _, tag := range tags {
		if keys[tag.NameKey] {
			ids[tag.ID] = true
		}
	}
	if len(ids) == 0 {
		return result, nil
	}
	items, err := params.Database.Queries.ListPhotoTagItems(params.Ctx, params.UserID)
	if err != nil {
		return TaggedWithAnyResult{}, err
	}
	for _, item := range items {
		if ids[item.TagID] {
			result.Photos[canonicalPhoto(TaggedPhoto{DeviceSerial: item.DeviceSerial, RelPath: item.RelPath})] = struct{}{}
		}
	}
	return result, nil
}

// FilterParams asks for the predicate a photo listing narrows itself by: the
// caller's tags and favorites (#4551).
type FilterParams struct {
	Ctx      context.Context
	Database *db.DatabaseSqlc
	// UserID owns the tags and favorites. Another account's tag id is
	// ErrTagNotFound.
	UserID int64
	// TagIDs keeps the photos that carry every one of these tags. Empty
	// does not filter by tag.
	TagIDs []int64
	// Favorite keeps the caller's favorites.
	Favorite bool
}

// FilterResult carries the predicate.
type FilterResult struct {
	// Keep answers whether the photo at relPath on serial passes every
	// filter asked for. It is nil when no filter was asked for, so a listing
	// without one does no lookups at all.
	Keep func(serial, relPath string) bool
}

// Filter reads the caller's tagged photos and favorites into sets once, so a
// listing tests each photo it walks by membership. It does not check access:
// a listing applies Keep only to the photos it already shows the caller, so no
// filter widens what an account sees.
func Filter(params FilterParams) (FilterResult, error) {
	if len(params.TagIDs) == 0 && !params.Favorite {
		return FilterResult{}, nil
	}
	if err := checkDatabase(params.Database); err != nil {
		return FilterResult{}, err
	}
	var sets []map[TaggedPhoto]struct{}
	if len(params.TagIDs) > 0 {
		tagged, err := FilterKeys(FilterKeysParams{
			Ctx: params.Ctx, Database: params.Database, UserID: params.UserID, TagIDs: params.TagIDs,
		})
		if err != nil {
			return FilterResult{}, err
		}
		sets = append(sets, canonicalSet(tagged.Keys))
	}
	if params.Favorite {
		rows, err := params.Database.Queries.ListFavorites(params.Ctx, params.UserID)
		if err != nil {
			return FilterResult{}, err
		}
		favorites := make(map[TaggedPhoto]struct{}, len(rows))
		for _, row := range rows {
			favorites[canonicalPhoto(TaggedPhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath})] = struct{}{}
		}
		sets = append(sets, favorites)
	}
	return FilterResult{Keep: func(serial, relPath string) bool {
		photo := canonicalPhoto(TaggedPhoto{DeviceSerial: serial, RelPath: relPath})
		for _, set := range sets {
			if _, ok := set[photo]; !ok {
				return false
			}
		}
		return true
	}}, nil
}

// ParseTagIDs reads the repeated tag query parameter. A value that is not a
// positive integer names no tag of anyone's, so it is ErrTagNotFound like an id
// that is another account's.
func ParseTagIDs(raw []string) ([]int64, error) {
	ids := make([]int64, 0, len(raw))
	for _, r := range raw {
		id, err := strconv.ParseInt(r, 10, 64)
		if err != nil || id <= 0 {
			return nil, ErrTagNotFound
		}
		ids = append(ids, id)
	}
	return ids, nil
}
