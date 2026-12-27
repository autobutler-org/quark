package usersettingsutil

import (
	"fmt"
	"slices"
)

// MaxMutedChatChannels caps MutedChatChannels (#2427) and
// MentionsOnlyChatChannels (#5629), each on its own. It leaves room for ids of
// channels since deleted, which the app drops the next time it saves.
const MaxMutedChatChannels = 500

// validateChatChannelIDs reports more than MaxMutedChatChannels ids, an id
// that is not positive, or one listed twice. list names the list in the error.
func validateChatChannelIDs(list string, ids []int64) error {
	if len(ids) > MaxMutedChatChannels {
		return fmt.Errorf("%d %s chat channels, at most %d", len(ids), list, MaxMutedChatChannels)
	}
	for i, id := range ids {
		if id <= 0 {
			return fmt.Errorf("%s chat channel id %d is not a channel", list, id)
		}
		if slices.Contains(ids[:i], id) {
			return fmt.Errorf("%s chat channel %d is listed twice", list, id)
		}
	}
	return nil
}

// PushesChatChannel reports whether a new message in channel channelID may
// wake this account's phones through a push. Muted channels never do, and
// neither do mentions-only ones (#5629): the Quark cannot see whether the
// message mentions the account, so only an open app can alert for those.
func (s Settings) PushesChatChannel(channelID int64) bool {
	return !s.ChatDoNotDisturb &&
		!slices.Contains(s.MutedChatChannels, channelID) &&
		!slices.Contains(s.MentionsOnlyChatChannels, channelID)
}
