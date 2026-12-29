package docwriteutil

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
)

// walkLines reads a .qdoc and hands each line to emit. It answers how many
// embedded objects it passed over. An empty file is an empty document, which
// is how the editor opens one.
func walkLines(src io.Reader, emit func(line) error) (int, error) {
	limited := &opReader{r: src, left: MaxLineBytes}
	dec := json.NewDecoder(limited)
	tok, err := dec.Token()
	if errors.Is(err, io.EOF) {
		return 0, nil
	}
	if err != nil {
		return 0, sourceError(err)
	}
	if tok != json.Delim('{') {
		return 0, fmt.Errorf("%w: it is not a JSON object", ErrNotDocument)
	}

	leftOut := 0
	var current line
	size := 0
	for dec.More() {
		key, err := dec.Token()
		if err != nil {
			return 0, sourceError(err)
		}
		if key != "ops" {
			limited.left = MaxLineBytes
			var skip json.RawMessage
			if err := dec.Decode(&skip); err != nil {
				return 0, sourceError(err)
			}
			continue
		}
		tok, err := dec.Token()
		if err != nil {
			return 0, sourceError(err)
		}
		if tok != json.Delim('[') {
			return 0, fmt.Errorf("%w: ops is not a list", ErrNotDocument)
		}
		for dec.More() {
			limited.left = MaxLineBytes
			var op deltaOp
			if err := dec.Decode(&op); err != nil {
				return 0, sourceError(err)
			}
			var text string
			if json.Unmarshal(op.Insert, &text) != nil {
				leftOut++
				continue
			}
			for {
				piece, rest, ended := strings.Cut(text, "\n")
				if piece != "" {
					if size += len(piece) + runCost; size > MaxLineBytes {
						return 0, ErrTooLarge
					}
					current.runs = append(current.runs, run{text: piece, attrs: op.Attributes})
				}
				if !ended {
					break
				}
				current.attrs = op.Attributes
				if err := emit(current); err != nil {
					return 0, err
				}
				current, size = line{}, 0
				text = rest
			}
		}
		if _, err := dec.Token(); err != nil {
			return 0, sourceError(err)
		}
	}
	if _, err := dec.Token(); err != nil {
		return 0, sourceError(err)
	}
	// A Delta ends with a newline, but nothing is lost if one does not.
	if len(current.runs) > 0 {
		return leftOut, emit(current)
	}
	return leftOut, nil
}

func (o *opReader) Read(p []byte) (int, error) {
	if o.left <= 0 {
		return 0, ErrTooLarge
	}
	n, err := o.r.Read(p[:min(int64(len(p)), o.left)])
	o.left -= int64(n)
	return n, err
}

// sourceError tells a document that is not one from a failed read.
func sourceError(err error) error {
	var syntax *json.SyntaxError
	var mismatch *json.UnmarshalTypeError
	if errors.As(err, &syntax) || errors.As(err, &mismatch) ||
		errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return fmt.Errorf("%w: %v", ErrNotDocument, err)
	}
	return err
}

// on reports whether the attribute name is set.
func (a attributes) on(name string) bool {
	set, _ := a[name].(bool)
	return set
}

// text is the attribute name as text, "" when it is not set.
func (a attributes) text(name string) string {
	switch v := a[name].(type) {
	case string:
		return v
	case float64:
		return strconv.FormatFloat(v, 'f', -1, 64)
	}
	return ""
}

// number is the attribute name as a number, 0 when it is not one.
func (a attributes) number(name string) float64 {
	n, err := strconv.ParseFloat(strings.TrimSuffix(a.text(name), "px"), 64)
	if err != nil {
		return 0
	}
	return n
}

// level is the line's indent, 0 to max.
func (a attributes) level(maximum int) int {
	return int(min(max(a.number("indent"), 0), float64(maximum)))
}

// link is the address the run links to, "" for one another app should not be
// handed, such as a script or a place inside the Quark. An address typed
// without its scheme gets the one the editor opens it with.
func (a attributes) link() string {
	link := strings.TrimSpace(a.text("link"))
	scheme, _, found := strings.Cut(link, ":")
	if found {
		switch strings.ToLower(scheme) {
		case "http", "https", "mailto", "tel", "sms", "ftp":
			return link
		}
	}
	host, _, _ := strings.Cut(link, "/")
	if found && !strings.Contains(scheme, ".") || !strings.Contains(strings.Trim(host, "."), ".") {
		return ""
	}
	return "https://" + link
}
