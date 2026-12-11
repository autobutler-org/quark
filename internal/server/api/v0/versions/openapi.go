package v0_versions

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /versions": {
		Summary:     "List a file's versions",
		Description: "List the snapshots in a file's version history, newest first. A file with no history has none. Needs read access on the file.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the file"},
		},
		Response: ListVersionsJSON{},
		Errors:   []int{400, 404, 500},
	},
	"POST /versions": {
		Summary:         "Snapshot a file",
		Description:     "Copy a file's current content into its version history. A named version needs a label of up to 100 characters; an auto version within 10 minutes of the file's last one is skipped. Content identical to the newest version is not copied again: the answer names that version with created false, and naming it labels it. Needs write access on the file.",
		Tags:            []string{"versions"},
		Request:         createVersionRequest{},
		RequestRequired: true,
		RequestDesc:     "File and label",
		Response:        SnapshotJSON{},
		Errors:          []int{400, 403, 404, 413, 500},
	},
	"DELETE /versions/{id}": {
		Summary:     "Delete a named version",
		Description: "Delete a named version from a file's history. Auto versions are removed by retention only. Needs write access on the file.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Version id"},
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the file"},
		},
		ResponseDesc: "Ok",
		Errors:       []int{400, 403, 404, 500},
	},
	"GET /versions/{id}/content": {
		Summary:     "Download a version",
		Description: "Stream one version's content, typed by the file's extension. Needs read access on the file.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Version id"},
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the file"},
		},
		ResponseDesc: "The version's content",
		ResponseType: "application/octet-stream",
		Errors:       []int{400, 404, 500},
	},
	"POST /versions/{id}/restore": {
		Summary:     "Restore a version",
		Description: "Put a version's content back in the file. The file's current content is snapshotted first, labeled \"Before restore\", so restoring that snapshot undoes this. The file is replaced atomically, and an upload event announces it. Needs write access on the file.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Version id"},
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the file"},
		},
		Response: RestoreJSON{},
		Errors:   []int{400, 403, 404, 500},
	},
}
