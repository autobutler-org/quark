// cspell:words udisks nvme nowakeup

package storageutil

import (
	"context"
	"errors"
	"slices"
	"sync"
	"testing"
	"time"
)

type mountCall struct {
	objectPath string
	options    map[string]any
}

type fakeUDisksTransport struct {
	mu sync.Mutex

	objects    udisksObjectMap
	objectsErr error

	mountPath  string
	mountErr   error
	mountCalls []mountCall

	unmountErr   error
	unmountCalls []mountCall

	ataAttrs       []udisksATAAttribute
	ataAttrsErr    error
	ataUpdateCalls int
	ataUpdateFn    func(objects udisksObjectMap) error

	nvmeAttrs       map[string]any
	nvmeAttrsErr    error
	nvmeUpdateCalls int
	nvmeUpdateFn    func(objects udisksObjectMap) error

	sigCh    chan udisksSignal
	watchErr error
}

func (f *fakeUDisksTransport) GetManagedObjects(context.Context) (udisksObjectMap, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.objectsErr != nil {
		return nil, f.objectsErr
	}
	return f.objects, nil
}

func (f *fakeUDisksTransport) MountFilesystem(_ context.Context, objectPath string, options map[string]any) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.mountCalls = append(f.mountCalls, mountCall{objectPath: objectPath, options: options})
	if f.mountErr != nil {
		return "", f.mountErr
	}
	return f.mountPath, nil
}

func (f *fakeUDisksTransport) UnmountFilesystem(_ context.Context, objectPath string, options map[string]any) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.unmountCalls = append(f.unmountCalls, mountCall{objectPath: objectPath, options: options})
	return f.unmountErr
}

func (f *fakeUDisksTransport) ATASmartUpdate(context.Context, string, map[string]any) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.ataUpdateCalls++
	if f.ataUpdateFn != nil {
		return f.ataUpdateFn(f.objects)
	}
	return nil
}

func (f *fakeUDisksTransport) ATASmartGetAttributes(context.Context, string, map[string]any) ([]udisksATAAttribute, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.ataAttrs, f.ataAttrsErr
}

func (f *fakeUDisksTransport) NVMeSmartUpdate(context.Context, string, map[string]any) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.nvmeUpdateCalls++
	if f.nvmeUpdateFn != nil {
		return f.nvmeUpdateFn(f.objects)
	}
	return nil
}

func (f *fakeUDisksTransport) NVMeSmartGetAttributes(context.Context, string, map[string]any) (map[string]any, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.nvmeAttrs, f.nvmeAttrsErr
}

func (f *fakeUDisksTransport) WatchSignals(context.Context) (<-chan udisksSignal, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.watchErr != nil {
		return nil, f.watchErr
	}
	return f.sigCh, nil
}

func nulBytes(s string) []byte {
	return append([]byte(s), 0)
}

func TestUDisksClient_ListUsbDevices_DiscoveryAndFiltering(t *testing.T) {
	const (
		usbDrivePath     = "/org/freedesktop/UDisks2/drives/SanDisk_Extreme_SSD_ABC123"
		wholeDiskDrive   = "/org/freedesktop/UDisks2/drives/Samsung_T7_WHOLE999"
		internalDrive    = "/org/freedesktop/UDisks2/drives/Internal_NVMe_INT1"
		opticalDrive     = "/org/freedesktop/UDisks2/drives/USB_DVD_OPT1"
		emptyReaderDrive = "/org/freedesktop/UDisks2/drives/Card_Reader_EMPTY1"
		bootUSBDrive     = "/org/freedesktop/UDisks2/drives/Boot_USB_SYS1"
	)

	transport := &fakeUDisksTransport{
		objects: udisksObjectMap{
			// Normal USB SSD with Windows MSR partition (sda1, no fs) + exFAT data partition (sda2) + sda10
			usbDrivePath: {
				udisksIfaceDrive: {
					"Vendor":         "SanDisk",
					"Model":          "Extreme SSD",
					"Serial":         "ABC123",
					"ConnectionBus":  "usb",
					"Removable":      false,
					"Optical":        false,
					"MediaAvailable": true,
					"Size":           uint64(1_000_000_000_000),
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sda": {
				udisksIfaceBlock: {
					"Device":     nulBytes("/dev/sda"),
					"Drive":      usbDrivePath,
					"Size":       uint64(1_000_000_000_000),
					"HintSystem": false,
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sda10": {
				udisksIfaceBlock: {
					"Device":  nulBytes("/dev/sda10"),
					"Drive":   usbDrivePath,
					"IdUsage": "filesystem",
					"IdType":  "ext4",
					"Size":    uint64(10 << 20),
				},
				udisksIfacePartition: {
					"Number": uint32(10),
				},
				udisksIfaceFilesystem: {
					"MountPoints": [][]byte{},
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sda1": {
				udisksIfaceBlock: {
					"Device":  nulBytes("/dev/sda1"),
					"Drive":   usbDrivePath,
					"IdUsage": "",
					"IdType":  "",
					"Size":    uint64(16 << 20),
				},
				udisksIfacePartition: {
					"Number": uint32(1),
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sda2": {
				udisksIfaceBlock: {
					"Device":  nulBytes("/dev/sda2"),
					"Drive":   usbDrivePath,
					"IdUsage": "filesystem",
					"IdType":  "exfat",
					"Size":    uint64(953_000 << 20),
				},
				udisksIfacePartition: {
					"Number": uint32(2),
				},
				udisksIfaceFilesystem: {
					"MountPoints": [][]byte{nulBytes("/media/quark/Extreme")},
				},
			},

			// Whole-disk filesystem (no partition table)
			wholeDiskDrive: {
				udisksIfaceDrive: {
					"Vendor":        "Samsung",
					"Model":         "T7",
					"Serial":        "WHOLE999",
					"ConnectionBus": "usb",
					"Removable":     false,
					"Optical":       false,
					"Size":          uint64(500 << 30),
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sdb": {
				udisksIfaceBlock: {
					"Device":  nulBytes("/dev/sdb"),
					"Drive":   wholeDiskDrive,
					"IdUsage": "filesystem",
					"IdType":  "ext4",
					"Size":    uint64(500 << 30),
				},
				udisksIfaceFilesystem: {
					"MountPoints": [][]byte{},
				},
			},

			// Internal NVMe drive (not USB — must be excluded)
			internalDrive: {
				udisksIfaceDrive: {
					"Vendor":        "WD",
					"Model":         "SN850X",
					"Serial":        "INT1",
					"ConnectionBus": "nvme",
				},
			},
			"/org/freedesktop/UDisks2/block_devices/nvme0n1": {
				udisksIfaceBlock: {
					"Device":     nulBytes("/dev/nvme0n1"),
					"Drive":      internalDrive,
					"HintSystem": true,
				},
			},

			// USB optical drive (must be excluded)
			opticalDrive: {
				udisksIfaceDrive: {
					"Model":         "USB DVD",
					"Serial":        "OPT1",
					"ConnectionBus": "usb",
					"Optical":       true,
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sr0": {
				udisksIfaceBlock: {
					"Device": nulBytes("/dev/sr0"),
					"Drive":  opticalDrive,
				},
			},

			// Empty USB SD card reader (must be excluded)
			emptyReaderDrive: {
				udisksIfaceDrive: {
					"Model":          "USB Card Reader",
					"Serial":         "EMPTY1",
					"ConnectionBus":  "usb",
					"Removable":      true,
					"MediaAvailable": false,
					"Size":           uint64(0),
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sdc": {
				udisksIfaceBlock: {
					"Device": nulBytes("/dev/sdc"),
					"Drive":  emptyReaderDrive,
					"Size":   uint64(0),
				},
			},

			// Boot USB drive marked HintSystem (must be excluded)
			bootUSBDrive: {
				udisksIfaceDrive: {
					"Model":         "Boot Stick",
					"Serial":        "SYS1",
					"ConnectionBus": "usb",
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sdd": {
				udisksIfaceBlock: {
					"Device":     nulBytes("/dev/sdd"),
					"Drive":      bootUSBDrive,
					"HintSystem": true,
				},
			},
		},
	}

	client := newUDisksClient(transport)
	devices, err := client.ListUsbDevices(context.Background())
	if err != nil {
		t.Fatalf("ListUsbDevices: %v", err)
	}
	if len(devices) != 2 {
		t.Fatalf("got %d USB devices, want 2 (ABC123 and WHOLE999)", len(devices))
	}

	// Sorted by serial: ABC123 then WHOLE999.
	ssd := devices[0]
	if ssd.GetSerial() != "ABC123" || ssd.GetManufacturer() != "SanDisk" || ssd.GetProduct() != "Extreme SSD" {
		t.Fatalf("ssd metadata = serial:%q mfg:%q prod:%q", ssd.GetSerial(), ssd.GetManufacturer(), ssd.GetProduct())
	}
	if ssd.GetMountPath() != "/media/quark/Extreme" {
		t.Errorf("ssd MountPath = %q, want /media/quark/Extreme", ssd.GetMountPath())
	}
	blockPath, ok := ssd.BlockDevicePath()
	if !ok || blockPath != "/dev/sda" {
		t.Errorf("ssd BlockDevicePath = %q, %v; want /dev/sda, true", blockPath, ok)
	}

	parts, err := ssd.Partitions()
	if err != nil {
		t.Fatalf("ssd.Partitions: %v", err)
	}
	partPaths := make([]string, len(parts))
	for i, p := range parts {
		partPaths[i] = p.Path()
	}
	if want := []string{"/dev/sda1", "/dev/sda2", "/dev/sda10"}; !slices.Equal(partPaths, want) {
		t.Errorf("partition order = %v, want %v", partPaths, want)
	}
	picked, err := PickPartition(parts)
	if err != nil {
		t.Fatalf("PickPartition: %v", err)
	}
	if picked.Path() != "/dev/sda2" || picked.FsType() != "exfat" {
		t.Errorf("PickPartition chose %q (%q), want /dev/sda2 (exfat)", picked.Path(), picked.FsType())
	}

	// Whole-disk filesystem drive
	whole := devices[1]
	if whole.GetSerial() != "WHOLE999" || whole.GetMountPath() != "" {
		t.Fatalf("whole disk = serial:%q mount:%q", whole.GetSerial(), whole.GetMountPath())
	}
	wholeParts, err := whole.Partitions()
	if err != nil {
		t.Fatalf("whole.Partitions: %v", err)
	}
	if len(wholeParts) != 1 || wholeParts[0].Path() != "/dev/sdb" || wholeParts[0].FsType() != "ext4" {
		t.Fatalf("wholeParts = %+v, want single /dev/sdb ext4", wholeParts)
	}
}

func TestUDisksClient_MountAndUnmount(t *testing.T) {
	const drivePath = "/org/freedesktop/UDisks2/drives/Test_Drive_MNT1"
	const partObjPath = "/org/freedesktop/UDisks2/block_devices/sda1"

	transport := &fakeUDisksTransport{
		mountPath: "/media/quark/MyDrive",
		objects: udisksObjectMap{
			drivePath: {
				udisksIfaceDrive: {
					"Vendor":        "Test",
					"Model":         "Drive",
					"Serial":        "MNT1",
					"ConnectionBus": "usb",
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sda": {
				udisksIfaceBlock: {
					"Device": nulBytes("/dev/sda"),
					"Drive":  drivePath,
				},
			},
			partObjPath: {
				udisksIfaceBlock: {
					"Device":  nulBytes("/dev/sda1"),
					"Drive":   drivePath,
					"IdUsage": "filesystem",
					"IdType":  "exfat",
					"Size":    uint64(64 << 30),
				},
				udisksIfacePartition: {
					"Number": uint32(1),
				},
				udisksIfaceFilesystem: {
					"MountPoints": [][]byte{},
				},
			},
		},
	}

	client := newUDisksClient(transport)
	devices, err := client.ListUsbDevices(context.Background())
	if err != nil || len(devices) != 1 {
		t.Fatalf("ListUsbDevices = %d, %v", len(devices), err)
	}
	parts, err := devices[0].Partitions()
	if err != nil || len(parts) != 1 {
		t.Fatalf("Partitions = %d, %v", len(parts), err)
	}

	mountPath, err := parts[0].Mount(context.Background())
	if err != nil {
		t.Fatalf("Mount: %v", err)
	}
	if mountPath != "/media/quark/MyDrive" {
		t.Errorf("Mount returned %q, want /media/quark/MyDrive", mountPath)
	}
	if gotPath, err := parts[0].MountPath(); err != nil || gotPath != "/media/quark/MyDrive" {
		t.Errorf("MountPath after Mount = %q, %v", gotPath, err)
	}
	if len(transport.mountCalls) != 1 || transport.mountCalls[0].objectPath != partObjPath {
		t.Fatalf("mountCalls = %+v", transport.mountCalls)
	}
	if transport.mountCalls[0].options["auth.no_user_interaction"] != true {
		t.Errorf("mount options = %+v, want auth.no_user_interaction=true", transport.mountCalls[0].options)
	}

	if err := parts[0].Unmount(context.Background()); err != nil {
		t.Fatalf("Unmount: %v", err)
	}
	if _, err := parts[0].MountPath(); err == nil {
		t.Error("MountPath after Unmount should report not mounted")
	}
	if len(transport.unmountCalls) != 1 || transport.unmountCalls[0].objectPath != partObjPath {
		t.Fatalf("unmountCalls = %+v", transport.unmountCalls)
	}
	if transport.unmountCalls[0].options["auth.no_user_interaction"] != true {
		t.Errorf("unmount options = %+v, want auth.no_user_interaction=true", transport.unmountCalls[0].options)
	}
}

func TestUDisksClient_MountErrorPropagates(t *testing.T) {
	transport := &fakeUDisksTransport{
		mountErr: errors.New("org.freedesktop.UDisks2.Error.Failed: wrong fs type"),
	}
	client := newUDisksClient(transport)
	p := &udisksPartition{
		objectPath: "/org/freedesktop/UDisks2/block_devices/sda1",
		path:       "/dev/sda1",
		fsType:     "ext4",
		client:     client,
	}
	if _, err := p.Mount(context.Background()); err == nil {
		t.Fatal("Mount succeeded despite transport error")
	}
}

func TestUDisksClient_WatchDebouncesHotplugBurst(t *testing.T) {
	const drivePath = "/org/freedesktop/UDisks2/drives/Hotplug_USB_HP1"
	sigCh := make(chan udisksSignal, 8)
	transport := &fakeUDisksTransport{
		sigCh: sigCh,
		objects: udisksObjectMap{
			drivePath: {
				udisksIfaceDrive: {
					"Vendor":        "Kingston",
					"Model":         "DataTraveler",
					"Serial":        "HP1",
					"ConnectionBus": "usb",
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sda": {
				udisksIfaceBlock: {
					"Device": nulBytes("/dev/sda"),
					"Drive":  drivePath,
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sda1": {
				udisksIfaceBlock: {
					"Device":  nulBytes("/dev/sda1"),
					"Drive":   drivePath,
					"IdUsage": "filesystem",
					"IdType":  "vfat",
					"Size":    uint64(32 << 30),
				},
				udisksIfacePartition:  {"Number": uint32(1)},
				udisksIfaceFilesystem: {"MountPoints": [][]byte{}},
			},
		},
	}

	client := newUDisksClient(transport)
	client.debounce = 25 * time.Millisecond

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	events, err := client.Watch(ctx)
	if err != nil {
		t.Fatalf("Watch: %v", err)
	}

	// Rapid burst of Drive + Block + Partition/Filesystem InterfacesAdded should
	// coalesce into a single event.
	sigCh <- udisksSignal{Name: udisksSignalInterfacesAdded, ObjectPath: drivePath, Interfaces: []string{udisksIfaceDrive}}
	sigCh <- udisksSignal{Name: udisksSignalInterfacesAdded, ObjectPath: "/org/freedesktop/UDisks2/block_devices/sda", Interfaces: []string{udisksIfaceBlock}}
	sigCh <- udisksSignal{Name: udisksSignalInterfacesAdded, ObjectPath: "/org/freedesktop/UDisks2/block_devices/sda1", Interfaces: []string{udisksIfaceBlock, udisksIfacePartition, udisksIfaceFilesystem}}

	select {
	case ev := <-events:
		if ev.Kind != UsbEventAdded {
			t.Errorf("event kind = %v, want UsbEventAdded", ev.Kind)
		}
		if len(ev.Devices) != 1 || ev.Devices[0].GetSerial() != "HP1" {
			t.Fatalf("event devices = %+v, want HP1", ev.Devices)
		}
	case <-time.After(time.Second):
		t.Fatal("timed out waiting for coalesced hotplug event")
	}

	// Unrelated ATA SMART PropertiesChanged should NOT produce an event.
	sigCh <- udisksSignal{
		Name:         udisksSignalPropertiesChanged,
		ObjectPath:   drivePath,
		Interfaces:   []string{udisksIfaceDriveATA},
		ChangedProps: []string{"SmartUpdated"},
	}
	select {
	case ev := <-events:
		t.Fatalf("unexpected event for non-storage property change: %+v", ev)
	case <-time.After(60 * time.Millisecond):
	}

	// Filesystem MountPoints PropertiesChanged should emit UsbEventChanged.
	sigCh <- udisksSignal{
		Name:         udisksSignalPropertiesChanged,
		ObjectPath:   "/org/freedesktop/UDisks2/block_devices/sda1",
		Interfaces:   []string{udisksIfaceFilesystem},
		ChangedProps: []string{"MountPoints"},
	}
	select {
	case ev := <-events:
		if ev.Kind != UsbEventChanged {
			t.Errorf("mount change event kind = %v, want UsbEventChanged", ev.Kind)
		}
	case <-time.After(time.Second):
		t.Fatal("timed out waiting for mount change event")
	}

	// Unplug InterfacesRemoved should emit UsbEventRemoved with empty list.
	transport.mu.Lock()
	transport.objects = udisksObjectMap{}
	transport.mu.Unlock()
	sigCh <- udisksSignal{
		Name:       udisksSignalInterfacesRemoved,
		ObjectPath: drivePath,
		Interfaces: []string{udisksIfaceDrive},
	}
	select {
	case ev := <-events:
		if ev.Kind != UsbEventRemoved || len(ev.Devices) != 0 {
			t.Fatalf("remove event = kind:%v len:%d, want UsbEventRemoved len 0", ev.Kind, len(ev.Devices))
		}
	case <-time.After(time.Second):
		t.Fatal("timed out waiting for remove event")
	}
}

func TestUDisksClient_UnavailableDegradesGracefully(t *testing.T) {
	transport := &fakeUDisksTransport{
		objectsErr: ErrUDisksUnavailable,
		watchErr:   ErrUDisksUnavailable,
	}
	client := newUDisksClient(transport)

	devices, err := client.ListUsbDevices(context.Background())
	if err != nil {
		t.Fatalf("ListUsbDevices when unavailable returned error: %v", err)
	}
	if len(devices) != 0 {
		t.Fatalf("ListUsbDevices = %d devices, want 0", len(devices))
	}

	ch, err := client.Watch(context.Background())
	if err != nil {
		t.Fatalf("Watch when unavailable returned error: %v", err)
	}
	if ch != nil {
		t.Fatal("Watch when unavailable returned non-nil channel")
	}

	health := client.ReadDriveHealth(context.Background(), "/dev/sda")
	if health.Verdict != HealthUnknown || health.Reason != ReasonToolMissing {
		t.Fatalf("ReadDriveHealth when unavailable = %+v, want unknown/tool-missing", health)
	}
}

func TestUDisksClient_ReadDriveHealth_ATA(t *testing.T) {
	const drivePath = "/org/freedesktop/UDisks2/drives/ATA_SSD"

	makeObjects := func(ataProps map[string]any, rotationRate int32) udisksObjectMap {
		return udisksObjectMap{
			drivePath: {
				udisksIfaceDrive: {
					"RotationRate": rotationRate,
				},
				udisksIfaceDriveATA: ataProps,
			},
			"/org/freedesktop/UDisks2/block_devices/sda": {
				udisksIfaceBlock: {
					"Device": nulBytes("/dev/sda"),
					"Drive":  drivePath,
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sda1": {
				udisksIfaceBlock: {
					"Device": nulBytes("/dev/sda1"),
					"Drive":  drivePath,
				},
			},
		}
	}

	t.Run("healthy SSD", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartSupported":      true,
				"SmartEnabled":        true,
				"SmartUpdated":        uint64(1700000000),
				"SmartFailing":        false,
				"SmartTemperature":    float64(305.15), // 32 C
				"SmartPowerOnSeconds": uint64(100 * 3600),
			}, 0),
			ataAttrs: []udisksATAAttribute{
				{ID: 5, Pretty: 0},
				{ID: 197, Pretty: 0},
				{ID: 198, Pretty: 0},
			},
		})
		health := client.ReadDriveHealth(context.Background(), "/dev/sda1")
		if health.Verdict != HealthHealthy || health.Reason != ReasonHealthy {
			t.Fatalf("health = %+v, want healthy", health)
		}
		if health.SmartStatus != SmartPassed || health.Media != MediaSolidState {
			t.Fatalf("detail = %+v", health)
		}
		if health.TemperatureCelsius == nil || *health.TemperatureCelsius != 32 {
			t.Fatalf("temp = %v, want 32", health.TemperatureCelsius)
		}
		if health.PowerOnHours == nil || *health.PowerOnHours != 100 {
			t.Fatalf("hours = %v, want 100", health.PowerOnHours)
		}
	})

	t.Run("failing spinning disk", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartSupported":      true,
				"SmartEnabled":        true,
				"SmartUpdated":        uint64(1700000000),
				"SmartFailing":        true,
				"SmartTemperature":    float64(314.15), // 41 C
				"SmartPowerOnSeconds": uint64(1200 * 3600),
			}, 7200),
			ataAttrs: []udisksATAAttribute{
				{ID: 5, Pretty: 8},
				{ID: 197, Pretty: 3},
			},
		})
		health := client.ReadDriveHealth(context.Background(), "/dev/sda")
		if health.Verdict != HealthReplaceSoon || health.Reason != ReasonReplaceFailed {
			t.Fatalf("health = %+v, want replace-soon/failed", health)
		}
		if health.SmartStatus != SmartFailed || health.Media != MediaSpinning {
			t.Fatalf("detail = %+v", health)
		}
		if health.ReallocatedSectors == nil || *health.ReallocatedSectors != 8 || health.PendingSectors == nil || *health.PendingSectors != 3 {
			t.Fatalf("sectors = %+v", health)
		}
	})

	t.Run("pending sectors replace soon", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartSupported": true,
				"SmartEnabled":   true,
				"SmartUpdated":   uint64(1700000000),
				"SmartFailing":   false,
			}, 5400),
			ataAttrs: []udisksATAAttribute{
				{ID: 5, Pretty: 0},
				{ID: 197, Pretty: 2},
			},
		})
		health := client.ReadDriveHealth(context.Background(), "/dev/sda")
		if health.Verdict != HealthReplaceSoon || health.Reason != ReasonReplaceSectors {
			t.Fatalf("health = %+v, want replace-soon/sectors", health)
		}
	})

	t.Run("reallocated sectors watch", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartSupported": true,
				"SmartEnabled":   true,
				"SmartUpdated":   uint64(1700000000),
				"SmartFailing":   false,
			}, 7200),
			ataAttrs: []udisksATAAttribute{
				{ID: 5, Pretty: 4},
			},
		})
		health := client.ReadDriveHealth(context.Background(), "/dev/sda")
		if health.Verdict != HealthWatch || health.Reason != ReasonWatchSectors {
			t.Fatalf("health = %+v, want watch/sectors", health)
		}
	})

	t.Run("heavily used hours watch", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartSupported":      true,
				"SmartEnabled":        true,
				"SmartUpdated":        uint64(1700000000),
				"SmartFailing":        false,
				"SmartPowerOnSeconds": uint64(60000 * 3600),
			}, 7200),
		})
		health := client.ReadDriveHealth(context.Background(), "/dev/sda")
		if health.Verdict != HealthWatch || health.Reason != ReasonWatchHours {
			t.Fatalf("health = %+v, want watch/hours", health)
		}
	})

	t.Run("SmartUpdated zero triggers SmartUpdate", func(t *testing.T) {
		transport := &fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartSupported": true,
				"SmartEnabled":   true,
				"SmartUpdated":   uint64(0),
				"SmartFailing":   false,
			}, 0),
		}
		transport.ataUpdateFn = func(objects udisksObjectMap) error {
			objects[drivePath][udisksIfaceDriveATA]["SmartUpdated"] = uint64(1700000123)
			return nil
		}
		client := newUDisksClient(transport)
		health := client.ReadDriveHealth(context.Background(), "/dev/sda")
		if transport.ataUpdateCalls != 1 {
			t.Fatalf("ataUpdateCalls = %d, want 1", transport.ataUpdateCalls)
		}
		if health.Verdict != HealthHealthy {
			t.Fatalf("health = %+v, want healthy after SmartUpdate", health)
		}
	})

	t.Run("SmartSupported false is unknown", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartSupported": false,
				"SmartEnabled":   false,
			}, 0),
		})
		health := client.ReadDriveHealth(context.Background(), "/dev/sda")
		if health.Verdict != HealthUnknown || health.Reason != ReasonUnreadable {
			t.Fatalf("health = %+v, want unknown", health)
		}
	})
}

func TestUDisksClient_ReadDriveHealth_NVMe(t *testing.T) {
	const drivePath = "/org/freedesktop/UDisks2/drives/NVMe_Drive"

	makeObjects := func(nvmeProps map[string]any) udisksObjectMap {
		return udisksObjectMap{
			drivePath: {
				udisksIfaceDrive:          {"RotationRate": int32(0)},
				udisksIfaceNVMeController: nvmeProps,
			},
			"/org/freedesktop/UDisks2/block_devices/nvme0n1": {
				udisksIfaceBlock: {
					"Device": nulBytes("/dev/nvme0n1"),
					"Drive":  drivePath,
				},
			},
		}
	}

	t.Run("worn NVMe replace soon and Kelvin conversion", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartUpdated":         uint64(1700000000),
				"SmartCriticalWarning": []string{},
				"SmartTemperature":     uint16(308), // 35 C
				"SmartPowerOnHours":    uint64(1000),
			}),
			nvmeAttrs: map[string]any{
				"percent_used": uint8(91),
				"media_errors": uint64(0),
			},
		})
		// Match partition path /dev/nvme0n1p2 to whole disk /dev/nvme0n1.
		health := client.ReadDriveHealth(context.Background(), "/dev/nvme0n1p2")
		if health.Verdict != HealthReplaceSoon || health.Reason != ReasonReplaceWear {
			t.Fatalf("health = %+v, want replace-soon/wear", health)
		}
		if health.TemperatureCelsius == nil || *health.TemperatureCelsius != 35 {
			t.Fatalf("temp = %v, want 35 C", health.TemperatureCelsius)
		}
		if health.Media != MediaSolidState || health.SmartStatus != SmartPassed {
			t.Fatalf("detail = %+v", health)
		}
	})

	t.Run("NVMe watch wear at 60 percent", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartUpdated":         uint64(1700000000),
				"SmartCriticalWarning": []string{},
				"SmartTemperature":     uint16(303),
				"SmartPowerOnHours":    uint64(500),
			}),
			nvmeAttrs: map[string]any{
				"percent_used": uint8(60),
				"media_errors": uint64(0),
			},
		})
		health := client.ReadDriveHealth(context.Background(), "/dev/nvme0n1")
		if health.Verdict != HealthWatch || health.Reason != ReasonWatchWear {
			t.Fatalf("health = %+v, want watch/wear", health)
		}
	})

	t.Run("NVMe critical warning fails drive", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartUpdated":         uint64(1700000000),
				"SmartCriticalWarning": []string{"reliability"},
				"SmartTemperature":     uint16(310),
				"SmartPowerOnHours":    uint64(200),
			}),
			nvmeAttrs: map[string]any{
				"percent_used": uint8(10),
				"media_errors": uint64(0),
			},
		})
		health := client.ReadDriveHealth(context.Background(), "/dev/nvme0n1")
		if health.Verdict != HealthReplaceSoon || health.Reason != ReasonReplaceFailed || health.SmartStatus != SmartFailed {
			t.Fatalf("health = %+v, want replace-soon/failed", health)
		}
	})

	t.Run("NVMe media errors fail drive", func(t *testing.T) {
		client := newUDisksClient(&fakeUDisksTransport{
			objects: makeObjects(map[string]any{
				"SmartUpdated":         uint64(1700000000),
				"SmartCriticalWarning": []string{},
				"SmartPowerOnHours":    uint64(200),
			}),
			nvmeAttrs: map[string]any{
				"percent_used": uint8(5),
				"media_errors": uint64(2),
			},
		})
		health := client.ReadDriveHealth(context.Background(), "/dev/nvme0n1")
		if health.Verdict != HealthReplaceSoon || health.Reason != ReasonReplaceFailed || health.SmartStatus != SmartFailed {
			t.Fatalf("health = %+v, want replace-soon/failed", health)
		}
	})
}
