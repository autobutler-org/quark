package albums

import (
	"database/sql"
	"errors"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// maxPhotoCommentBodyBytes bounds a comment or reaction request body. A
// comment is at most MaxPhotoCommentLength characters, so this is generous.
const maxPhotoCommentBodyBytes = 16 << 10

const photoCommentAccessRule = " Everyone who can see the album may call this: its owner, contributors and view-only members. Non-members, including admins, get 404, and so does a photo that is not in the album or that the caller cannot see there (such as one the owner keeps private). Favorites, To-Do and rule-based collections answer 403."

var photoCommentRouteOps = map[string]serverutil.OperationSpec{
	"GET /albums/{id}/comments": {
		Summary:     "Count the comments and reactions on an album's photos",
		Description: "Returns, for each photo of the album that has a comment or a reaction and that the caller can see, how many comments and reactions it has and how many comments other people wrote since the caller last looked (#4182). Photos with neither are left out. Comments belong to the photo within this album, so the same photo in another album has its own." + photoCommentAccessRule,
		Tags:        []string{"albums"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
		},
		Response: PhotoCommentSummariesJSON{},
		Errors:   []int{400, 403, 404, 500},
	},
	"GET /albums/{id}/items/{itemId}/comments": {
		Summary:     "List the comments and reactions on a photo in an album",
		Description: "Returns the photo's comments oldest first, each with its author's username and whether the caller may edit or delete it, and who reacted with what (#4182). A comment from someone the album is no longer shared with stays, under their name." + photoCommentAccessRule,
		Tags:        []string{"albums"},
		Params:      photoCommentItemParams,
		Response:    PhotoCommentThreadJSON{},
		Errors:      []int{400, 403, 404, 500},
	},
	"POST /albums/{id}/items/{itemId}/comments": {
		Summary:         "Comment on a photo in an album",
		Description:     "Adds a short text comment (1 to 500 characters after trimming) under a photo in an album, and answers the photo's comments and reactions (#4182). The text is stored as written and is never logged, sent in an event, or put in a notification. Publishes photo_comments_changed to the album's owner and members." + photoCommentAccessRule,
		Tags:            []string{"albums"},
		Params:          photoCommentItemParams,
		Request:         photoCommentRequest{},
		RequestRequired: true,
		RequestDesc:     "The comment's text",
		ResponseStatus:  201,
		Response:        PhotoCommentThreadJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"PATCH /albums/{id}/items/{itemId}/comments/{commentId}": {
		Summary:         "Edit a comment on a photo",
		Description:     "Replaces the text of a comment the caller wrote and marks it edited (#4182). Only the author may edit: anyone else who can see the album, its owner included, gets 403. Publishes photo_comments_changed to the album's owner and members." + photoCommentAccessRule,
		Tags:            []string{"albums"},
		Params:          photoCommentParams,
		Request:         photoCommentRequest{},
		RequestRequired: true,
		RequestDesc:     "The comment's new text",
		Response:        PhotoCommentThreadJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"DELETE /albums/{id}/items/{itemId}/comments/{commentId}": {
		Summary:     "Delete a comment on a photo",
		Description: "Deletes a comment for good (#4182). Its author may delete it, and the album's owner may delete any comment in the album; other members get 403. Publishes photo_comments_changed to the album's owner and members." + photoCommentAccessRule,
		Tags:        []string{"albums"},
		Params:      photoCommentParams,
		Response:    PhotoCommentThreadJSON{},
		Errors:      []int{400, 403, 404, 500},
	},
	"PUT /albums/{id}/items/{itemId}/comments/seen": {
		Summary:        "Mark a photo's comments seen",
		Description:    "Records that the caller has looked at the photo's comments, so they stop counting as new in GET /albums/{id}/comments and in the caller's photo_comments notification (#4182). Publishes photo_comments_changed to the caller's own sessions only." + photoCommentAccessRule,
		Tags:           []string{"albums"},
		Params:         photoCommentItemParams,
		ResponseStatus: 204,
		ResponseDesc:   "No Content",
		Errors:         []int{400, 403, 404, 500},
	},
	"PUT /albums/{id}/items/{itemId}/reaction": {
		Summary:         "React to a photo in an album",
		Description:     "Sets the caller's reaction to a photo in an album: heart, thumbs_up, smile or surprised (#4182). Each account has one reaction per photo per album, so a new one replaces the old. Publishes photo_comments_changed to the album's owner and members." + photoCommentAccessRule,
		Tags:            []string{"albums"},
		Params:          photoCommentItemParams,
		Request:         photoReactionRequest{},
		RequestRequired: true,
		RequestDesc:     "The reaction",
		Response:        PhotoCommentThreadJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
	"DELETE /albums/{id}/items/{itemId}/reaction": {
		Summary:     "Take a reaction off a photo in an album",
		Description: "Removes the caller's own reaction from a photo in an album (#4182). Removing one that is not there changes nothing. Publishes photo_comments_changed to the album's owner and members when a reaction was removed." + photoCommentAccessRule,
		Tags:        []string{"albums"},
		Params:      photoCommentItemParams,
		Response:    PhotoCommentThreadJSON{},
		Errors:      []int{400, 403, 404, 500},
	},
}

var photoCommentItemParams = []serverutil.ParamSpec{
	{Name: "id", In: "path", Type: "integer", Required: true, Description: "Album ID"},
	{Name: "itemId", In: "path", Type: "integer", Required: true, Description: "Album item ID, as GET /albums/{id}/items lists it"},
}

var photoCommentParams = append(photoCommentItemParams[:len(photoCommentItemParams):len(photoCommentItemParams)],
	serverutil.ParamSpec{Name: "commentId", In: "path", Type: "integer", Required: true, Description: "Comment ID"})

type photoCommentRequest struct {
	// Text is the comment, 1 to 500 characters after trimming.
	Text string `json:"text"`
}

type photoReactionRequest struct {
	Reaction string `json:"reaction" enum:"heart,thumbs_up,smile,surprised"`
}

func (r *router) photoCommentRoutes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/albums/:id/comments", r.listPhotoCommentSummaries),
		serverutil.ApiRoute("GET", "/albums/:id/items/:itemId/comments", r.listPhotoComments),
		serverutil.ApiRoute("POST", "/albums/:id/items/:itemId/comments", r.addPhotoComment),
		serverutil.ApiRoute("PATCH", "/albums/:id/items/:itemId/comments/:commentId", r.editPhotoComment),
		serverutil.ApiRoute("DELETE", "/albums/:id/items/:itemId/comments/:commentId", r.deletePhotoComment),
		serverutil.ApiRoute("PUT", "/albums/:id/items/:itemId/comments/seen", r.markPhotoCommentsSeen),
		serverutil.ApiRoute("PUT", "/albums/:id/items/:itemId/reaction", r.setPhotoReaction),
		serverutil.ApiRoute("DELETE", "/albums/:id/items/:itemId/reaction", r.clearPhotoReaction),
	}, photoCommentRouteOps)
}

// photoCommentScope is a caller's standing on one album's comments: their
// role, and which of the album's photos they can see.
type photoCommentScope struct {
	caller  PhotoCommentCaller
	albumID int64
	visible func(db.PhotoAlbumItem) bool
}

// loadPhotoCommentScope resolves the caller's role on the album in the path
// and builds the same per-photo visibility check GET /albums/{id}/items
// applies, so a photo hidden from the caller there has no comments here.
// Non-members, admins included, get 404.
func (r *router) loadPhotoCommentScope(c *gin.Context) (photoCommentScope, *serverutil.Response) {
	albumID, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return photoCommentScope{}, serverutil.BadRequest(errors.New("invalid album id"))
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return photoCommentScope{}, resp
	}
	ctx := c.Request.Context()
	q := r.deps.Database.Queries
	callerID := access.Principal().UserID
	acc, resp := loadAlbumAccess(ctx, q, callerID, albumID, RoleViewer)
	if resp != nil {
		return photoCommentScope{}, resp
	}
	if !ShareableAlbum(acc.Album) {
		return photoCommentScope{}, serverutil.ErrorResponse(ErrPhotoCommentsUnavailable)
	}
	shared := acc.Role != RoleOwner
	var exclude func(serial, relPath string) bool
	if shared {
		exclude, err = ownerPrivateFilter(ctx, q, acc.Album.UserID.Int64)
		if err != nil {
			return photoCommentScope{}, serverutil.InternalServerError(err)
		}
	} else if count, err := q.CountAlbumShares(ctx, albumID); err == nil && count > 0 {
		shared = true
	}
	return photoCommentScope{
		caller:  PhotoCommentCaller{UserID: callerID, Role: acc.Role},
		albumID: albumID,
		visible: func(item db.PhotoAlbumItem) bool {
			readable := access.Check(item.DeviceSerial, item.RelPath, accessutil.Read).Readable
			if !readable && shared {
				readable = access.CanReadSharedAlbumPhoto(item.DeviceSerial, item.RelPath)
			}
			return readable &&
				view.InAlbums(item.DeviceSerial, item.RelPath) &&
				(exclude == nil || !exclude(item.DeviceSerial, item.RelPath))
		},
	}, nil
}

// loadPhotoCommentChange resolves the album and the album item in the path
// into a change the caller may make. An item of another album, a missing one,
// and one the caller cannot see all answer the same 404.
func (r *router) loadPhotoCommentChange(c *gin.Context) (PhotoCommentChange, *serverutil.Response) {
	scope, resp := r.loadPhotoCommentScope(c)
	if resp != nil {
		return PhotoCommentChange{}, resp
	}
	itemID, err := strconv.ParseInt(c.Param("itemId"), 10, 64)
	if err != nil {
		return PhotoCommentChange{}, serverutil.BadRequest(errors.New("invalid album item id"))
	}
	item, err := r.deps.Database.Queries.GetPhotoCommentItem(c.Request.Context(), db.GetPhotoCommentItemParams{
		ID:      itemID,
		AlbumID: scope.albumID,
	})
	if errors.Is(err, sql.ErrNoRows) || (err == nil && !scope.visible(item)) {
		return PhotoCommentChange{}, serverutil.ErrorResponse(ErrPhotoCommentItemNotFound)
	}
	if err != nil {
		return PhotoCommentChange{}, serverutil.InternalServerError(err)
	}
	return PhotoCommentChange{
		Queries:  r.deps.Database.Queries,
		EventBus: r.deps.EventBus,
		Caller:   scope.caller,
		Item:     item,
	}, nil
}

// bindPhotoCommentJSON reads a small JSON body into dst. Its error never
// repeats the body.
func bindPhotoCommentJSON(c *gin.Context, dst any) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxPhotoCommentBodyBytes)
	if err := c.ShouldBindJSON(dst); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	return nil
}

func photoCommentID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("commentId"), 10, 64)
	if err != nil {
		return 0, serverutil.BadRequest(errors.New("invalid comment id"))
	}
	return id, nil
}

// photoCommentThreadResponse answers a thread with status, or the error a
// change returned.
func photoCommentThreadResponse(status int, thread PhotoCommentThreadJSON, err error) *serverutil.Response {
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.NewResponse().WithStatusCode(status).WithData(thread)
}

func (r *router) listPhotoCommentSummaries(c *gin.Context) *serverutil.Response {
	scope, resp := r.loadPhotoCommentScope(c)
	if resp != nil {
		return resp
	}
	summaries, err := ListPhotoCommentSummaries(c.Request.Context(), r.deps.Database.Queries, scope.caller.UserID, scope.albumID, scope.visible)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(summaries)
}

func (r *router) listPhotoComments(c *gin.Context) *serverutil.Response {
	change, resp := r.loadPhotoCommentChange(c)
	if resp != nil {
		return resp
	}
	thread, err := ReadPhotoCommentThread(c.Request.Context(), change.Queries, change.Caller, change.Item)
	return photoCommentThreadResponse(http.StatusOK, thread, err)
}

func (r *router) addPhotoComment(c *gin.Context) *serverutil.Response {
	change, resp := r.loadPhotoCommentChange(c)
	if resp != nil {
		return resp
	}
	var req photoCommentRequest
	if resp := bindPhotoCommentJSON(c, &req); resp != nil {
		return resp
	}
	thread, err := AddPhotoComment(c.Request.Context(), change, req.Text)
	return photoCommentThreadResponse(http.StatusCreated, thread, err)
}

func (r *router) editPhotoComment(c *gin.Context) *serverutil.Response {
	change, resp := r.loadPhotoCommentChange(c)
	if resp != nil {
		return resp
	}
	commentID, resp := photoCommentID(c)
	if resp != nil {
		return resp
	}
	var req photoCommentRequest
	if resp := bindPhotoCommentJSON(c, &req); resp != nil {
		return resp
	}
	thread, err := EditPhotoComment(c.Request.Context(), change, commentID, req.Text)
	return photoCommentThreadResponse(http.StatusOK, thread, err)
}

func (r *router) deletePhotoComment(c *gin.Context) *serverutil.Response {
	change, resp := r.loadPhotoCommentChange(c)
	if resp != nil {
		return resp
	}
	commentID, resp := photoCommentID(c)
	if resp != nil {
		return resp
	}
	thread, err := DeletePhotoComment(c.Request.Context(), change, commentID)
	return photoCommentThreadResponse(http.StatusOK, thread, err)
}

func (r *router) markPhotoCommentsSeen(c *gin.Context) *serverutil.Response {
	change, resp := r.loadPhotoCommentChange(c)
	if resp != nil {
		return resp
	}
	if err := MarkPhotoCommentsSeen(c.Request.Context(), change); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) setPhotoReaction(c *gin.Context) *serverutil.Response {
	change, resp := r.loadPhotoCommentChange(c)
	if resp != nil {
		return resp
	}
	var req photoReactionRequest
	if resp := bindPhotoCommentJSON(c, &req); resp != nil {
		return resp
	}
	thread, err := SetPhotoReaction(c.Request.Context(), change, req.Reaction)
	return photoCommentThreadResponse(http.StatusOK, thread, err)
}

func (r *router) clearPhotoReaction(c *gin.Context) *serverutil.Response {
	change, resp := r.loadPhotoCommentChange(c)
	if resp != nil {
		return resp
	}
	thread, err := ClearPhotoReaction(c.Request.Context(), change)
	return photoCommentThreadResponse(http.StatusOK, thread, err)
}
