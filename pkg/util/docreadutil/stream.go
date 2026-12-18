package docreadutil

import (
	"context"
	"errors"
	"io"
)

// StreamParams configures a direct NDJSON block stream written by [WriteStream].
type StreamParams struct {
	// Ctx ends the stream early when it is done; nil never does.
	Ctx context.Context
	// Format is the format name recorded on the stream's meta line.
	Format Format
	// Title is the optional title recorded on the stream's meta line.
	Title string
	// Out receives the NDJSON block stream.
	Out io.Writer
	// Limits bounds the blocks and output bytes written; zero takes the
	// package defaults.
	Limits Limits
}

// Stream writes top-level blocks to an NDJSON stream while enforcing
// [Limits.MaxBlocks] and [Limits.MaxOutputBytes] and tallying counts.
type Stream struct {
	e *emitter
}

// Write emits one top-level block to the stream. When an output limit is
// reached, it returns [ErrTruncated] so the caller can stop reading cleanly.
func (s *Stream) Write(b Block) error {
	if err := s.e.admit(); err != nil {
		return err
	}
	var size int
	for _, r := range b.Runs {
		size += len(r.Text)
	}
	if err := s.e.charge(size); err != nil {
		return err
	}
	s.e.tally(&b)
	return s.e.write(b)
}

// ErrTruncated reports that a [Stream] stopped because an output limit was
// reached; [WriteStream] turns it into [ConvertResult.Truncated] rather than
// returning an error.
var ErrTruncated = errTruncated

// WriteStream writes an NDJSON block stream by calling emit with a [Stream].
// It writes the meta line before the first block (or before end for an empty
// stream) and always finishes with the end line unless emit returns an error
// other than [ErrTruncated].
func WriteStream(params StreamParams, emit func(*Stream) error) (ConvertResult, error) {
	if params.Out == nil {
		return ConvertResult{}, errors.New("docreadutil: WriteStream needs an Out")
	}
	e := newEmitter(ConvertParams{
		Ctx:    params.Ctx,
		Format: params.Format,
		Output: OutputNDJSON,
		Out:    params.Out,
		Limits: params.Limits,
	})
	e.title = params.Title
	return e.run(func() error { return emit(&Stream{e: e}) })
}
