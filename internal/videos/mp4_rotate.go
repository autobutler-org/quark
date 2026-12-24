// cspell:ignore isobmff tkhd moov trak traks mdia hdlr vide mdat ftyp styp pnot pdin

package videos

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"slices"
)

// ErrCannotRotate is returned when a video's container does not carry a
// patchable ISOBMFF video track header (tkhd) matrix, such as Matroska, WebM,
// MPEG-TS, audio-only clips, or a track with an unrecognized display matrix.
var ErrCannotRotate = errors.New("this video's container does not support lossless rotation")

// Fixed-point units for the ISOBMFF tkhd transformation matrix
// (ISO/IEC 14496-12 §8.3.2).
const (
	tkhdOne16 = 1 << 16 // 1.0 in 16.16 fixed-point
	tkhdOne30 = 1 << 30 // 1.0 in 2.30 fixed-point

	tkhdMatrixBytes = 36
	rotateCopyBuf   = 32 * 1024
)

// isobmffStartBoxes matches sprocket's top-level ISOBMFF box whitelist so
// non-MP4 files are rejected before walking boxes.
var isobmffStartBoxes = map[string]bool{
	"ftyp": true, "styp": true, "moov": true, "mdat": true,
	"free": true, "skip": true, "wide": true, "pnot": true, "pdin": true,
}

type tkhdPatch struct {
	offset int64
	matrix [tkhdMatrixBytes]byte
}

// CanBakeRotation reports whether src is an ISOBMFF video whose video track
// display matrix (tkhd) can be patched in-place during a streaming copy.
func CanBakeRotation(src Source) bool {
	patches, err := findVideoTkhdPatches(src, 0)
	return err == nil && len(patches) > 0
}

// RotateStream copies src into dst while applying a clockwise quarter-turn
// deltaCW (0, 90, 180, or 270 degrees) to every video track's ISOBMFF tkhd
// transformation matrix.
//
// No frames are decoded or re-encoded (#2378), no box sizes change (so chunk
// offsets remain valid), and memory use stays bounded to a 32 KiB streaming
// buffer. It stops with ctx's error when ctx is canceled and reports progress
// in [0, 1] through onProgress when non-nil.
func RotateStream(ctx context.Context, src Source, dst io.Writer, deltaCW int, onProgress func(float64)) error {
	if !validQuarterTurn(deltaCW) {
		return fmt.Errorf("invalid rotation delta %d: must be 0, 90, 180, or 270", deltaCW)
	}
	var patches []tkhdPatch
	if deltaCW != 0 {
		var err error
		patches, err = findVideoTkhdPatches(src, deltaCW)
		if err != nil {
			return err
		}
	}
	return streamPatched(ctx, src, dst, patches, onProgress)
}

// CopyStream copies src into dst verbatim with bounded memory, context
// cancellation, and progress reporting.
func CopyStream(ctx context.Context, src Source, dst io.Writer, onProgress func(float64)) error {
	return streamPatched(ctx, src, dst, nil, onProgress)
}

func streamPatched(ctx context.Context, src Source, dst io.Writer, patches []tkhdPatch, onProgress func(float64)) error {
	pw := &progressWriter{ctx: ctx, w: dst, total: src.Size, onProgress: onProgress}
	buf := make([]byte, rotateCopyBuf)
	var pos int64
	for _, p := range patches {
		if p.offset > pos {
			if _, err := io.CopyBuffer(pw, io.NewSectionReader(src.File, pos, p.offset-pos), buf); err != nil {
				return err
			}
		}
		if _, err := pw.Write(p.matrix[:]); err != nil {
			return err
		}
		pos = p.offset + tkhdMatrixBytes
	}
	if pos < src.Size {
		if _, err := io.CopyBuffer(pw, io.NewSectionReader(src.File, pos, src.Size-pos), buf); err != nil {
			return err
		}
	}
	return nil
}

func validQuarterTurn(deg int) bool {
	return deg == 0 || deg == 90 || deg == 180 || deg == 270
}

func findVideoTkhdPatches(src Source, deltaCW int) ([]tkhdPatch, error) {
	if src.Size < 8 {
		return nil, fmt.Errorf("%w: file too short", ErrCannotRotate)
	}
	var head [8]byte
	if _, err := src.File.ReadAt(head[:], 0); err != nil {
		return nil, err
	}
	if !isobmffStartBoxes[string(head[4:8])] {
		return nil, fmt.Errorf("%w: container starts with %q", ErrCannotRotate, string(head[4:8]))
	}

	r := &inspectReader{
		src:       src.File,
		size:      src.Size,
		budget:    maxInspectReadBytes,
		maxVisits: maxInspectElements,
	}
	moov, ok, err := r.childBox(inspectBox{start: 0, end: src.Size}, "moov")
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrCannotRotate, err)
	}
	if !ok {
		return nil, fmt.Errorf("%w: no moov box", ErrCannotRotate)
	}

	var patches []tkhdPatch
	var walkErr error
	traks := 0
	err = r.eachBox(moov.start, moov.end, func(b inspectBox) bool {
		if b.name != "trak" {
			return true
		}
		if traks >= maxInspectTraks {
			return true
		}
		traks++
		if r.mp4TrakHandler(b) != "vide" {
			return true
		}
		patch, pErr := r.videoTkhdPatch(b, deltaCW)
		if pErr != nil {
			walkErr = pErr
			return false
		}
		patches = append(patches, patch)
		return true
	})
	if walkErr != nil {
		return nil, walkErr
	}
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrCannotRotate, err)
	}
	if len(patches) == 0 {
		return nil, fmt.Errorf("%w: no video track", ErrCannotRotate)
	}
	slices.SortFunc(patches, func(a, b tkhdPatch) int {
		switch {
		case a.offset < b.offset:
			return -1
		case a.offset > b.offset:
			return 1
		default:
			return 0
		}
	})
	for i := 1; i < len(patches); i++ {
		if patches[i].offset < patches[i-1].offset+tkhdMatrixBytes {
			return nil, fmt.Errorf("%w: overlapping tkhd matrices", ErrCannotRotate)
		}
	}
	return patches, nil
}

func (r *inspectReader) videoTkhdPatch(trak inspectBox, deltaCW int) (tkhdPatch, error) {
	tkhd, ok, err := r.childBox(trak, "tkhd")
	if err != nil {
		return tkhdPatch{}, fmt.Errorf("%w: %w", ErrCannotRotate, err)
	}
	if !ok || tkhd.end-tkhd.start < 4 {
		return tkhdPatch{}, fmt.Errorf("%w: missing tkhd box", ErrCannotRotate)
	}
	verBytes, err := r.read(tkhd.start, 1)
	if err != nil {
		return tkhdPatch{}, fmt.Errorf("%w: %w", ErrCannotRotate, err)
	}
	var head int64
	switch verBytes[0] {
	case 0:
		head = 20
	case 1:
		head = 32
	default:
		return tkhdPatch{}, fmt.Errorf("%w: unsupported tkhd version %d", ErrCannotRotate, verBytes[0])
	}
	// FullBox header (4) + versioned header (head) + reserved/layer/group/volume (16)
	// + matrix (36) + width/height (8).
	const tail = 16 + tkhdMatrixBytes + 8
	if tkhd.end-tkhd.start < 4+head+tail {
		return tkhdPatch{}, fmt.Errorf("%w: truncated tkhd box", ErrCannotRotate)
	}
	matrixOff := tkhd.start + 4 + head + 16
	raw, err := r.read(matrixOff, tkhdMatrixBytes)
	if err != nil {
		return tkhdPatch{}, fmt.Errorf("%w: %w", ErrCannotRotate, err)
	}
	var m [9]int32
	for i := range m {
		m[i] = int32(binary.BigEndian.Uint32(raw[i*4:]))
	}
	curCW, known := tkhdClockwiseRotation(m)
	if !known {
		return tkhdPatch{}, fmt.Errorf("%w: unsupported tkhd display matrix", ErrCannotRotate)
	}
	newCW := (curCW + deltaCW) % 360
	return tkhdPatch{
		offset: matrixOff,
		matrix: encodeTkhdMatrix(tkhdMatrixForClockwise(newCW)),
	}, nil
}

func tkhdClockwiseRotation(m [9]int32) (int, bool) {
	a, b, c, d := m[0], m[1], m[3], m[4]
	switch {
	case a == tkhdOne16 && b == 0 && c == 0 && d == tkhdOne16:
		return 0, true
	case a == 0 && b == tkhdOne16 && c == -tkhdOne16 && d == 0:
		return 90, true
	case a == -tkhdOne16 && b == 0 && c == 0 && d == -tkhdOne16:
		return 180, true
	case a == 0 && b == -tkhdOne16 && c == tkhdOne16 && d == 0:
		return 270, true
	default:
		return 0, false
	}
}

func tkhdMatrixForClockwise(cw int) [9]int32 {
	switch cw % 360 {
	case 90:
		return [9]int32{0, tkhdOne16, 0, -tkhdOne16, 0, 0, 0, 0, tkhdOne30}
	case 180:
		return [9]int32{-tkhdOne16, 0, 0, 0, -tkhdOne16, 0, 0, 0, tkhdOne30}
	case 270:
		return [9]int32{0, -tkhdOne16, 0, tkhdOne16, 0, 0, 0, 0, tkhdOne30}
	default:
		return [9]int32{tkhdOne16, 0, 0, 0, tkhdOne16, 0, 0, 0, tkhdOne30}
	}
}

func encodeTkhdMatrix(m [9]int32) [tkhdMatrixBytes]byte {
	var out [tkhdMatrixBytes]byte
	for i, v := range m {
		binary.BigEndian.PutUint32(out[i*4:], uint32(v))
	}
	return out
}
