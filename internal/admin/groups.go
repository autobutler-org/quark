// Package admin owns admin user/group management, account request history, repair, restart, and HTTP routes.
package admin

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"log/slog"
	"net/http"
	"path"
	"strings"
	"unicode"
	"unicode/utf8"
)

// The sentinels' text is written for the app to show, so handlers send it out
// unwrapped.
var (
	// ErrGroupNotFound reports a group id that names no group.
	ErrGroupNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no group has that id")
	// ErrGroupNameTaken reports a name another group already has, ignoring case.
	ErrGroupNameTaken error = serverutil.NewHttpError(http.StatusConflict, "a group with that name already exists")
	// ErrInvalidGroupName reports a name that is empty, too long, holds a
	// control character or a slash, or is . or .. once trimmed. The name is
	// also the group's folder, so it has to be one path segment.
	ErrInvalidGroupName error = serverutil.NewHttpError(http.StatusBadRequest, "a group name has 1 to 64 characters, isn't . or .., and has no slashes, line breaks or tabs")
	// ErrGroupFolderTaken reports a rename onto a name whose folder already
	// exists in groups/ and is not the group's own.
	ErrGroupFolderTaken error = serverutil.NewHttpError(http.StatusConflict, "a folder with that name is already in groups; move or rename it first")
	// ErrBuiltinGroup reports a change to the everyone group.
	ErrBuiltinGroup error = serverutil.NewHttpError(http.StatusBadRequest, "the everyone group always includes every account")
	// ErrNotMember reports removing an account that is not in the group.
	ErrNotMember error = serverutil.NewHttpError(http.StatusNotFound, "that account isn't in this group")
)

// Member is an account in a group.
type Member struct {
	ID       int64  `json:"id"`
	Username string `json:"username"`
}

// Group is a group and its members. The everyone group lists no members: it
// includes every active account without a row for each.
type Group struct {
	ID      int64    `json:"id"`
	Name    string   `json:"name"`
	Builtin bool     `json:"builtin"`
	Members []Member `json:"members"`
}

// ListGroupsParams lists every group.
type ListGroupsParams struct {
	Database *db.DatabaseSqlc
}

// ListGroupsResult is every group, everyone first and the rest by name.
type ListGroupsResult struct {
	Groups []Group
}

// ListGroups lists every group with its members.
func ListGroups(ctx context.Context, params ListGroupsParams) (ListGroupsResult, error) {
	rows, err := params.Database.Queries.ListGroups(ctx)
	if err != nil {
		return ListGroupsResult{}, err
	}
	memberships, err := params.Database.Queries.ListGroupMembers(ctx)
	if err != nil {
		return ListGroupsResult{}, err
	}
	members := make(map[int64][]Member, len(rows))
	for _, m := range memberships {
		members[m.GroupID] = append(members[m.GroupID], Member{ID: m.UserID, Username: m.Username})
	}
	groups := make([]Group, 0, len(rows))
	for _, row := range rows {
		group := groupFromRow(row)
		if m := members[row.ID]; m != nil {
			group.Members = m
		}
		groups = append(groups, group)
	}
	return ListGroupsResult{Groups: groups}, nil
}

// CreateGroupParams creates a group.
type CreateGroupParams struct {
	Database *db.DatabaseSqlc
	// Files is the internal drive's files namespace, where the group's folder
	// is made.
	Files vfs.VFS
	Name  string
}

// CreateGroupResult is the new group, with no members, and its folder.
type CreateGroupResult struct {
	Group Group
	// FolderPath is the group's folder, groups/<name>, relative to the files
	// root.
	FolderPath string
}

// CreateGroup creates an empty group, its folder groups/<name>, and the one
// row granting the group write there. The name is trimmed first. An existing
// folder of that name is adopted rather than refused, as a home is.
func CreateGroup(ctx context.Context, params CreateGroupParams) (CreateGroupResult, error) {
	name, err := validateName(params.Name)
	if err != nil {
		return CreateGroupResult{}, err
	}
	var result CreateGroupResult
	madeDir := ""
	err = db.InTx(ctx, params.Database.Db, func(q db.Querier) error {
		row, err := q.CreateGroup(ctx, name)
		if sqlutil.IsUniqueConstraintErr(err) {
			return ErrGroupNameTaken
		}
		if err != nil {
			return err
		}
		result.Group = groupFromRow(row)
		madeDir, err = createFolder(ctx, q, params.Files, name, row.ID)
		if err != nil {
			return err
		}
		result.FolderPath = folderRelPath(name)
		return nil
	})
	if err != nil {
		authutil.RemoveMadeFolder(ctx, params.Files, madeDir)
		return CreateGroupResult{}, err
	}
	return result, nil
}

// RenameGroupParams renames a group.
type RenameGroupParams struct {
	Database *db.DatabaseSqlc
	// Registry and EventBus move the group's folder the way any other move
	// goes, so its access rows, favorites and album items follow. The folder
	// is in the registry's internal files namespace.
	Registry vfs.Registry
	EventBus *eventbus.Bus
	GroupID  int64
	Name     string
}

// RenameGroupResult is the renamed group. Members are not loaded.
type RenameGroupResult struct {
	Group Group
	// OldFolderPath and FolderPath are the group's folder before and after,
	// relative to the files root. They are equal when only the group row changed.
	OldFolderPath string
	FolderPath    string
}

// RenameGroup renames a group and moves its folder to match. A group can take
// its own name in another case. A folder already at the new name is
// ErrGroupFolderTaken; a missing folder is made at the old name first, so the
// move carries whatever rows still point there.
func RenameGroup(ctx context.Context, params RenameGroupParams) (RenameGroupResult, error) {
	name, err := validateName(params.Name)
	if err != nil {
		return RenameGroupResult{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return RenameGroupResult{}, err
	}
	queries := params.Database.Queries
	group, err := changeableGroup(ctx, queries, params.GroupID)
	if err != nil {
		return RenameGroupResult{}, err
	}
	row, err := queries.RenameGroup(ctx, db.RenameGroupParams{Name: name, ID: params.GroupID})
	switch {
	case sqlutil.IsUniqueConstraintErr(err):
		return RenameGroupResult{}, ErrGroupNameTaken
	case errors.Is(err, sql.ErrNoRows):
		return RenameGroupResult{}, ErrGroupNotFound
	case err != nil:
		return RenameGroupResult{}, err
	}
	oldRel, newRel := folderRelPath(group.Name), folderRelPath(name)
	result := RenameGroupResult{Group: groupFromRow(row), OldFolderPath: oldRel, FolderPath: newRel}
	if oldRel == newRel {
		return result, nil
	}
	if err := renameFolder(ctx, params, files, group.Name, name); err != nil {
		// Put the name back so the group and its folder still agree.
		if _, undoErr := queries.RenameGroup(context.WithoutCancel(ctx), db.RenameGroupParams{Name: group.Name, ID: params.GroupID}); undoErr != nil {
			slog.Error("groups: could not undo a rename whose folder did not move", "group", group.Name, "err", undoErr)
		}
		return RenameGroupResult{}, err
	}
	return result, nil
}

// DeleteGroupParams deletes a group.
type DeleteGroupParams struct {
	Database *db.DatabaseSqlc
	GroupID  int64
}

// DeleteGroupResult is empty: a delete either happens or returns an error.

// DeleteGroup deletes a group. Its memberships and the access it was granted
// go with it, so its members lose whatever only the group gave them. Its
// folder and everything in it stay: with the group's row gone the folder is
// admin-only, for an admin to hand to someone else or remove.
func DeleteGroup(ctx context.Context, params DeleteGroupParams) error {
	if _, err := changeableGroup(ctx, params.Database.Queries, params.GroupID); err != nil {
		return err
	}
	n, err := params.Database.Queries.DeleteGroup(ctx, params.GroupID)
	if err != nil {
		return err
	}
	if n == 0 {
		return ErrGroupNotFound
	}
	return nil
}

// GroupFeedReaders returns every account that sees a feed published to the
// group (#5175), and none when no feed is published to it. Read it before
// deleting the group: the deletion cascades the group off its feeds.
func GroupFeedReaders(ctx context.Context, database *db.DatabaseSqlc, groupID int64) ([]int64, error) {
	return database.Queries.ListGroupFeedAudience(ctx, groupID)
}

// AddMemberParams puts an account in a group.
type AddMemberParams struct {
	Database *db.DatabaseSqlc
	GroupID  int64
	UserID   int64
}

// AddMemberResult reports whether the account was not already a member.
type AddMemberResult struct {
	Added bool
}

// AddMember puts an active account in a group. Only an active account can
// join; a disabled one keeps the memberships it already has. Adding a member
// again is not an error. For an account that is missing, pending or disabled
// it returns authutil.ErrUserNotFound.
func AddMember(ctx context.Context, params AddMemberParams) (AddMemberResult, error) {
	queries := params.Database.Queries
	if _, err := changeableGroup(ctx, queries, params.GroupID); err != nil {
		return AddMemberResult{}, err
	}
	user, err := queries.GetUserByID(ctx, params.UserID)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && user.Status != authutil.StatusActive) {
		return AddMemberResult{}, authutil.ErrUserNotFound
	}
	if err != nil {
		return AddMemberResult{}, err
	}
	n, err := queries.AddGroupMember(ctx, db.AddGroupMemberParams{GroupID: params.GroupID, UserID: params.UserID})
	if err != nil {
		return AddMemberResult{}, err
	}
	return AddMemberResult{Added: n > 0}, nil
}

// RemoveMemberParams takes an account out of a group.
type RemoveMemberParams struct {
	Database *db.DatabaseSqlc
	GroupID  int64
	UserID   int64
}

// RemoveMemberResult is empty: a removal either happens or returns an error.

// RemoveMember takes an account out of a group, whatever its status.
func RemoveMember(ctx context.Context, params RemoveMemberParams) error {
	queries := params.Database.Queries
	if _, err := changeableGroup(ctx, queries, params.GroupID); err != nil {
		return err
	}
	n, err := queries.RemoveGroupMember(ctx, db.RemoveGroupMemberParams{GroupID: params.GroupID, UserID: params.UserID})
	if err != nil {
		return err
	}
	if n == 0 {
		return ErrNotMember
	}
	return nil
}

// RepairGroupFoldersParams is the Quark whose group folders are repaired.
type RepairGroupFoldersParams struct {
	Database *db.DatabaseSqlc
	// Files is the internal drive's files namespace, where group folders live.
	Files vfs.VFS
}

// RepairGroupFoldersResult names the groups that were given their folder.
type RepairGroupFoldersResult struct {
	Repaired []string
}

// RepairGroupFolders gives every group with no row of its own on
// groups/<name> write there, making the directory when it is missing (#2016).
// That covers the everyone group, whose folder nobody creates by hand, and
// every group made before groups had folders.
//
// Like authutil.RepairHomes it runs at startup and keys on the missing row,
// never the missing directory, so an existing folder is adopted and a second
// run does nothing. It also means a group's own row on its folder, removed by
// hand, comes back at the next restart; a lower level set there stays.
func RepairGroupFolders(ctx context.Context, params RepairGroupFoldersParams) (RepairGroupFoldersResult, error) {
	var result RepairGroupFoldersResult
	if params.Database == nil {
		return result, errors.New("database not initialized")
	}
	if params.Files == nil {
		return result, errors.New("files namespace not set")
	}
	groups, err := params.Database.Queries.ListGroupsMissingFolder(ctx)
	if err != nil {
		return result, fmt.Errorf("list the groups with no folder: %w", err)
	}
	for _, group := range groups {
		// A group named before names had to be one path segment keeps no
		// folder rather than being given one somewhere else in the tree.
		if validateFolderName(group.Name) != nil {
			slog.Warn("no group folder repaired: the name is not a folder name", "group", group.Name)
			continue
		}
		if _, err := authutil.MakeFolder(ctx, params.Files, folderRelPath(group.Name)); err != nil {
			return result, fmt.Errorf("create the folder of %q: %w", group.Name, err)
		}
		if err := grantFolder(ctx, params.Database.Queries, group.Name, group.ID); err != nil {
			return result, err
		}
		result.Repaired = append(result.Repaired, group.Name)
	}
	return result, nil
}

// maxNameRunes is the longest a group name may be, in characters.
const maxNameRunes = 64

// validateName trims a group name and returns ErrInvalidGroupName when what is
// left is empty, longer than maxNameRunes, not UTF-8, holds a control
// character, or is not one path segment.
func validateName(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" || !utf8.ValidString(name) || utf8.RuneCountInString(name) > maxNameRunes ||
		strings.ContainsFunc(name, unicode.IsControl) {
		return "", ErrInvalidGroupName
	}
	if err := validateFolderName(name); err != nil {
		return "", err
	}
	return name, nil
}

// validateFolderName returns ErrInvalidGroupName for a name that is not one
// path segment, so groups/<name> cannot climb out of groups/ or reach inside
// another folder. Names from before this rule may still be stored.
func validateFolderName(name string) error {
	if name == "" || name == "." || name == ".." || strings.ContainsAny(name, `/\`) {
		return ErrInvalidGroupName
	}
	return nil
}

// folderRelPath is a group's folder, groups/<name>, relative to the files
// directory. ListGroupsMissingFolder spells the same path in SQL.
func folderRelPath(name string) string {
	return path.Join(authutil.GroupsDirName, name)
}

// grantFolder gives a group write on its folder: one row, so membership alone
// decides who reaches it. Written straight to the table for the reason
// authutil.grantHome gives.
func grantFolder(ctx context.Context, queries db.Querier, name string, groupID int64) error {
	if err := queries.SetGroupPathAccess(ctx, db.SetGroupPathAccessParams{
		RelPath: folderRelPath(name),
		GroupID: sql.NullInt64{Int64: groupID, Valid: true},
		Level:   "write",
	}); err != nil {
		return fmt.Errorf("grant the folder of %q: %w", name, err)
	}
	return nil
}

// createFolder makes a group's folder in files and grants it. An existing
// folder is adopted; madeDir is the directory this call made, empty for an
// adopted one, so a caller whose transaction fails removes only that.
func createFolder(ctx context.Context, queries db.Querier, files vfs.VFS, name string, groupID int64) (madeDir string, err error) {
	// The name is validated, so it is one path segment.
	rel := folderRelPath(name)
	made, err := authutil.MakeFolder(ctx, files, rel)
	if err != nil {
		return "", fmt.Errorf("create the folder of %q: %w", name, err)
	}
	if made {
		madeDir = rel
	}
	if err := grantFolder(ctx, queries, name, groupID); err != nil {
		return madeDir, err
	}
	return madeDir, nil
}

// ensureFolderFree returns ErrGroupFolderTaken when something other than the
// group's own folder is already at newRel. On a case-insensitive disk a
// rename that only changes case finds its own folder there, which is fine:
// the parent then lists only the old spelling, where a case-sensitive disk
// holding both lists each.
func ensureFolderFree(ctx context.Context, files vfs.VFS, oldRel, newRel string) error {
	_, err := files.Stat(ctx, newRel)
	if errors.Is(err, vfs.ErrNotFound) {
		return nil
	}
	if err != nil {
		return err
	}
	if !strings.EqualFold(oldRel, newRel) {
		return ErrGroupFolderTaken
	}
	siblings, err := files.List(ctx, path.Dir(newRel), nil)
	if err != nil {
		return err
	}
	newName := path.Base(newRel)
	for _, sibling := range siblings {
		// The disk-backed namespace lists a folder as "name/" (#4043).
		if strings.TrimSuffix(sibling.Name, "/") == newName {
			return ErrGroupFolderTaken
		}
	}
	return nil
}

// renameFolder moves a group's folder from groups/<oldName> to
// groups/<newName> through the ordinary move, which carries the access rows,
// favorites and album items on it and publishes the move. A missing folder is
// made first, so rows still pointing at it move too. A name from before names
// had to be one path segment has no folder to move, so the group gets a new
// one instead.
func renameFolder(ctx context.Context, params RenameGroupParams, filesFS vfs.VFS, oldName, newName string) error {
	if validateFolderName(oldName) != nil {
		_, err := createFolder(ctx, params.Database.Queries, filesFS, newName, params.GroupID)
		return err
	}
	oldRel, newRel := folderRelPath(oldName), folderRelPath(newName)
	if err := ensureFolderFree(ctx, filesFS, oldRel, newRel); err != nil {
		return err
	}
	if err := filesFS.MkdirAll(ctx, oldRel); err != nil {
		return fmt.Errorf("create the folder of %q: %w", oldName, err)
	}
	if err := files.MoveFile(files.MoveFileParams{
		Ctx:         ctx,
		Registry:    params.Registry,
		EventBus:    params.EventBus,
		Database:    params.Database,
		OldFilePath: oldRel,
		NewFilePath: newRel,
	}); err != nil {
		return fmt.Errorf("move the folder of %q: %w", oldName, err)
	}
	return nil
}

// changeableGroup loads a group an admin may change: ErrGroupNotFound when
// there is none, ErrBuiltinGroup when it is everyone.
func changeableGroup(ctx context.Context, queries db.Querier, groupID int64) (db.Group, error) {
	group, err := queries.GetGroup(ctx, groupID)
	if errors.Is(err, sql.ErrNoRows) {
		return db.Group{}, ErrGroupNotFound
	}
	if err != nil {
		return db.Group{}, err
	}
	if group.Builtin != 0 {
		return db.Group{}, ErrBuiltinGroup
	}
	return group, nil
}

// groupFromRow is a group with no members yet. Members is never nil, so it
// serializes as [].
func groupFromRow(row db.Group) Group {
	return Group{ID: row.ID, Name: row.Name, Builtin: row.Builtin != 0, Members: []Member{}}
}

// AdminFeedReader returns the id of username's account when any feed is
// published, and 0 when none is: admins see every published feed, so
// promoting or demoting an account changes its feed list (#5175).
func AdminFeedReader(ctx context.Context, database *db.DatabaseSqlc, username string) (int64, error) {
	published, err := database.Queries.HasPublishedFeed(ctx)
	if err != nil || !published {
		return 0, err
	}
	user, err := database.Queries.GetUserByUsername(ctx, username)
	if err != nil {
		return 0, err
	}
	return user.ID, nil
}
