package v0_access

import (
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"DELETE /access": {
		Summary:         "Stop sharing a file or folder",
		Description:     "Removes one account's or group's grant on exactly this path and returns the path's grants as they now stand. Only an owner of the path or an admin may. Access a parent folder gives is removed on that folder instead. A non-admin can't remove their own owner row on the path; another owner or an admin may remove the last one. Publishes access_changed for the path.",
		Tags:            []string{"access"},
		Request:         revokeAccessBody{},
		RequestRequired: true,
		RequestDesc:     "The path and one account or group",
		Response:        accessutil.GrantsResult{},
		Errors:          []int{400, 401, 403, 404, 409, 500},
	},
	"GET /access": {
		Summary:     "List who can reach a file or folder",
		Description: "Returns the grants on a path, then one inherited grant per account or group for the highest level a parent folder gives it; a grant whose from is not relPath is inherited and is changed on that folder. Only an owner of the path, directly or through a parent folder, or an admin may see them. canManage and canGrantOwner are true in every answer.",
		Tags:        []string{"access"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial; empty is the internal device"},
			{Name: "relPath", In: "query", Required: true, Description: "Path on the device"},
		},
		Response: accessutil.GrantsResult{},
		Errors:   []int{400, 401, 403, 404, 500},
	},
	"PUT /access": {
		Summary:         "Share a file or folder",
		Description:     "Grants one active account or existing group read, write or owner on a path, replacing the level it had there, and returns the path's grants as they now stand. Only an owner of the path or an admin may share it. A non-admin can't change their own owner row on the path. Nobody, admins included, may share the users or groups folder itself on the internal device. Publishes access_changed for the path.",
		Tags:            []string{"access"},
		Request:         setAccessBody{},
		RequestRequired: true,
		RequestDesc:     "The path, one account or group, and the level",
		Response:        accessutil.GrantsResult{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"GET /access/mine": {
		Summary:     "List what has been shared with you",
		Description: "Returns the root of each ad-hoc share the signed-in account holds, with the account or group that owns it, for the file browser's Shared with me shortcut. Left out are their own home and its contents, which My files opens; every group folder and its contents, which Groups opens; the users and groups folders themselves; the device root; the trash; and a grant inside another grant. An admin bypasses the access table, so their answer is empty and they reach everything through All files.",
		Tags:        []string{"access"},
		Response:    accessutil.ListSharedWithMeResult{},
		Errors:      []int{401, 500},
	},
	"GET /access/principals": {
		Summary:     "List who a file or folder can be shared with",
		Description: "Returns every active account by username and every group, the built-in everyone group first. Any signed-in account may ask, so each account carries only its id and username.",
		Tags:        []string{"access"},
		Response:    accessutil.ListPrincipalsResult{},
		Errors:      []int{401, 500},
	},
}
