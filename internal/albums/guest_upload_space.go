package albums

import (
	"context"
	"io"
	"log/slog"
	"net/http"
	"sync"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// guestSpaceChunkBytes is how much of a drive's free space one guest upload
// claims at a time, and so how often it reads the free space again.
const guestSpaceChunkBytes uint64 = 4 << 20

var errGuestNoSpace error = serverutil.NewHttpError(http.StatusInsufficientStorage, "this Quark is out of room for new photos right now, so ask the person who sent you this link to free up some space")

// guestSpace keeps guest uploads from using a drive's [vfs.FreeMargin]. Each
// upload claims free space a chunk at a time, and what other uploads have
// claimed counts as used, so uploads running together cannot spend the same
// bytes. The zero value is ready to use, and a nil one claims nothing.
type guestSpace struct {
	mu      sync.Mutex
	claimed map[string]uint64
}

// claim gives back held bytes of serial's space and claims up to one chunk
// more. It returns 0 when the drive has none to spare.
func (s *guestSpace) claim(serial string, free, held uint64) uint64 {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.claimed == nil {
		s.claimed = map[string]uint64{}
	}
	s.claimed[serial] -= held
	used := s.claimed[serial] + vfs.FreeMargin(serial)
	if free <= used {
		return 0
	}
	granted := min(free-used, guestSpaceChunkBytes)
	s.claimed[serial] += granted
	return granted
}

// reader streams r until serial's drive has no space to spare, and then fails
// with [errGuestNoSpace]. Closing it gives back what it had claimed. A drive
// that cannot say how much is free is not limited.
func (s *guestSpace) reader(ctx context.Context, fsys vfs.VFS, serial string, r io.Reader) *guestSpaceReader {
	reporter, _ := fsys.(vfs.SpaceReporter)
	if s == nil {
		reporter = nil
	}
	return &guestSpaceReader{ctx: ctx, r: r, space: s, reporter: reporter, serial: serial}
}

type guestSpaceReader struct {
	ctx      context.Context
	r        io.Reader
	space    *guestSpace
	reporter vfs.SpaceReporter
	serial   string
	// held is the size of the current claim, and left what is unread of it.
	held, left uint64
	// full is whether the drive ran out of space to spare.
	full bool
}

// check claims the next chunk when the current one is spent.
func (g *guestSpaceReader) check() error {
	if g.reporter == nil || g.left > 0 {
		return nil
	}
	free, err := g.reporter.FreeSpace(g.ctx)
	if err != nil {
		slog.Warn("guest_upload: could not read free space", "err", err)
		g.Close()
		g.reporter = nil
		return nil
	}
	g.held = g.space.claim(g.serial, free, g.held)
	g.left = g.held
	if g.held == 0 {
		g.full = true
		return errGuestNoSpace
	}
	return nil
}

func (g *guestSpaceReader) Read(p []byte) (int, error) {
	if err := g.check(); err != nil {
		return 0, err
	}
	if g.reporter == nil {
		return g.r.Read(p)
	}
	if uint64(len(p)) > g.left {
		p = p[:g.left]
	}
	n, err := g.r.Read(p)
	g.left -= uint64(n)
	return n, err
}

// Close gives back what the reader still claims.
func (g *guestSpaceReader) Close() {
	if g.held == 0 {
		return
	}
	g.space.mu.Lock()
	defer g.space.mu.Unlock()
	g.space.claimed[g.serial] -= g.held
	g.held, g.left = 0, 0
}
