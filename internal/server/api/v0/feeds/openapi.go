package v0_feeds

import (
	"github.com/autobutler-org/quark/pkg/util/feedutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /feeds": {
		Summary:     "List the caller's feed subscriptions",
		Description: "Returns the caller's subscriptions, folders first, then by the caller's name or the publisher's title. Another account's subscriptions are not included. An account with none gets an empty list.",
		Tags:        []string{"feeds"},
		Response:    []feedutil.Feed{},
		Errors:      []int{401, 500},
	},
	"POST /feeds": {
		Summary:         "Subscribe to a feed",
		Description:     "Subscribes the caller to a feed. Without discover, url is the feed address and nothing is fetched. With discover, url is a site page: it is fetched and searched for a feed link. One link is subscribed to. Several links return 409 and the candidates, and store nothing; the caller subscribes to the chosen candidate with discover left false. The address must be http or https and must not resolve to a private, loopback or link-local range. A feed address can carry a private token, and no error repeats it. name is the caller's label and folder is the one folder they file it under. Publishes feed_changed to the caller's sessions.",
		Tags:            []string{"feeds"},
		Request:         addRequest{},
		RequestRequired: true,
		RequestDesc:     "The feed or site address",
		ResponseStatus:  201,
		Response:        feedutil.Feed{},
		Errors:          []int{400, 401, 409, 413, 500},
	},
	"DELETE /feeds/{id}": {
		Summary:     "Unsubscribe from a feed",
		Description: "Deletes one of the caller's subscriptions and the entries stored for it. Another account's id, or one that names nothing, is a 404, for an admin too, and deletes nothing. Publishes feed_changed with the subscription's id to the caller's sessions.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		ResponseStatus: 204,
		Errors:         []int{401, 404, 500},
	},
	"GET /feeds/{id}": {
		Summary:     "Get one of the caller's feed subscriptions",
		Description: "Returns one subscription of the caller's. Another account's id, or one that names nothing, is a 404, for an admin too.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		Response: feedutil.Feed{},
		Errors:   []int{401, 404, 500},
	},
	"PATCH /feeds/{id}": {
		Summary:     "Rename a feed or file it in a folder",
		Description: "Changes the caller's label, the folder they file the subscription under, or both. A missing field is left as it is. An empty name clears the label, so the publisher's title shows, and an empty folder takes the feed out of its folder. Another account's id, or one that names nothing, is a 404, for an admin too, and changes nothing. The feed URL is not changed. Publishes feed_changed to the caller's sessions.",
		Tags:        []string{"feeds"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Subscription id"},
		},
		Request:         updateRequest{},
		RequestRequired: true,
		RequestDesc:     "The label, the folder, or both",
		Response:        feedutil.Feed{},
		Errors:          []int{400, 401, 404, 413, 500},
	},
}
