// Package mtxutil decodes MicroType Express (MTX), the font compression
// PowerPoint and Google Slides use for the fonts they embed in a deck, back
// into the TrueType font it was made from.
//
// The format is the W3C member submission "MicroType Express (MTX) Font
// Format" (https://www.w3.org/Submission/MTX/): three LZCOMP-compressed
// blocks holding a font in Compact Table Format (CTF), whose glyph outlines,
// glyph push data and glyph instructions are stored apart and whose 'loca',
// 'cvt ', 'hdmx' and 'VDMX' tables are re-encoded.
//
// The input is untrusted. Decode never trusts a declared size: every block,
// table and the font it builds is held to a caller's limit, and malformed
// input is an error, never a panic.
package mtxutil

// cspell:ignore hdmx loca LZCOMP mtxutil Sfnt VDMX

import (
	"errors"
	"fmt"
)

// ErrMalformed is returned, wrapped, for input that is not a well-formed MTX
// font.
var ErrMalformed = errors.New("mtxutil: malformed MicroType Express font")

// ErrTooLarge is returned when the font, or any block of it, would decode to
// more than the caller's limit.
var ErrTooLarge = errors.New("mtxutil: MicroType Express font decodes past the size limit")

func malformed(why string) error {
	return fmt.Errorf("%w: %s", ErrMalformed, why)
}

// mtxHeaderBytes is the MTX header: a version byte, then the copy limit and
// the offsets of the second and third blocks, each three bytes.
const mtxHeaderBytes = 10

// mtxVersion is the only version the submission defines.
const mtxVersion = 3

// Decode decompresses an MTX font, data, into the TrueType font it encodes.
// Neither the font nor the blocks it is built from may exceed limit bytes,
// together.
func Decode(data []byte, limit int) ([]byte, error) {
	if len(data) < mtxHeaderBytes || data[0] != mtxVersion {
		return nil, malformed("not an MTX header")
	}
	u24 := func(b []byte) int { return int(b[0])<<16 | int(b[1])<<8 | int(b[2]) }
	offset2, offset3 := u24(data[4:7]), u24(data[7:10])
	if offset2 < mtxHeaderBytes || offset3 < offset2 || offset3 > len(data) {
		return nil, malformed("block offsets out of order")
	}
	budget := limit
	var blocks [3][]byte
	for i, span := range [3][2]int{{mtxHeaderBytes, offset2}, {offset2, offset3}, {offset3, len(data)}} {
		block, err := lzDecode(data[span[0]:span[1]], budget)
		if err != nil {
			return nil, err
		}
		budget -= len(block)
		blocks[i] = block
	}
	return buildSfnt(blocks[0], blocks[1], blocks[2], limit)
}
