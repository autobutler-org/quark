package fb2util

import (
	"encoding/base64"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

// ImageParams names which embedded <binary> picture [OpenImage] streams.
type ImageParams struct {
	// Source and Size are the FB2 file (or .fb2.zip / .fbz archive), read in place.
	Source io.ReaderAt
	Size   int64
	// Book is what [Open] read from Source.
	Book *Book
	// Part is the <binary> element's id attribute.
	Part string
	// MaxBytes caps the decoded picture size; zero defaults to [MaxImageBytes].
	MaxBytes int64
}

// ImageResult is an opened, streaming base64-decoded picture.
type ImageResult struct {
	Image epubutil.Image
	// Reader streams the decoded image bytes, capped at MaxBytes. Close it
	// when done.
	Reader io.ReadCloser
}

// OpenImage locates the <binary> element matching params.Part and returns a
// streaming base64 decoder over its character data. Neither the XML document
// nor the decoded picture is ever buffered whole in memory. A part not listed
// as a raster picture is [ErrNoImage], and a picture whose decoded bytes exceed
// the cap fails with [ErrTooLarge].
func OpenImage(params ImageParams) (ImageResult, error) {
	if params.Book == nil {
		return ImageResult{}, fmt.Errorf("%w: %s", ErrNoImage, params.Part)
	}
	img, ok := params.Book.Image(params.Part)
	if !ok {
		return ImageResult{}, fmt.Errorf("%w: %s", ErrNoImage, params.Part)
	}
	maxBytes := params.MaxBytes
	if maxBytes <= 0 {
		maxBytes = MaxImageBytes
	}

	stream, err := openXMLStream(params.Source, params.Size, params.Book.zipEntry, MaxDocumentBytes)
	if err != nil {
		return ImageResult{}, err
	}

	if err := seekBinaryElement(stream.dec, img.Part); err != nil {
		_ = stream.Close()
		return ImageResult{}, err
	}

	b64Src := &binaryCharDataReader{dec: stream.dec}
	decoded := base64.NewDecoder(base64.StdEncoding, b64Src)
	capped := &imageStreamReader{
		r:      decoded,
		limit:  maxBytes,
		closer: stream,
	}
	return ImageResult{Image: img, Reader: capped}, nil
}

// seekBinaryElement advances dec to the opening tag of the top-level
// <binary id="..."> matching targetID (ignoring case), skipping every other
// child of <FictionBook> without buffering.
func seekBinaryElement(dec *boundedXMLDecoder, targetID string) error {
	// Advance to <FictionBook>.
	for {
		tok, err := dec.Token()
		if errors.Is(err, io.EOF) {
			return fmt.Errorf("%w: empty FB2 document", ErrMalformed)
		}
		if err != nil {
			return err
		}
		if start, ok := tok.(xml.StartElement); ok {
			if start.Name.Local != "FictionBook" {
				return fmt.Errorf("%w: root element is <%s>, want <FictionBook>", ErrMalformed, start.Name.Local)
			}
			break
		}
	}

	// Scan direct children of <FictionBook>.
	for {
		tok, err := dec.Token()
		if errors.Is(err, io.EOF) {
			return fmt.Errorf("%w: %s", ErrNoImage, targetID)
		}
		if err != nil {
			return err
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if t.Name.Local == "binary" && strings.EqualFold(strings.TrimSpace(attr(t, "id")), targetID) {
				return nil
			}
			if err := dec.skipElement(); err != nil {
				return err
			}
		case xml.EndElement:
			return fmt.Errorf("%w: %s", ErrNoImage, targetID)
		}
	}
}

// binaryCharDataReader streams non-whitespace base64 bytes directly out of an
// open <binary> element's CharData chunks without allocating per chunk.
type binaryCharDataReader struct {
	dec  *boundedXMLDecoder
	buf  []byte
	done bool
}

func (r *binaryCharDataReader) Read(p []byte) (int, error) {
	if r.done {
		return 0, io.EOF
	}
	written := 0
	for written < len(p) {
		for len(r.buf) > 0 && written < len(p) {
			b := r.buf[0]
			r.buf = r.buf[1:]
			if !isASCIIWhitespace(b) {
				p[written] = b
				written++
			}
		}
		if written == len(p) {
			return written, nil
		}
		tok, err := r.dec.Token()
		if err != nil {
			if errors.Is(err, io.EOF) {
				err = fmt.Errorf("%w: unclosed <binary> element", ErrMalformed)
			}
			return written, err
		}
		switch t := tok.(type) {
		case xml.CharData:
			r.buf = t
		case xml.EndElement:
			r.done = true
			if written > 0 {
				return written, nil
			}
			return 0, io.EOF
		case xml.StartElement:
			// Unexpected nested element inside <binary>; skip safely.
			if err := r.dec.skipElement(); err != nil {
				return written, err
			}
		}
	}
	return written, nil
}

// imageStreamReader caps the decoded picture stream at limit bytes, translates
// corrupt base64 to [ErrMalformed], and closes the underlying XML stream.
type imageStreamReader struct {
	r      io.Reader
	limit  int64
	read   int64
	closer io.Closer
}

func (r *imageStreamReader) Read(p []byte) (int, error) {
	if r.read >= r.limit {
		var probe [1]byte
		n, err := r.r.Read(probe[:])
		if n > 0 {
			return 0, fmt.Errorf("%w: picture exceeds %d bytes", ErrTooLarge, r.limit)
		}
		if err != nil && !errors.Is(err, io.EOF) {
			return 0, wrapImageError(err)
		}
		return 0, io.EOF
	}
	if int64(len(p)) > r.limit-r.read {
		p = p[:r.limit-r.read]
	}
	n, err := r.r.Read(p)
	r.read += int64(n)
	if err != nil && !errors.Is(err, io.EOF) {
		return n, wrapImageError(err)
	}
	return n, err
}

func (r *imageStreamReader) Close() error {
	if r.closer != nil {
		return r.closer.Close()
	}
	return nil
}

func wrapImageError(err error) error {
	if errors.Is(err, ErrTooLarge) || errors.Is(err, ErrMalformed) {
		return err
	}
	return fmt.Errorf("%w: decoding picture: %v", ErrMalformed, err)
}
