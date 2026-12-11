package indexutil

import (
	"context"
	"maps"
	"slices"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func newPipeline(params PipelineParams) *Pipeline {
	p := &Pipeline{
		index:      params.Index,
		bus:        params.Bus,
		registry:   params.Registry,
		storage:    params.Storage,
		extractors: slices.Clone(params.Extractors),
		known:      map[string]bool{},
	}
	for serial := range vfs.FilesNamespaces(p.registry) {
		p.known[serial] = true
	}
	return p
}

// Run subscribes once to the event bus and device-change notifications, runs
// the initial canonical startup scan across every managed device, and then
// processes file mutations and device changes until ctx is canceled.
func (p *Pipeline) Run(ctx context.Context) {
	if ctx == nil {
		ctx = context.Background()
	}
	var events <-chan eventbus.Event
	if p.bus != nil {
		var unsub func()
		events, unsub = p.bus.Subscribe("file-ingestion")
		defer unsub()
	}
	devicesChanged := make(chan struct{}, 1)
	if p.storage != nil {
		p.storage.OnDevicesChanged(func() {
			select {
			case devicesChanged <- struct{}{}:
			default:
			}
		})
	}

	p.Startup(ctx)

	for {
		select {
		case <-ctx.Done():
			return
		case <-devicesChanged:
			p.SyncDevices(ctx)
		case evt, ok := <-events:
			if !ok {
				return
			}
			p.HandleEvent(ctx, evt)
		}
	}
}

// Startup performs the initial single-pass scan across all currently registered
// devices, updating file_index and dispatching matching files to every active
// extractor, then runs OnStartupComplete hooks once file_index is populated.
func (p *Pipeline) Startup(ctx context.Context) {
	p.mu.Lock()
	defer p.mu.Unlock()

	if ctx.Err() != nil {
		return
	}

	active := make([]Extractor, 0, len(p.extractors))
	for _, ext := range p.extractors {
		if aware, ok := ext.(StartupAwareExtractor); ok {
			if !aware.OnStartupBegin(ctx) {
				continue
			}
		}
		active = append(active, ext)
	}

	present := vfs.FilesNamespaces(p.registry)
	p.known = make(map[string]bool, len(present))
	for serial := range present {
		p.known[serial] = true
	}

	for _, serial := range slices.Sorted(maps.Keys(present)) {
		if ctx.Err() != nil {
			return
		}
		p.scanDevice(ctx, serial, present[serial], active)
	}
	p.dropAbsentDevices(ctx, present)

	if ctx.Err() != nil {
		return
	}
	for _, ext := range p.extractors {
		if aware, ok := ext.(StartupAwareExtractor); ok {
			aware.OnStartupComplete(ctx)
		}
	}
}

// SyncDevices brings file_index and every extractor in step with the currently
// registered device namespaces: newly mounted devices are scanned once, and
// unmounted removable devices are dropped.
func (p *Pipeline) SyncDevices(ctx context.Context) {
	p.mu.Lock()
	defer p.mu.Unlock()

	if ctx.Err() != nil {
		return
	}
	present := vfs.FilesNamespaces(p.registry)
	for serial := range p.known {
		if _, ok := present[serial]; ok {
			continue
		}
		delete(p.known, serial)
		p.dropDevice(ctx, serial)
	}
	p.dropAbsentDevices(ctx, present)

	for _, serial := range slices.Sorted(maps.Keys(present)) {
		if ctx.Err() != nil {
			return
		}
		if p.known[serial] {
			continue
		}
		p.known[serial] = true
		p.scanDevice(ctx, serial, present[serial], p.extractors)
	}
}

// HandleEvent applies one bus event to file_index and every registered
// extractor. Unknown/unmounted device namespaces are ignored.
func (p *Pipeline) HandleEvent(ctx context.Context, evt eventbus.Event) {
	p.mu.Lock()
	defer p.mu.Unlock()

	if ctx.Err() != nil {
		return
	}
	if evt.Kind == eventbus.EventResync {
		p.resyncAll(ctx)
		return
	}
	serial := evt.DeviceSerial
	fsys, ok := p.registry.Get(vfs.FilesNamespace(serial))
	if !ok {
		return
	}
	switch evt.Kind {
	case eventbus.EventUpload, eventbus.EventNewFolder:
		parts := splitRel(evt.Path)
		if isInternalPath(parts) {
			return
		}
		p.index.rescanWith(ctx, fsys, serial, evt.Path, func(fi vfs.FileInfo) {
			if fi.IsDir || ctx.Err() != nil {
				return
			}
			file := ScannedFile{Serial: serial, RelPath: fi.Path, FS: fsys, Info: fi}
			for _, ext := range p.extractors {
				if ext.Matches(fi.Path) {
					ext.OnFile(ctx, file)
				}
			}
		})

	case eventbus.EventDelete:
		relPath := joinParts(splitRel(evt.Path))
		if relPath == "" {
			return
		}
		p.index.HandleDelete(serial, relPath)
		for _, ext := range p.extractors {
			ext.OnDelete(ctx, serial, relPath)
		}

	case eventbus.EventMove:
		oldPath := joinParts(splitRel(evt.Path))
		if oldPath == "" {
			return
		}
		newPath := joinParts(splitRel(evt.NewPath))
		if newPath != "" {
			p.index.HandleMove(ctx, fsys, serial, oldPath, newPath)
		} else {
			p.index.HandleDelete(serial, oldPath)
		}
		for _, ext := range p.extractors {
			ext.OnMove(ctx, fsys, serial, oldPath, newPath)
		}
	}
}

func (p *Pipeline) resyncAll(ctx context.Context) {
	present := vfs.FilesNamespaces(p.registry)
	p.known = make(map[string]bool, len(present))
	for serial := range present {
		p.known[serial] = true
	}
	for _, serial := range slices.Sorted(maps.Keys(present)) {
		if ctx.Err() != nil {
			return
		}
		p.scanDevice(ctx, serial, present[serial], p.extractors)
	}
	p.dropAbsentDevices(ctx, present)
}

func (p *Pipeline) scanDevice(ctx context.Context, serial string, fsys vfs.VFS, extractors []Extractor) {
	type activeSession struct {
		ext     Extractor
		session DeviceScanSession
		dirSess DeviceScanDirSession
	}
	sessions := make([]activeSession, 0, len(extractors))
	plain := make([]Extractor, 0, len(extractors))
	for _, ext := range extractors {
		if scanner, ok := ext.(DeviceScanExtractor); ok {
			if sess := scanner.BeginDeviceScan(ctx, serial, fsys); sess != nil {
				dirSess, _ := sess.(DeviceScanDirSession)
				sessions = append(sessions, activeSession{ext: ext, session: sess, dirSess: dirSess})
			}
		} else {
			plain = append(plain, ext)
		}
	}

	walkErr := p.index.reconcileWith(ctx, fsys, serial, func(fi vfs.FileInfo) {
		if ctx.Err() != nil {
			return
		}
		if fi.IsDir {
			for _, s := range sessions {
				if s.dirSess != nil {
					s.dirSess.OnScannedDir(ctx, fi.Path)
				}
			}
			return
		}
		file := ScannedFile{Serial: serial, RelPath: fi.Path, FS: fsys, Info: fi}
		for _, s := range sessions {
			if s.ext.Matches(fi.Path) {
				s.session.OnScannedFile(ctx, file)
			}
		}
		for _, ext := range plain {
			if ext.Matches(fi.Path) {
				ext.OnFile(ctx, file)
			}
		}
	})

	completed := walkErr == nil && ctx.Err() == nil
	for _, s := range sessions {
		s.session.Finish(ctx, completed)
	}
}

func (p *Pipeline) dropAbsentDevices(ctx context.Context, present map[string]vfs.VFS) {
	for _, serial := range p.index.serials(ctx) {
		if _, ok := present[serial]; !ok {
			p.dropDevice(ctx, serial)
		}
	}
}

func (p *Pipeline) dropDevice(ctx context.Context, serial string) {
	p.index.write(ctx, "drop device", func(q db.Querier) error {
		return q.DeleteIndexedSerial(ctx, serial)
	})
	if serial == "" {
		return
	}
	for _, ext := range p.extractors {
		ext.OnDeviceDrop(ctx, serial)
	}
}
