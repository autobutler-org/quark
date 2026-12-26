package audit

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"github.com/autobutler-org/quark/internal/db"
)

// View is one of the two ways the log is read (#5448).
type View int

const (
	// ViewAccount is an account reading what was done to it.
	ViewAccount View = iota
	// ViewHousehold is an admin reading every account's events.
	ViewHousehold
)

// NoticeWindow is how far back an event still raises a bell notice. An older
// one stays in the log and is no longer news.
const NoticeWindow = 30 * 24 * time.Hour

// The categories an admin filters the log by, each a group of actions.
const (
	CategoryAccounts = "accounts"
	CategorySecurity = "security"
	CategorySharing  = "sharing"
)

var categoryActions = map[string][]string{
	CategoryAccounts: {
		ActionAccountCreated, ActionAccountApproved, ActionAccountDenied, ActionAccountPromotedAdmin,
		ActionAccountDemotedAdmin, ActionAccountDisabled, ActionAccountEnabled, ActionAccountDeleted,
		ActionAccountAppsChanged, ActionGroupMemberAdded, ActionGroupMemberRemoved,
	},
	CategorySecurity: {ActionPasswordChanged, ActionRecoveryCompleted, ActionRecoveryKeyRotated},
	CategorySharing:  {ActionPathAccessAdminChanged, ActionShareLinkAdminRevoked},
}

// CategoryActions returns the actions in a category, and whether there is
// such a category.
func CategoryActions(category string) ([]string, bool) {
	actions, ok := categoryActions[category]
	return actions, ok
}

// accountNoticeActions are the actions the account they were done to gets a
// bell notice for.
var accountNoticeActions = []string{
	ActionAccountPromotedAdmin, ActionAccountDemotedAdmin, ActionAccountDisabled, ActionAccountEnabled,
	ActionPasswordChanged, ActionRecoveryCompleted, ActionRecoveryKeyRotated,
	ActionPathAccessAdminChanged, ActionShareLinkAdminRevoked,
}

// ownNoticeActions are the ones of accountNoticeActions that raise a notice
// even when the account did them itself: a change to how it signs in, which
// someone else holding its session or its recovery phrase could have made.
var ownNoticeActions = []string{ActionPasswordChanged, ActionRecoveryCompleted, ActionRecoveryKeyRotated}

// householdNoticeActions are the actions every other admin gets a bell
// notice for: who runs the Quark changed, or an account was shut out.
var householdNoticeActions = []string{
	ActionAccountPromotedAdmin, ActionAccountDemotedAdmin, ActionAccountDisabled, ActionAccountDeleted,
}

// Unseen is the events an account has not looked at yet that are worth a
// bell notice.
type Unseen struct {
	// Count is how many there are. Zero leaves the rest empty.
	Count int64
	// Action, Actor and Target are the newest one's: what was done, the
	// username of who did it, and of the account it was done to.
	Action string
	Actor  string
	Target string
}

// UnseenNotice returns the events worth a bell notice that an account has
// not looked at in a view, no older than NoticeWindow as of now.
//
// In ViewAccount they are the events done to the account: its role, being
// turned off or on, an admin changing its sharing or removing its link, and
// any change to how it signs in. What it did itself counts only for that
// last group. In ViewHousehold they are what another admin did to another
// account that changes who runs the Quark or shuts an account out.
func UnseenNotice(ctx context.Context, queries db.Querier, userID int64, view View, now time.Time) (Unseen, error) {
	since := now.UTC().Add(-NoticeWindow)
	var unseen Unseen
	var err error
	if view == ViewHousehold {
		var row db.NewestUnseenHouseholdActivityRow
		row, err = queries.NewestUnseenHouseholdActivity(ctx, db.NewestUnseenHouseholdActivityParams{
			UserID: userID, Since: since, Actions: db.MarshalStringList(householdNoticeActions),
		})
		unseen = Unseen{Count: row.Unseen, Action: row.Action, Actor: row.ActorUsername, Target: row.TargetUsername}
	} else {
		var row db.NewestUnseenAccountActivityRow
		row, err = queries.NewestUnseenAccountActivity(ctx, db.NewestUnseenAccountActivityParams{
			UserID: userID, Since: since,
			Actions:    db.MarshalStringList(accountNoticeActions),
			OwnActions: db.MarshalStringList(ownNoticeActions),
		})
		unseen = Unseen{Count: row.Unseen, Action: row.Action, Actor: row.ActorUsername}
	}
	if errors.Is(err, sql.ErrNoRows) {
		return Unseen{}, nil
	}
	if err != nil {
		return Unseen{}, fmt.Errorf("count unseen audit events: %w", err)
	}
	return unseen, nil
}

// MarkSeen records that an account has looked at a view up to an event, so
// UnseenNotice counts only what came after. It never moves back, and an id
// past the newest event counts as the newest.
func MarkSeen(ctx context.Context, queries db.Querier, userID int64, view View, eventID int64) error {
	var err error
	if view == ViewHousehold {
		err = queries.MarkHouseholdActivitySeen(ctx, db.MarkHouseholdActivitySeenParams{UserID: userID, EventID: eventID})
	} else {
		err = queries.MarkAccountActivitySeen(ctx, db.MarkAccountActivitySeenParams{UserID: userID, EventID: eventID})
	}
	if err != nil {
		return fmt.Errorf("mark audit events seen: %w", err)
	}
	return nil
}
