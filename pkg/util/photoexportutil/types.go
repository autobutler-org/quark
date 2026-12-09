package photoexportutil

// cspell:ignore photoexportutil

import (
	"errors"
	"io"

	"github.com/autobutler-org/quark/pkg/util/photoutil"
)

// maxNames bounds how many numbered names an export tries before it gives up
// on finding a free one.
const maxNames = 100

// errAbandoned stops a render whose write gave up on it.
var errAbandoned = errors.New("export write abandoned")

// lazyRender is a reader over a render that starts on the first Read, so a
// write refused before it reads costs no render. The render runs in its own
// goroutine and streams through a pipe.
type lazyRender struct {
	render  renderFunc
	pipe    *io.PipeReader
	done    chan struct{}
	result  photoutil.RenderResult
	err     error
	started bool
}

func (l *lazyRender) Read(p []byte) (int, error) {
	if !l.started {
		l.started = true
		pr, pw := io.Pipe()
		l.pipe, l.done = pr, make(chan struct{})
		go func() {
			defer close(l.done)
			l.result, l.err = l.render(pw)
			pw.CloseWithError(l.err)
		}()
	}
	return l.pipe.Read(p)
}

// wait stops the render if it is still going, waits for it, and returns what
// it rendered and its error. A render the write abandoned is no error of the
// render's.
func (l *lazyRender) wait() (photoutil.RenderResult, error) {
	if !l.started {
		return photoutil.RenderResult{}, nil
	}
	l.pipe.CloseWithError(errAbandoned)
	<-l.done
	if errors.Is(l.err, errAbandoned) {
		return l.result, nil
	}
	return l.result, l.err
}
