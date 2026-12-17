// cspell:words udisks nvme nowakeup mmcblk

package storageutil

import (
	"bytes"
	"cmp"
	"context"
	"errors"
	"fmt"
	"math"
	"slices"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

const (
	udisksBusName             = "org.freedesktop.UDisks2"
	udisksRootPath            = "/org/freedesktop/UDisks2"
	udisksBlockPrefix         = "/org/freedesktop/UDisks2/block_devices/"
	udisksIfaceObjectManager  = "org.freedesktop.DBus.ObjectManager"
	udisksIfaceProperties     = "org.freedesktop.DBus.Properties"
	udisksIfaceBlock          = "org.freedesktop.UDisks2.Block"
	udisksIfaceDrive          = "org.freedesktop.UDisks2.Drive"
	udisksIfaceDriveATA       = "org.freedesktop.UDisks2.Drive.Ata"
	udisksIfaceNVMeController = "org.freedesktop.UDisks2.NVMe.Controller"
	udisksIfacePartition      = "org.freedesktop.UDisks2.Partition"
	udisksIfaceFilesystem     = "org.freedesktop.UDisks2.Filesystem"

	udisksSignalInterfacesAdded   = "org.freedesktop.DBus.ObjectManager.InterfacesAdded"
	udisksSignalInterfacesRemoved = "org.freedesktop.DBus.ObjectManager.InterfacesRemoved"
	udisksSignalPropertiesChanged = "org.freedesktop.DBus.Properties.PropertiesChanged"

	defaultUDisksTimeout   = 10 * time.Second
	defaultHotplugDebounce = 250 * time.Millisecond

	// UDisks2 ATA SmartGetAttributes pretty_unit values.
	ataPrettyUnitDimensionless = 1
	ataPrettyUnitMilliseconds  = 2
)

// ErrUDisksUnavailable reports that the system D-Bus or udisks2 service is not
// reachable on this host (for example in a container or on non-Linux dev hosts).
var ErrUDisksUnavailable = errors.New("udisks2 is not available")

// UsbEventKind describes a hotplug change reported by the storage watcher.
type UsbEventKind int

const (
	UsbEventAdded UsbEventKind = iota
	UsbEventRemoved
	UsbEventChanged
)

// UsbWatchEvent is emitted by [WatchUsbDevices] when USB storage devices or
// their mount points change.
type UsbWatchEvent struct {
	Kind    UsbEventKind
	Devices []UsbDevice
}

// udisksObjectMap mirrors org.freedesktop.DBus.ObjectManager.GetManagedObjects:
// objectPath -> interfaceName -> propertyName -> Go value.
type udisksObjectMap map[string]map[string]map[string]any

// udisksATAAttribute mirrors one entry returned by
// org.freedesktop.UDisks2.Drive.Ata.SmartGetAttributes.
type udisksATAAttribute struct {
	ID         uint8
	Name       string
	Flags      uint16
	Value      int32
	Worst      int32
	Threshold  int32
	Pretty     int64
	PrettyUnit int32
}

// udisksSignal is a decoded hotplug/property-change signal from udisks2.
type udisksSignal struct {
	Name         string
	ObjectPath   string
	Interfaces   []string
	ChangedProps []string
}

// udisksTransport is the narrow D-Bus boundary for udisks2 operations.
// Production Linux code implements it via godbus/dbus/v5; tests substitute an
// in-memory fake.
type udisksTransport interface {
	GetManagedObjects(ctx context.Context) (udisksObjectMap, error)
	MountFilesystem(ctx context.Context, objectPath string, options map[string]any) (string, error)
	UnmountFilesystem(ctx context.Context, objectPath string, options map[string]any) error
	ATASmartUpdate(ctx context.Context, drivePath string, options map[string]any) error
	ATASmartGetAttributes(ctx context.Context, drivePath string, options map[string]any) ([]udisksATAAttribute, error)
	NVMeSmartUpdate(ctx context.Context, drivePath string, options map[string]any) error
	NVMeSmartGetAttributes(ctx context.Context, drivePath string, options map[string]any) (map[string]any, error)
	WatchSignals(ctx context.Context) (<-chan udisksSignal, error)
}

type udisksClient struct {
	transport udisksTransport
	debounce  time.Duration
}

func newUDisksClient(transport udisksTransport) *udisksClient {
	if transport == nil {
		return nil
	}
	return &udisksClient{
		transport: transport,
		debounce:  defaultHotplugDebounce,
	}
}

// defaultUDisks is the process-wide udisks2 client, initialized from the
// platform transport. Tests may swap it temporarily.
var defaultUDisks = newUDisksClient(newDefaultUDisksTransport())

// ProbeUDisks checks whether the host's UDisks2 D-Bus service is reachable.
func ProbeUDisks(ctx context.Context) error {
	if defaultUDisks == nil || defaultUDisks.transport == nil {
		return ErrUDisksUnavailable
	}
	_, err := defaultUDisks.transport.GetManagedObjects(ctx)
	return err
}

// ListUsbDevices lists USB storage devices discovered through udisks2 over
// D-Bus on Linux. On non-Linux hosts or when udisks2/D-Bus is unavailable, it
// returns an empty slice and no error.
func ListUsbDevices(onlyStorage bool) ([]UsbDevice, error) {
	_ = onlyStorage
	ctx, cancel := context.WithTimeout(context.Background(), defaultUDisksTimeout)
	defer cancel()
	return defaultUDisks.ListUsbDevices(ctx)
}

// WatchUsbDevices subscribes to udisks2 hotplug signals until ctx is canceled.
// It returns (nil, nil) on non-Linux hosts or when udisks2/D-Bus is unavailable.
func WatchUsbDevices(ctx context.Context) (<-chan UsbWatchEvent, error) {
	return defaultUDisks.Watch(ctx)
}

func noInteractionOptions() map[string]any {
	return map[string]any{
		"auth.no_user_interaction": true,
	}
}

// ListUsbDevices queries udisks2 for external USB storage drives and their
// partitions.
func (c *udisksClient) ListUsbDevices(ctx context.Context) ([]UsbDevice, error) {
	if c == nil || c.transport == nil {
		return []UsbDevice{}, nil
	}
	objects, err := c.transport.GetManagedObjects(ctx)
	if errors.Is(err, ErrUDisksUnavailable) {
		return []UsbDevice{}, nil
	}
	if err != nil {
		return nil, err
	}
	return c.parseUsbDevices(objects), nil
}

// Mount asks udisks2 to mount the filesystem at objectPath without user
// interaction and returns the resulting mount point path.
func (c *udisksClient) Mount(ctx context.Context, objectPath string) (string, error) {
	if c == nil || c.transport == nil {
		return "", ErrUDisksUnavailable
	}
	if ctx == nil {
		ctx = context.Background()
	}
	return c.transport.MountFilesystem(ctx, objectPath, noInteractionOptions())
}

// Unmount asks udisks2 to unmount the filesystem at objectPath without user
// interaction.
func (c *udisksClient) Unmount(ctx context.Context, objectPath string) error {
	if c == nil || c.transport == nil {
		return ErrUDisksUnavailable
	}
	if ctx == nil {
		ctx = context.Background()
	}
	return c.transport.UnmountFilesystem(ctx, objectPath, noInteractionOptions())
}

// Watch subscribes to udisks2 hotplug signals, coalescing rapid bursts of
// kernel/udev events with a short debounce before emitting a fresh snapshot of
// connected USB storage devices.
func (c *udisksClient) Watch(ctx context.Context) (<-chan UsbWatchEvent, error) {
	if c == nil || c.transport == nil {
		return nil, nil
	}
	sigCh, err := c.transport.WatchSignals(ctx)
	if errors.Is(err, ErrUDisksUnavailable) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if sigCh == nil {
		return nil, nil
	}

	out := make(chan UsbWatchEvent, 8)
	go func() {
		defer close(out)

		var (
			timer      *time.Timer
			timerCh    <-chan time.Time
			pending    bool
			pendingEvt UsbEventKind
		)
		stopTimer := func() {
			if timer != nil {
				if !timer.Stop() {
					select {
					case <-timer.C:
					default:
					}
				}
				timer = nil
				timerCh = nil
			}
		}
		defer stopTimer()

		emit := func(kind UsbEventKind) bool {
			listCtx, cancel := context.WithTimeout(ctx, defaultUDisksTimeout)
			devices, err := c.ListUsbDevices(listCtx)
			cancel()
			if err != nil || ctx.Err() != nil {
				return ctx.Err() == nil
			}
			select {
			case out <- UsbWatchEvent{Kind: kind, Devices: devices}:
				return true
			case <-ctx.Done():
				return false
			}
		}

		for {
			select {
			case <-ctx.Done():
				return
			case sig, ok := <-sigCh:
				if !ok {
					if pending {
						emit(pendingEvt)
					}
					return
				}
				kind, relevant := classifyUDisksSignal(sig)
				if !relevant {
					continue
				}
				if c.debounce <= 0 {
					if !emit(kind) {
						return
					}
					continue
				}
				pending = true
				pendingEvt = kind
				stopTimer()
				timer = time.NewTimer(c.debounce)
				timerCh = timer.C
			case <-timerCh:
				pending = false
				timer = nil
				timerCh = nil
				if !emit(pendingEvt) {
					return
				}
			}
		}
	}()
	return out, nil
}

func classifyUDisksSignal(sig udisksSignal) (UsbEventKind, bool) {
	switch sig.Name {
	case udisksSignalInterfacesAdded:
		if hasStorageInterface(sig.Interfaces) {
			return UsbEventAdded, true
		}
	case udisksSignalInterfacesRemoved:
		if hasStorageInterface(sig.Interfaces) {
			return UsbEventRemoved, true
		}
	case udisksSignalPropertiesChanged:
		if strings.HasPrefix(sig.ObjectPath, udisksBlockPrefix) &&
			(len(sig.ChangedProps) == 0 || slices.Contains(sig.ChangedProps, "MountPoints")) {
			return UsbEventChanged, true
		}
	}
	return UsbEventChanged, false
}

func hasStorageInterface(interfaces []string) bool {
	if len(interfaces) == 0 {
		return true
	}
	for _, iface := range interfaces {
		switch iface {
		case udisksIfaceDrive, udisksIfaceBlock, udisksIfacePartition, udisksIfaceFilesystem:
			return true
		}
	}
	return false
}

type udisksBlockEntry struct {
	objectPath    string
	devicePath    string
	drivePath     string
	idUsage       string
	idType        string
	sizeBytes     uint64
	hintSystem    bool
	isPartition   bool
	partNumber    uint32
	partSize      uint64
	hasFilesystem bool
	mountPath     string
}

func (c *udisksClient) parseUsbDevices(objects udisksObjectMap) []UsbDevice {
	blocksByDrive := make(map[string][]udisksBlockEntry)
	for objPath, interfaces := range objects {
		blockProps, ok := interfaces[udisksIfaceBlock]
		if !ok {
			continue
		}
		drivePath := propString(blockProps, "Drive")
		if drivePath == "" || drivePath == "/" {
			continue
		}
		devPath := decodeDBusPathBytes(propBytes(blockProps, "Device"))
		if devPath == "" {
			devPath = decodeDBusPathBytes(propBytes(blockProps, "PreferredDevice"))
		}
		entry := udisksBlockEntry{
			objectPath: objPath,
			devicePath: devPath,
			drivePath:  drivePath,
			idUsage:    propString(blockProps, "IdUsage"),
			idType:     strings.ToLower(strings.TrimSpace(propString(blockProps, "IdType"))),
			sizeBytes:  propUint64(blockProps, "Size"),
			hintSystem: propBool(blockProps, "HintSystem"),
		}
		if partProps, hasPart := interfaces[udisksIfacePartition]; hasPart {
			entry.isPartition = true
			entry.partNumber = uint32(propUint64(partProps, "Number"))
			entry.partSize = propUint64(partProps, "Size")
		}
		if fsProps, hasFS := interfaces[udisksIfaceFilesystem]; hasFS {
			entry.hasFilesystem = true
			for _, raw := range propBytesSlice(fsProps, "MountPoints") {
				if mp := decodeDBusPathBytes(raw); mp != "" {
					entry.mountPath = mp
					break
				}
			}
		}
		blocksByDrive[drivePath] = append(blocksByDrive[drivePath], entry)
	}

	var devices []*usbDevice
	for drivePath, interfaces := range objects {
		driveProps, ok := interfaces[udisksIfaceDrive]
		if !ok {
			continue
		}
		if propString(driveProps, "ConnectionBus") != "usb" {
			continue
		}
		if propBool(driveProps, "Optical") {
			continue
		}
		// Skip empty removable media readers (e.g. an SD card slot with no card).
		removable := propBool(driveProps, "Removable")
		mediaAvail, hasMediaAvail := propBoolOK(driveProps, "MediaAvailable")
		if removable && hasMediaAvail && !mediaAvail && propUint64(driveProps, "Size") == 0 {
			continue
		}

		blocks := blocksByDrive[drivePath]
		if len(blocks) == 0 {
			continue
		}

		var wholeDiskEntry *udisksBlockEntry
		var partEntries []udisksBlockEntry
		isSystem := false
		for i := range blocks {
			b := &blocks[i]
			if b.hintSystem || b.mountPath == "/" {
				isSystem = true
				break
			}
			if b.isPartition {
				partEntries = append(partEntries, *b)
			} else if wholeDiskEntry == nil {
				wholeDiskEntry = b
			}
		}
		if isSystem {
			continue
		}

		slices.SortFunc(partEntries, func(a, b udisksBlockEntry) int {
			if n := cmp.Compare(a.partNumber, b.partNumber); n != 0 {
				return n
			}
			return cmp.Compare(a.objectPath, b.objectPath)
		})

		blockDevPath := ""
		if wholeDiskEntry != nil {
			blockDevPath = wholeDiskEntry.devicePath
		}
		// Whole-disk filesystem (no partition table): offer the disk itself.
		if len(partEntries) == 0 && wholeDiskEntry != nil {
			partEntries = []udisksBlockEntry{*wholeDiskEntry}
		}
		if blockDevPath == "" && len(partEntries) > 0 {
			if wd := wholeDisk(partEntries[0].devicePath); wd != "" {
				blockDevPath = wd
			} else {
				blockDevPath = partEntries[0].devicePath
			}
		}
		if blockDevPath == "" {
			continue
		}

		partitions := make([]Partition, 0, len(partEntries))
		mountPath := ""
		for _, pe := range partEntries {
			fsType := ""
			if pe.idUsage == "filesystem" || pe.hasFilesystem {
				fsType = pe.idType
			}
			size := pe.sizeBytes
			if size == 0 {
				size = pe.partSize
			}
			if mountPath == "" && pe.mountPath != "" {
				mountPath = pe.mountPath
			}
			partitions = append(partitions, &udisksPartition{
				objectPath:    pe.objectPath,
				path:          pe.devicePath,
				fsType:        fsType,
				sizeBytes:     size,
				mountPath:     pe.mountPath,
				hasFilesystem: pe.hasFilesystem,
				client:        c,
			})
		}

		devices = append(devices, &usbDevice{
			Path:            drivePath,
			Manufacturer:    strings.TrimSpace(propString(driveProps, "Vendor")),
			Product:         strings.TrimSpace(propString(driveProps, "Model")),
			Serial:          strings.TrimSpace(propString(driveProps, "Serial")),
			MountPath:       mountPath,
			blockDevicePath: blockDevPath,
			partitions:      partitions,
		})
	}

	slices.SortFunc(devices, func(a, b *usbDevice) int {
		if n := cmp.Compare(a.Serial, b.Serial); n != 0 {
			return n
		}
		return cmp.Compare(a.Path, b.Path)
	})

	result := make([]UsbDevice, len(devices))
	for i, d := range devices {
		result[i] = d
	}
	return result
}

type udisksPartition struct {
	objectPath    string
	path          string
	fsType        string
	sizeBytes     uint64
	mountPath     string
	hasFilesystem bool
	client        *udisksClient
}

func (p *udisksPartition) FsType() string {
	return p.fsType
}

func (p *udisksPartition) Mount(ctx context.Context) (string, error) {
	if p.objectPath == "" {
		return "", errors.New("partition has no udisks2 object path")
	}
	mountPath, err := p.client.Mount(ctx, p.objectPath)
	if err != nil {
		return "", err
	}
	p.mountPath = mountPath
	return mountPath, nil
}

func (p *udisksPartition) Unmount(ctx context.Context) error {
	if p.objectPath == "" {
		return errors.New("partition has no udisks2 object path")
	}
	if err := p.client.Unmount(ctx, p.objectPath); err != nil {
		return err
	}
	p.mountPath = ""
	return nil
}

func (p *udisksPartition) MountPath() (string, error) {
	if p.mountPath == "" {
		return "", fmt.Errorf("partition %s is not mounted", p.path)
	}
	return p.mountPath, nil
}

func (p *udisksPartition) Path() string {
	return p.path
}

func (p *udisksPartition) SizeBytes() (int, error) {
	if p.sizeBytes > 0 {
		return int(p.sizeBytes), nil
	}
	stat, err := p.Stat()
	if err != nil {
		return 0, err
	}
	return int(stat.Blocks * uint64(stat.Bsize)), nil
}

func (p *udisksPartition) Stat() (*unix.Statfs_t, error) {
	mountPath, err := p.MountPath()
	if err != nil {
		return nil, err
	}
	var stat unix.Statfs_t
	if err := unix.Statfs(mountPath, &stat); err != nil {
		return nil, fmt.Errorf("failed to statfs mount path %s: %w", mountPath, err)
	}
	return &stat, nil
}

// ReadDriveHealth queries udisks2 ATA or NVMe SMART interfaces for devicePath
// and classifies the result into a [DiskHealth] verdict.
func (c *udisksClient) ReadDriveHealth(ctx context.Context, devicePath string) DiskHealth {
	if c == nil || c.transport == nil {
		return UnknownDiskHealth()
	}
	objects, err := c.transport.GetManagedObjects(ctx)
	if errors.Is(err, ErrUDisksUnavailable) {
		return DiskHealth{Verdict: HealthUnknown, Reason: ReasonToolMissing}
	}
	if err != nil {
		return UnknownDiskHealth()
	}

	drivePath := findDriveObjectForDevice(objects, devicePath)
	if drivePath == "" {
		return UnknownDiskHealth()
	}
	driveInterfaces, ok := objects[drivePath]
	if !ok {
		return UnknownDiskHealth()
	}

	rotationRate := int32(-1)
	if driveProps, hasDrive := driveInterfaces[udisksIfaceDrive]; hasDrive {
		if rr, ok := propInt32OK(driveProps, "RotationRate"); ok {
			rotationRate = rr
		}
	}

	if nvmeProps, hasNVMe := driveInterfaces[udisksIfaceNVMeController]; hasNVMe {
		return c.readNVMeHealth(ctx, drivePath, nvmeProps)
	}
	if ataProps, hasATA := driveInterfaces[udisksIfaceDriveATA]; hasATA {
		return c.readATAHealth(ctx, drivePath, rotationRate, ataProps)
	}
	return UnknownDiskHealth()
}

func findDriveObjectForDevice(objects udisksObjectMap, devicePath string) string {
	target := strings.TrimSpace(devicePath)
	if target == "" {
		return ""
	}
	whole := wholeDisk(target)

	// Pass 1: exact match on Device, PreferredDevice, or Symlinks.
	// Pass 2: match on whole-disk path (e.g. /dev/sda for /dev/sda1).
	fallback := ""
	for _, interfaces := range objects {
		blockProps, ok := interfaces[udisksIfaceBlock]
		if !ok {
			continue
		}
		drivePath := propString(blockProps, "Drive")
		if drivePath == "" || drivePath == "/" {
			continue
		}
		dev := decodeDBusPathBytes(propBytes(blockProps, "Device"))
		pref := decodeDBusPathBytes(propBytes(blockProps, "PreferredDevice"))
		if dev == target || pref == target {
			return drivePath
		}
		for _, raw := range propBytesSlice(blockProps, "Symlinks") {
			if decodeDBusPathBytes(raw) == target {
				return drivePath
			}
		}
		if whole != "" && fallback == "" && (dev == whole || pref == whole) {
			fallback = drivePath
		}
	}
	return fallback
}

func (c *udisksClient) readATAHealth(ctx context.Context, drivePath string, rotationRate int32, ataProps map[string]any) DiskHealth {
	if !propBool(ataProps, "SmartSupported") || !propBool(ataProps, "SmartEnabled") {
		return UnknownDiskHealth()
	}
	if propUint64(ataProps, "SmartUpdated") == 0 {
		opts := noInteractionOptions()
		opts["nowakeup"] = true
		if err := c.transport.ATASmartUpdate(ctx, drivePath, opts); err != nil {
			return UnknownDiskHealth()
		}
		refreshed, err := c.transport.GetManagedObjects(ctx)
		if err != nil {
			return UnknownDiskHealth()
		}
		refreshedProps, ok := refreshed[drivePath][udisksIfaceDriveATA]
		if !ok || propUint64(refreshedProps, "SmartUpdated") == 0 {
			return UnknownDiskHealth()
		}
		ataProps = refreshedProps
	}

	attrs, _ := c.transport.ATASmartGetAttributes(ctx, drivePath, noInteractionOptions())
	return classifyUDisksATA(ataProps, rotationRate, attrs)
}

func (c *udisksClient) readNVMeHealth(ctx context.Context, drivePath string, nvmeProps map[string]any) DiskHealth {
	if propUint64(nvmeProps, "SmartUpdated") == 0 {
		if err := c.transport.NVMeSmartUpdate(ctx, drivePath, noInteractionOptions()); err != nil {
			return UnknownDiskHealth()
		}
		refreshed, err := c.transport.GetManagedObjects(ctx)
		if err != nil {
			return UnknownDiskHealth()
		}
		refreshedProps, ok := refreshed[drivePath][udisksIfaceNVMeController]
		if !ok || propUint64(refreshedProps, "SmartUpdated") == 0 {
			return UnknownDiskHealth()
		}
		nvmeProps = refreshedProps
	}

	attrs, _ := c.transport.NVMeSmartGetAttributes(ctx, drivePath, noInteractionOptions())
	return classifyUDisksNVMe(nvmeProps, attrs)
}

func classifyUDisksATA(ataProps map[string]any, rotationRate int32, attrs []udisksATAAttribute) DiskHealth {
	health := DiskHealth{}
	switch {
	case rotationRate > 0:
		health.Media = MediaSpinning
	case rotationRate == 0:
		health.Media = MediaSolidState
	}

	if tempK := propFloat64(ataProps, "SmartTemperature"); tempK > 0 {
		health.TemperatureCelsius = intPtr(celsiusFromKelvinFloat(tempK))
	}

	var (
		pending, offline   int64
		sawPending, sawOff bool
		attrHours          *int64
		sawReallocated     bool
	)
	for _, attr := range attrs {
		if attr.Pretty < 0 {
			continue
		}
		switch attr.ID {
		case 5:
			health.ReallocatedSectors = int64Ptr(attr.Pretty)
			sawReallocated = true
		case 9:
			if hours, ok := ataPowerOnHours(attr); ok {
				attrHours = int64Ptr(hours)
			}
		case 197:
			pending = attr.Pretty
			sawPending = true
			health.PendingSectors = int64Ptr(attr.Pretty)
		case 198:
			offline = attr.Pretty
			sawOff = true
		}
	}

	if secs := propUint64(ataProps, "SmartPowerOnSeconds"); secs > 0 {
		health.PowerOnHours = int64Ptr(int64(secs / 3600))
	} else if attrHours != nil {
		health.PowerOnHours = attrHours
	}

	// If SmartGetAttributes did not return sector attributes, fall back to
	// udisks2's aggregate SmartNumBadSectors so bad sectors are never hidden.
	if !sawReallocated && !sawPending && !sawOff {
		if bad, ok := propInt64OK(ataProps, "SmartNumBadSectors"); ok && bad > 0 {
			health.ReallocatedSectors = int64Ptr(bad)
		}
	}

	failing := propBool(ataProps, "SmartFailing")
	if failing {
		health.SmartStatus = SmartFailed
	} else {
		health.SmartStatus = SmartPassed
	}

	return finalizeSmartHealth(health, smartVerdictInput{
		failed:      failing,
		pendingBad:  (sawPending && pending > 0) || (sawOff && offline > 0),
		reallocated: derefInt64(health.ReallocatedSectors),
		hours:       derefInt64(health.PowerOnHours),
	})
}

func classifyUDisksNVMe(nvmeProps, attrs map[string]any) DiskHealth {
	health := DiskHealth{
		Media: MediaSolidState,
	}

	if tempK := propUint64(nvmeProps, "SmartTemperature"); tempK > 0 {
		health.TemperatureCelsius = intPtr(celsiusFromKelvinFloat(float64(tempK)))
	}
	if hours, ok := propUint64OK(nvmeProps, "SmartPowerOnHours"); ok {
		health.PowerOnHours = int64Ptr(int64(hours))
	}

	warnings := propStringSlice(nvmeProps, "SmartCriticalWarning")
	percentUsed := int(propUint64(attrs, "percent_used"))
	mediaErrors := propUint64(attrs, "media_errors")
	failed := len(warnings) > 0 || mediaErrors > 0
	if failed {
		health.SmartStatus = SmartFailed
	} else {
		health.SmartStatus = SmartPassed
	}

	return finalizeSmartHealth(health, smartVerdictInput{
		failed:      failed,
		percentUsed: percentUsed,
		hours:       derefInt64(health.PowerOnHours),
	})
}

type smartVerdictInput struct {
	failed      bool
	pendingBad  bool
	reallocated int64
	percentUsed int
	hours       int64
}

func finalizeSmartHealth(health DiskHealth, in smartVerdictInput) DiskHealth {
	switch {
	case in.failed:
		health.Verdict = HealthReplaceSoon
		health.Reason = ReasonReplaceFailed
	case in.pendingBad:
		health.Verdict = HealthReplaceSoon
		health.Reason = ReasonReplaceSectors
	case in.percentUsed >= ssdReplacePercent:
		health.Verdict = HealthReplaceSoon
		health.Reason = ReasonReplaceWear
	case in.reallocated > 0:
		health.Verdict = HealthWatch
		health.Reason = ReasonWatchSectors
	case in.percentUsed >= ssdWatchPercent:
		health.Verdict = HealthWatch
		health.Reason = ReasonWatchWear
	case in.hours >= heavilyUsedHours:
		health.Verdict = HealthWatch
		health.Reason = ReasonWatchHours
	default:
		health.Verdict = HealthHealthy
		health.Reason = ReasonHealthy
	}
	return health
}

func ataPowerOnHours(attr udisksATAAttribute) (int64, bool) {
	if attr.Pretty < 0 {
		return 0, false
	}
	switch attr.PrettyUnit {
	case ataPrettyUnitMilliseconds:
		return attr.Pretty / 3_600_000, true
	case ataPrettyUnitDimensionless, 0:
		return attr.Pretty, true
	default:
		return 0, false
	}
}

func celsiusFromKelvinFloat(tempK float64) int {
	return int(math.Round(tempK - 273.15))
}

func derefInt64(p *int64) int64 {
	if p == nil {
		return 0
	}
	return *p
}

func decodeDBusPathBytes(b []byte) string {
	if i := bytes.IndexByte(b, 0); i >= 0 {
		b = b[:i]
	}
	return string(b)
}

func propString(m map[string]any, key string) string {
	v, ok := m[key]
	if !ok {
		return ""
	}
	s, _ := v.(string)
	return s
}

func propBool(m map[string]any, key string) bool {
	v, _ := propBoolOK(m, key)
	return v
}

func propBoolOK(m map[string]any, key string) (bool, bool) {
	v, ok := m[key]
	if !ok {
		return false, false
	}
	b, ok := v.(bool)
	return b, ok
}

func propBytes(m map[string]any, key string) []byte {
	v, ok := m[key]
	if !ok {
		return nil
	}
	b, _ := v.([]byte)
	return b
}

func propBytesSlice(m map[string]any, key string) [][]byte {
	v, ok := m[key]
	if !ok {
		return nil
	}
	b, _ := v.([][]byte)
	return b
}

func propStringSlice(m map[string]any, key string) []string {
	v, ok := m[key]
	if !ok {
		return nil
	}
	s, _ := v.([]string)
	return s
}

func propFloat64(m map[string]any, key string) float64 {
	v, ok := m[key]
	if !ok {
		return 0
	}
	switch n := v.(type) {
	case float64:
		return n
	case float32:
		return float64(n)
	case int:
		return float64(n)
	case int64:
		return float64(n)
	case uint64:
		return float64(n)
	default:
		return 0
	}
}

func propUint64(m map[string]any, key string) uint64 {
	v, _ := propUint64OK(m, key)
	return v
}

func propUint64OK(m map[string]any, key string) (uint64, bool) {
	v, ok := m[key]
	if !ok {
		return 0, false
	}
	switch n := v.(type) {
	case uint64:
		return n, true
	case uint32:
		return uint64(n), true
	case uint16:
		return uint64(n), true
	case uint8:
		return uint64(n), true
	case uint:
		return uint64(n), true
	case int64:
		if n >= 0 {
			return uint64(n), true
		}
	case int32:
		if n >= 0 {
			return uint64(n), true
		}
	case int:
		if n >= 0 {
			return uint64(n), true
		}
	}
	return 0, false
}

func propInt32OK(m map[string]any, key string) (int32, bool) {
	v, ok := m[key]
	if !ok {
		return 0, false
	}
	switch n := v.(type) {
	case int32:
		return n, true
	case int:
		return int32(n), true
	case int64:
		return int32(n), true
	default:
		return 0, false
	}
}

func propInt64OK(m map[string]any, key string) (int64, bool) {
	v, ok := m[key]
	if !ok {
		return 0, false
	}
	switch n := v.(type) {
	case int64:
		return n, true
	case int32:
		return int64(n), true
	case int:
		return int64(n), true
	case uint64:
		return int64(n), true
	default:
		return 0, false
	}
}
