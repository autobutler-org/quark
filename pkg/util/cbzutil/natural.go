package cbzutil

// cspell:ignore cbzutil

import (
	"cmp"
	"strings"
	"unicode"
	"unicode/utf8"
)

// CompareNaturalPaths compares two slash-separated archive paths naturally,
// segment by segment, so "ch1/page2.jpg" sorts before "ch1/page10.jpg" and
// "ch2/page1.jpg".
func CompareNaturalPaths(a, b string) int {
	return compareNaturalPaths(a, b)
}

// compareNaturalPaths compares two slash-separated archive paths naturally,
// segment by segment, so "ch1/page2.jpg" sorts before "ch1/page10.jpg" and
// "ch2/page1.jpg".
func compareNaturalPaths(a, b string) int {
	aParts := strings.Split(a, "/")
	bParts := strings.Split(b, "/")
	n := min(len(aParts), len(bParts))
	for i := range n {
		if d := compareNatural(aParts[i], bParts[i]); d != 0 {
			return d
		}
	}
	if d := cmp.Compare(len(aParts), len(bParts)); d != 0 {
		return d
	}
	return cmp.Compare(a, b)
}

// compareNatural compares two strings in case-insensitive natural order:
// contiguous ASCII digit runs are compared by numeric value without integer
// overflow, breaking ties deterministically by raw string order.
func compareNatural(a, b string) int {
	ia, ib := 0, 0
	for ia < len(a) && ib < len(b) {
		if isDigit(a[ia]) && isDigit(b[ib]) {
			ea := scanDigits(a, ia)
			eb := scanDigits(b, ib)
			if d := compareDigitRuns(a[ia:ea], b[ib:eb]); d != 0 {
				return d
			}
			ia, ib = ea, eb
			continue
		}
		ra, sa := utf8.DecodeRuneInString(a[ia:])
		rb, sb := utf8.DecodeRuneInString(b[ib:])
		la, lb := unicode.ToLower(ra), unicode.ToLower(rb)
		if la != lb {
			return cmp.Compare(la, lb)
		}
		ia += sa
		ib += sb
	}
	if ia < len(a) {
		return 1
	}
	if ib < len(b) {
		return -1
	}
	return cmp.Compare(a, b)
}

func isDigit(c byte) bool { return c >= '0' && c <= '9' }

func scanDigits(s string, i int) int {
	for i < len(s) && isDigit(s[i]) {
		i++
	}
	return i
}

// compareDigitRuns compares two non-empty ASCII digit runs numerically by
// stripping leading zeros, comparing remaining length first, and then
// comparing digits lexicographically.
func compareDigitRuns(a, b string) int {
	na := strings.TrimLeft(a, "0")
	nb := strings.TrimLeft(b, "0")
	if len(na) != len(nb) {
		return cmp.Compare(len(na), len(nb))
	}
	return cmp.Compare(na, nb)
}
