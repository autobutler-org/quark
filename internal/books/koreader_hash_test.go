package books

// cspell:ignore KOReader partialMD5

import (
	"bytes"
	"context"
	"crypto/md5"
	"encoding/hex"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestPartialMD5Vectors(t *testing.T) {
	t.Parallel()
	// Empty file: MD5 of empty byte stream.
	got, err := PartialMD5(bytes.NewReader(nil))
	if err != nil {
		t.Fatalf("PartialMD5(empty): %v", err)
	}
	if want := "d41d8cd98f00b204e9800998ecf8427e"; got != want {
		t.Fatalf("empty PartialMD5 = %q, want %q", got, want)
	}

	// Small file (< 1 KiB): equals full MD5 of the entire file.
	small := []byte("hello koreader partial md5")
	got, err = PartialMD5(bytes.NewReader(small))
	if err != nil {
		t.Fatalf("PartialMD5(small): %v", err)
	}
	sumSmall := md5.Sum(small)
	if want := hex.EncodeToString(sumSmall[:]); got != want {
		t.Fatalf("small PartialMD5 = %q, want %q", got, want)
	}

	// Exact 1 KiB file: reads offset 0 (1024 bytes), offset 1024 hits EOF.
	oneKiB := bytes.Repeat([]byte("A"), 1024)
	got, err = PartialMD5(bytes.NewReader(oneKiB))
	if err != nil {
		t.Fatalf("PartialMD5(1KiB): %v", err)
	}
	sum1K := md5.Sum(oneKiB)
	if want := hex.EncodeToString(sum1K[:]); got != want {
		t.Fatalf("1KiB PartialMD5 = %q, want %q", got, want)
	}

	// 20 KiB deterministic buffer: verify KOReader's exact sampled offsets
	// 0..1024, 1024..2048, 4096..5120, 16384..17408 (skipping bytes in between).
	buf := make([]byte, 20*1024)
	for i := range buf {
		buf[i] = byte((i*31 + 7) & 0xff)
	}
	h := md5.New()
	h.Write(buf[0:1024])
	h.Write(buf[1024:2048])
	h.Write(buf[4096:5120])
	h.Write(buf[16384:17408])
	want20K := hex.EncodeToString(h.Sum(nil))

	got, err = PartialMD5(bytes.NewReader(buf))
	if err != nil {
		t.Fatalf("PartialMD5(20KiB): %v", err)
	}
	if got != want20K {
		t.Fatalf("20KiB PartialMD5 = %q, want %q", got, want20K)
	}

	// Mutating unsampled bytes (e.g., offset 3000) leaves PartialMD5 unchanged.
	bufMut := append([]byte(nil), buf...)
	bufMut[3000] ^= 0xff
	gotMut, err := PartialMD5(bytes.NewReader(bufMut))
	if err != nil {
		t.Fatalf("PartialMD5(mutated): %v", err)
	}
	if gotMut != want20K {
		t.Fatalf("unsampled byte changed PartialMD5: got %q, want %q", gotMut, want20K)
	}

	// Mutating a sampled byte (e.g., offset 4096) changes PartialMD5.
	bufMut[4096] ^= 0xff
	gotSampledMut, err := PartialMD5(bytes.NewReader(bufMut))
	if err != nil {
		t.Fatalf("PartialMD5(sampled-mutated): %v", err)
	}
	if gotSampledMut == want20K {
		t.Fatal("mutating sampled offset 4096 did not change PartialMD5")
	}
}

func TestFilenameMD5(t *testing.T) {
	t.Parallel()
	sum := md5.Sum([]byte("Dune.epub"))
	want := hex.EncodeToString(sum[:])
	if got := FilenameMD5("Books/SciFi/Dune.epub"); got != want {
		t.Fatalf("FilenameMD5 = %q, want %q", got, want)
	}
	if got := FilenameMD5("Dune.epub"); got != want {
		t.Fatalf("FilenameMD5(root) = %q, want %q", got, want)
	}
	if got := FilenameMD5(""); got != "" {
		t.Fatalf("FilenameMD5(empty) = %q, want empty", got)
	}
}

func TestIndexAndMoveKOReaderHashes(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	mem := vfstest.NewMemVFS("files")

	epubBytes := bytes.Repeat([]byte("epub-content-"), 500)
	if err := mem.Write(ctx, "Books/Dune.epub", bytes.NewReader(epubBytes), vfs.WriteOptions{}); err != nil {
		t.Fatalf("write epub: %v", err)
	}
	if err := mem.Write(ctx, "Audiobooks/Dune.m4b", bytes.NewReader(bytes.Repeat([]byte("m4b"), 500)), vfs.WriteOptions{}); err != nil {
		t.Fatalf("write m4b: %v", err)
	}

	if _, err := IndexBook(ctx, database.Db, mem, "", "Books/Dune.epub"); err != nil {
		t.Fatalf("IndexBook(epub): %v", err)
	}
	if _, err := IndexBook(ctx, database.Db, mem, "", "Audiobooks/Dune.m4b"); err != nil {
		t.Fatalf("IndexBook(m4b): %v", err)
	}

	wantPartial, err := PartialMD5(bytes.NewReader(epubBytes))
	if err != nil {
		t.Fatal(err)
	}
	serialsJSON := db.MarshalStringList([]string{""})

	// Lookup by koreader_hash finds the EPUB.
	byHash, err := database.Queries.ListBooksByKOReaderHash(ctx, db.ListBooksByKOReaderHashParams{
		KoreaderHash: wantPartial,
		Serials:      serialsJSON,
	})
	if err != nil {
		t.Fatalf("ListBooksByKOReaderHash: %v", err)
	}
	if len(byHash) != 1 || byHash[0].RelPath != "Books/Dune.epub" || byHash[0].FilenameMd5 != FilenameMD5("Books/Dune.epub") {
		t.Fatalf("byHash = %+v", byHash)
	}

	// Audiobooks leave koreader_hash and filename_md5 empty.
	byAudioName, err := database.Queries.ListBooksByFilenameMD5(ctx, db.ListBooksByFilenameMD5Params{
		FilenameMd5: FilenameMD5("Audiobooks/Dune.m4b"),
		Serials:     serialsJSON,
	})
	if err != nil {
		t.Fatalf("ListBooksByFilenameMD5(audio): %v", err)
	}
	if len(byAudioName) != 0 {
		t.Fatalf("expected audiobook excluded from filename_md5 index, got %+v", byAudioName)
	}

	// MovePath updates filename_md5 on rename while preserving koreader_hash.
	if _, err := MovePath(ctx, database.Db, "", "Books/Dune.epub", "Books/Renamed.epub"); err != nil {
		t.Fatalf("MovePath: %v", err)
	}
	byOldName, err := database.Queries.ListBooksByFilenameMD5(ctx, db.ListBooksByFilenameMD5Params{
		FilenameMd5: FilenameMD5("Dune.epub"),
		Serials:     serialsJSON,
	})
	if err != nil || len(byOldName) != 0 {
		t.Fatalf("old filename_md5 still matched: %+v, err=%v", byOldName, err)
	}
	byNewName, err := database.Queries.ListBooksByFilenameMD5(ctx, db.ListBooksByFilenameMD5Params{
		FilenameMd5: FilenameMD5("Renamed.epub"),
		Serials:     serialsJSON,
	})
	if err != nil || len(byNewName) != 1 || byNewName[0].KoreaderHash != wantPartial || byNewName[0].RelPath != "Books/Renamed.epub" {
		t.Fatalf("new filename_md5 lookup = %+v, err=%v", byNewName, err)
	}
}
