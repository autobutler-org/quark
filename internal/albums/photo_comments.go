package albums

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
)

// Comments and reactions on photos in shared albums (#4182).
//
// The rules, in one place:
//   - A comment or a reaction belongs to the photo within one album (the album
//     item), so the same photo elsewhere shows none.
//   - Everyone who can see the album can read, comment and react: the owner,
//     contributors and view-only members alike. "View only" is about changing
//     which photos the album holds, not about talking under them.
//   - A comment is edited only by its author, and deleted by its author or by
//     the album's owner.
//   - Everyone else, admins included, hears 404, as on every album route.
//   - Comment text is never logged, never put in an error, and never sent in
//     an event or a notification.

// MaxPhotoCommentLength is the longest comment, in characters.
const MaxPhotoCommentLength = 500

// PhotoReactions is the fixed set of reactions a photo can get, in the order
// clients show them.
var PhotoReactions = []string{"heart", "thumbs_up", "smile", "surprised"}

// Comment and reaction errors mapped directly to HTTP responses. None of them
// repeats what the caller typed.
var (
	// ErrPhotoCommentsUnavailable reports asking for comments on Favorites,
	// To-Do or a rule-based collection, which cannot be shared.
	ErrPhotoCommentsUnavailable error = serverutil.NewHttpError(http.StatusForbidden, "only regular photo albums have comments")
	// ErrPhotoCommentItemNotFound reports a photo that is not in the album, or
	// that the caller cannot see there.
	ErrPhotoCommentItemNotFound error = serverutil.NewHttpError(http.StatusNotFound, "photo not found in this album")
	// ErrPhotoCommentNotFound reports a comment that is not on the photo.
	ErrPhotoCommentNotFound error = serverutil.NewHttpError(http.StatusNotFound, "comment not found")
	// ErrPhotoCommentEmpty reports a comment with nothing in it.
	ErrPhotoCommentEmpty error = serverutil.NewHttpError(http.StatusBadRequest, "a comment needs some text")
	// ErrPhotoCommentTooLong reports a comment over MaxPhotoCommentLength.
	ErrPhotoCommentTooLong error = serverutil.NewHttpError(http.StatusBadRequest, "a comment can be at most 500 characters")
	// ErrPhotoCommentNotAuthor reports editing a comment someone else wrote.
	ErrPhotoCommentNotAuthor error = serverutil.NewHttpError(http.StatusForbidden, "only the person who wrote a comment can change it")
	// ErrPhotoCommentDeleteForbidden reports deleting someone else's comment
	// without owning the album.
	ErrPhotoCommentDeleteForbidden error = serverutil.NewHttpError(http.StatusForbidden, "only the person who wrote a comment or the album owner can delete it")
	// ErrPhotoReactionInvalid reports a reaction outside PhotoReactions.
	ErrPhotoReactionInvalid error = serverutil.NewHttpError(http.StatusBadRequest, "reaction must be heart, thumbs_up, smile or surprised")
)

// PhotoCommentJSON is one comment under a photo in an album.
type PhotoCommentJSON struct {
	ID     int64 `json:"id"`
	ItemID int64 `json:"itemId"`
	UserID int64 `json:"userId"`
	// Username is the author's, kept on the comment after they leave the album.
	Username  string `json:"username"`
	Text      string `json:"text"`
	CreatedAt string `json:"createdAt"`
	// EditedAt is when the author last changed the text, absent if never.
	EditedAt string `json:"editedAt,omitempty"`
	// CanEdit is true for the caller's own comment.
	CanEdit bool `json:"canEdit"`
	// CanDelete is true for the caller's own comment, and for every comment
	// when the caller owns the album.
	CanDelete bool `json:"canDelete"`
}

// PhotoReactionJSON is one account's reaction to a photo in an album.
type PhotoReactionJSON struct {
	UserID   int64  `json:"userId"`
	Username string `json:"username"`
	Reaction string `json:"reaction" enum:"heart,thumbs_up,smile,surprised"`
}

// PhotoCommentThreadJSON is everything said about one photo in an album: its
// comments oldest first, and who reacted.
type PhotoCommentThreadJSON struct {
	AlbumID   int64               `json:"albumId"`
	ItemID    int64               `json:"itemId"`
	Comments  []PhotoCommentJSON  `json:"comments"`
	Reactions []PhotoReactionJSON `json:"reactions"`
	// MyReaction is the caller's own reaction, absent when they have none.
	MyReaction string `json:"myReaction,omitempty" enum:"heart,thumbs_up,smile,surprised"`
}

// PhotoCommentSummaryJSON counts what one album item has gathered.
type PhotoCommentSummaryJSON struct {
	ItemID        int64 `json:"itemId"`
	CommentCount  int64 `json:"commentCount"`
	ReactionCount int64 `json:"reactionCount"`
	// UnseenCount is how many comments other people wrote since the caller
	// last looked at this photo's comments.
	UnseenCount int64 `json:"unseenCount"`
}

// PhotoCommentSummariesJSON lists the album items that have a comment or a
// reaction. Items with neither are left out.
type PhotoCommentSummariesJSON struct {
	AlbumID int64                     `json:"albumId"`
	Items   []PhotoCommentSummaryJSON `json:"items"`
}

// PhotoCommentCaller is who is acting on a photo's comments, already resolved
// to a member of the album: Role is never RoleNone.
type PhotoCommentCaller struct {
	UserID int64
	Role   AlbumRole
}

// NormalizePhotoCommentText trims a comment and checks it against the length
// limit. Its errors never repeat the text.
func NormalizePhotoCommentText(raw string) (string, error) {
	text := strings.TrimSpace(strings.ReplaceAll(raw, "\r\n", "\n"))
	if text == "" || !utf8.ValidString(text) || strings.ContainsRune(text, 0) {
		return "", ErrPhotoCommentEmpty
	}
	if utf8.RuneCountInString(text) > MaxPhotoCommentLength {
		return "", ErrPhotoCommentTooLong
	}
	return text, nil
}

// ReadPhotoCommentThread returns the comments and reactions on one album item
// as caller sees them.
func ReadPhotoCommentThread(ctx context.Context, q db.Querier, caller PhotoCommentCaller, item db.PhotoAlbumItem) (PhotoCommentThreadJSON, error) {
	comments, err := q.ListPhotoComments(ctx, item.ID)
	if err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	reactions, err := q.ListPhotoCommentReactions(ctx, item.ID)
	if err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	thread := PhotoCommentThreadJSON{
		AlbumID:   item.AlbumID,
		ItemID:    item.ID,
		Comments:  make([]PhotoCommentJSON, 0, len(comments)),
		Reactions: make([]PhotoReactionJSON, 0, len(reactions)),
	}
	for _, row := range comments {
		mine := row.UserID == caller.UserID
		comment := PhotoCommentJSON{
			ID:        row.ID,
			ItemID:    row.AlbumItemID,
			UserID:    row.UserID,
			Username:  row.Username,
			Text:      row.Body,
			CreatedAt: sqlutil.FormatTime(row.CreatedAt),
			CanEdit:   mine,
			CanDelete: mine || caller.Role == RoleOwner,
		}
		if row.EditedAt.Valid {
			comment.EditedAt = sqlutil.FormatTime(row.EditedAt.Time)
		}
		thread.Comments = append(thread.Comments, comment)
	}
	for _, row := range reactions {
		thread.Reactions = append(thread.Reactions, PhotoReactionJSON{
			UserID:   row.UserID,
			Username: row.Username,
			Reaction: row.Reaction,
		})
		if row.UserID == caller.UserID {
			thread.MyReaction = row.Reaction
		}
	}
	return thread, nil
}

// PhotoCommentChange is one change to a photo's comments or reactions by a
// member of its album.
type PhotoCommentChange struct {
	Queries  db.Querier
	EventBus *eventbus.Bus
	Caller   PhotoCommentCaller
	// Item is the album item, already checked to be one the caller can see.
	Item db.PhotoAlbumItem
}

// finish publishes the change to the album's audience and answers the thread
// as it stands now.
func (p PhotoCommentChange) finish(ctx context.Context) (PhotoCommentThreadJSON, error) {
	publishPhotoCommentsChanged(p.EventBus, p.Item, albumAudience(ctx, p.Queries, p.Item.AlbumID))
	return ReadPhotoCommentThread(ctx, p.Queries, p.Caller, p.Item)
}

// AddPhotoComment writes a comment under a photo and marks the photo's
// comments seen for its author, who has just read them.
func AddPhotoComment(ctx context.Context, p PhotoCommentChange, raw string) (PhotoCommentThreadJSON, error) {
	text, err := NormalizePhotoCommentText(raw)
	if err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	if _, err := p.Queries.CreatePhotoComment(ctx, db.CreatePhotoCommentParams{
		AlbumItemID: p.Item.ID,
		UserID:      p.Caller.UserID,
		Body:        text,
	}); err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	if err := p.Queries.MarkPhotoCommentsSeen(ctx, db.MarkPhotoCommentsSeenParams{
		AlbumItemID: p.Item.ID,
		UserID:      p.Caller.UserID,
	}); err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	return p.finish(ctx)
}

// EditPhotoComment replaces the text of a comment the caller wrote. Nobody
// else's comment can be edited, the album owner's rights included.
func EditPhotoComment(ctx context.Context, p PhotoCommentChange, commentID int64, raw string) (PhotoCommentThreadJSON, error) {
	text, err := NormalizePhotoCommentText(raw)
	if err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	comment, err := p.Queries.GetPhotoComment(ctx, db.GetPhotoCommentParams{ID: commentID, AlbumItemID: p.Item.ID})
	if errors.Is(err, sql.ErrNoRows) {
		return PhotoCommentThreadJSON{}, ErrPhotoCommentNotFound
	}
	if err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	if comment.UserID != p.Caller.UserID {
		return PhotoCommentThreadJSON{}, ErrPhotoCommentNotAuthor
	}
	if _, err := p.Queries.UpdatePhotoCommentBody(ctx, db.UpdatePhotoCommentBodyParams{
		Body:        text,
		ID:          commentID,
		AlbumItemID: p.Item.ID,
		UserID:      p.Caller.UserID,
	}); errors.Is(err, sql.ErrNoRows) {
		return PhotoCommentThreadJSON{}, ErrPhotoCommentNotFound
	} else if err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	return p.finish(ctx)
}

// DeletePhotoComment removes a comment: its author may, and so may the
// album's owner.
func DeletePhotoComment(ctx context.Context, p PhotoCommentChange, commentID int64) (PhotoCommentThreadJSON, error) {
	comment, err := p.Queries.GetPhotoComment(ctx, db.GetPhotoCommentParams{ID: commentID, AlbumItemID: p.Item.ID})
	if errors.Is(err, sql.ErrNoRows) {
		return PhotoCommentThreadJSON{}, ErrPhotoCommentNotFound
	}
	if err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	if comment.UserID != p.Caller.UserID && p.Caller.Role != RoleOwner {
		return PhotoCommentThreadJSON{}, ErrPhotoCommentDeleteForbidden
	}
	if _, err := p.Queries.DeletePhotoComment(ctx, db.DeletePhotoCommentParams{ID: commentID, AlbumItemID: p.Item.ID}); err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	return p.finish(ctx)
}

// SetPhotoReaction sets the caller's one reaction on a photo, replacing any
// they had.
func SetPhotoReaction(ctx context.Context, p PhotoCommentChange, reaction string) (PhotoCommentThreadJSON, error) {
	if !slices.Contains(PhotoReactions, reaction) {
		return PhotoCommentThreadJSON{}, ErrPhotoReactionInvalid
	}
	if err := p.Queries.UpsertPhotoCommentReaction(ctx, db.UpsertPhotoCommentReactionParams{
		AlbumItemID: p.Item.ID,
		UserID:      p.Caller.UserID,
		Reaction:    reaction,
	}); err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	return p.finish(ctx)
}

// ClearPhotoReaction takes the caller's reaction off a photo. Clearing one
// that is not there changes nothing and publishes nothing.
func ClearPhotoReaction(ctx context.Context, p PhotoCommentChange) (PhotoCommentThreadJSON, error) {
	removed, err := p.Queries.DeletePhotoCommentReaction(ctx, db.DeletePhotoCommentReactionParams{
		AlbumItemID: p.Item.ID,
		UserID:      p.Caller.UserID,
	})
	if err != nil {
		return PhotoCommentThreadJSON{}, err
	}
	if removed == 0 {
		return ReadPhotoCommentThread(ctx, p.Queries, p.Caller, p.Item)
	}
	return p.finish(ctx)
}

// MarkPhotoCommentsSeen records that the caller has looked at a photo's
// comments, and tells only the caller's own sessions, so the "new comments"
// count drops on each of their devices.
func MarkPhotoCommentsSeen(ctx context.Context, p PhotoCommentChange) error {
	if err := p.Queries.MarkPhotoCommentsSeen(ctx, db.MarkPhotoCommentsSeenParams{
		AlbumItemID: p.Item.ID,
		UserID:      p.Caller.UserID,
	}); err != nil {
		return err
	}
	publishPhotoCommentsChanged(p.EventBus, p.Item, []int64{p.Caller.UserID})
	return nil
}

// ListPhotoCommentSummaries counts the comments and reactions on each item of
// an album that visible keeps, for the badges on the album's photos.
func ListPhotoCommentSummaries(ctx context.Context, q db.Querier, callerID, albumID int64, visible func(db.PhotoAlbumItem) bool) (PhotoCommentSummariesJSON, error) {
	rows, err := q.ListPhotoCommentSummaries(ctx, db.ListPhotoCommentSummariesParams{UserID: callerID, AlbumID: albumID})
	if err != nil {
		return PhotoCommentSummariesJSON{}, err
	}
	result := PhotoCommentSummariesJSON{AlbumID: albumID, Items: make([]PhotoCommentSummaryJSON, 0, len(rows))}
	for _, row := range rows {
		if !visible(db.PhotoAlbumItem{ID: row.ID, AlbumID: albumID, DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}) {
			continue
		}
		result.Items = append(result.Items, PhotoCommentSummaryJSON{
			ItemID:        row.ID,
			CommentCount:  row.CommentCount,
			ReactionCount: row.ReactionCount,
			UnseenCount:   row.UnseenCount,
		})
	}
	return result, nil
}

// publishPhotoCommentsChanged tells audience that item's comments or
// reactions changed. The event names the album and the item and nothing else.
func publishPhotoCommentsChanged(bus *eventbus.Bus, item db.PhotoAlbumItem, audience []int64) {
	if bus == nil || len(audience) == 0 {
		return
	}
	bus.Publish(eventbus.Event{
		Kind: eventbus.EventPhotoCommentsChanged,
		Data: eventbus.PhotoCommentsChanged{
			AlbumID:  item.AlbumID,
			ItemID:   item.ID,
			Audience: audience,
		},
	})
}
