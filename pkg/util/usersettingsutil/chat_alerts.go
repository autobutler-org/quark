package usersettingsutil

import (
	"fmt"
	"slices"
)

// MaxMutedChatChannels caps MutedChatChannels (#2427). It leaves room for ids
// of channels since deleted, which the app drops the next time it saves.
const MaxMutedChatChannels = 500

// validateMutedChatChannels reports more than MaxMutedChatChannels ids, an id
// that is not positive, or one listed twice.
func validateMutedChatChannels(ids []int64) error {
	if len(ids) > MaxMutedChatChannels {
		return fmt.Errorf("%d muted chat channels, at most %d", len(ids), MaxMutedChatChannels)
	}
	for i, id := range ids {
		if id <= 0 {
			return fmt.Errorf("muted chat channel id %d is not a channel", id)
		}
		if slices.Contains(ids[:i], id) {
			return fmt.Errorf("muted chat channel %d is listed twice", id)
		}
	}
	return nil
}
