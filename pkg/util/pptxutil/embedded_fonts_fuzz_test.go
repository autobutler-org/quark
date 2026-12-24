package pptxutil

// cspell:ignore fntdata odttf sfnt OTTO mtxutil Roboto

import (
	"bytes"
	"io"
	"os"
	"testing"
)

// FuzzOpenFont exercises raw sfnt, ECMA-376 GUID-XOR obfuscated (ODTTF),
// plain/XOR EOT, and EOT+MTX font parsing against untrusted bytes to ensure
// bounded memory, valid output, and zero panics.
func FuzzOpenFont(f *testing.F) {
	const fuzzLimit = 1 << 20
	const fuzzCompressed = 512 << 10
	guidKey, _ := parseFontGUID("{001B70DC-AA60-4AD5-90EC-18A0948E1EAE}")

	f.Add(false, []byte(nil), []byte{})
	f.Add(false, []byte(nil), makeValidTTF(0x0000))
	f.Add(false, []byte(nil), makeValidTTF(0x0002))
	f.Add(false, []byte(nil), makeValidOTF(0x0008, "CFF "))
	f.Add(false, []byte(nil), wrapEOT(makeValidTTF(0x0000), 0x0000, 0))
	f.Add(false, []byte(nil), wrapEOT(makeValidTTF(0x0008), 0x0008, eotFlagXOREncrypt))
	f.Add(true, guidKey[:], obfuscateODTTF(f, makeValidTTF(0x0000), "{001B70DC-AA60-4AD5-90EC-18A0948E1EAE}"))

	if roboto, err := os.ReadFile("../mtxutil/testdata/Roboto-Regular-latin.ttf"); err == nil {
		f.Add(false, []byte(nil), roboto)
		f.Add(true, guidKey[:], obfuscateODTTF(f, roboto, "{001B70DC-AA60-4AD5-90EC-18A0948E1EAE}"))
	}
	if mtxPart, err := os.ReadFile("../mtxutil/testdata/Roboto-Regular.fntdata"); err == nil {
		f.Add(false, []byte(nil), mtxPart)
	}

	f.Fuzz(func(t *testing.T, obfuscated bool, rawKey, data []byte) {
		var key [16]byte
		copy(key[:], rawKey)
		openStream := func() (io.Reader, error) {
			return io.LimitReader(bytes.NewReader(data), fuzzLimit), nil
		}
		opts := fontOpenOptions{
			obfuscated:         obfuscated,
			key:                key,
			maxBytes:           fuzzLimit,
			maxCompressedBytes: fuzzCompressed,
			maxHeadBytes:       maxFontHeadBytes,
		}
		r, ext, fate, err := openFont(openStream, opts)
		if fate != fontStored {
			return
		}
		if err != nil {
			t.Fatalf("fate=fontStored with err=%v", err)
		}
		if ext != "ttf" && ext != "otf" {
			t.Fatalf("unexpected extension %q", ext)
		}
		out, err := io.ReadAll(io.LimitReader(r, fuzzLimit+1))
		if err != nil {
			t.Fatalf("drain returned font: %v", err)
		}
		if len(out) > fuzzLimit {
			t.Fatalf("returned font length %d exceeds fuzzLimit %d", len(out), fuzzLimit)
		}
		if len(out) < sfntTableDirBytes || !isSfnt(out) {
			t.Fatalf("returned font does not start with sfnt magic (len=%d)", len(out))
		}
	})
}
