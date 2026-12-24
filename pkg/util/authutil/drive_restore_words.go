package authutil

import "strings"

// WordsFromBytes maps each byte to its word in the 256-word list, so 16 random
// bytes make a 16-word phrase of 128 bits. The Backup Key that opens a backup
// drive on a replacement Quark is one (docs/design/backup-drive-restore.md).
func WordsFromBytes(raw []byte) []string {
	words := make([]string, len(raw))
	for i, b := range raw {
		words[i] = wordlist[b]
	}
	return words
}

// BytesFromWords is the inverse of [WordsFromBytes]: it trims and lowercases
// each word and reports false when one is not in the list.
func BytesFromWords(words []string) ([]byte, bool) {
	raw := make([]byte, len(words))
	for i, word := range words {
		index, ok := wordIndex[strings.ToLower(strings.TrimSpace(word))]
		if !ok {
			return nil, false
		}
		raw[i] = index
	}
	return raw, true
}

// wordIndex is each word's position in the list, which is the byte it stands
// for.
var wordIndex = func() map[string]byte {
	index := make(map[string]byte, len(wordlist))
	for i, word := range wordlist {
		index[word] = byte(i)
	}
	return index
}()
