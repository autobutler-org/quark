package storageutil

import (
	"context"
	"errors"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/sys/unix"
)

func TestBytesToKB(t *testing.T) {
	tests := []struct {
		name     string
		input    uint64
		expected float64
	}{
		{"zero", 0, 0},
		{"1024 bytes = 1 KB", 1024, 1.0},
		{"1 byte", 1, 1.0 / 1024},
		{"1048576 bytes = 1024 KB", 1048576, 1024.0},
		{"large value", 1099511627776, 1073741824.0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := BytesToKB(tt.input)
			if math.Abs(got-tt.expected) > 1e-9 {
				t.Errorf("BytesToKB(%d) = %v, want %v", tt.input, got, tt.expected)
			}
		})
	}
}

func TestBytesToMB(t *testing.T) {
	tests := []struct {
		name     string
		input    uint64
		expected float64
	}{
		{"zero", 0, 0},
		{"1048576 bytes = 1 MB", 1048576, 1.0},
		{"1024 bytes", 1024, 1.0 / 1024},
		{"1 GB in bytes", 1073741824, 1024.0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := BytesToMB(tt.input)
			if math.Abs(got-tt.expected) > 1e-9 {
				t.Errorf("BytesToMB(%d) = %v, want %v", tt.input, got, tt.expected)
			}
		})
	}
}

func TestApplySimpleCategorization_CountsVersionHistoryOnItsOwn(t *testing.T) {
	mountPoint := t.TempDir()
	filesDir, err := GetFilesDirForDevice(mountPoint)
	if err != nil {
		t.Fatal(err)
	}
	write := func(rel string, size int) {
		full := filepath.Join(filesDir, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, make([]byte, size), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("docs/a.qdoc", 10)
	write("docs/"+VersionsDirName+"/a.qdoc/20261005T101530Z-3f9a0c1d.snap", 7)
	write("docs/"+VersionsDirName+"/a.qdoc/index.json", 3)

	d := Device{MountPoint: mountPoint}
	d.ApplySimpleCategorization()
	if d.Categories["versions"] != 10 || d.Categories["documents"] != 10 {
		t.Errorf("categories = %v, want 10 bytes of versions and 10 of documents", d.Categories)
	}
}

func TestIsOSMetadataName(t *testing.T) {
	yes := []string{
		".DS_Store",
		"._photo.jpg",
		"._",
		"desktop.ini",
		"Desktop.ini",
		"DESKTOP.INI",
		"Thumbs.db",
		"thumbs.db",
		"THUMBS.DB",
	}
	for _, name := range yes {
		if !IsOSMetadataName(name) {
			t.Errorf("IsOSMetadataName(%q) = false, want true", name)
		}
	}

	no := []string{
		"",
		".env",
		".gitignore",
		".htaccess",
		".ds_store",
		"DS_Store",
		"notes.txt",
		"my_desktop.ini",
		"Thumbs.db.bak",
		".trash",
	}
	for _, name := range no {
		if IsOSMetadataName(name) {
			t.Errorf("IsOSMetadataName(%q) = true, want false", name)
		}
	}
}

// #2047: the Devices page led with "Root Volume", which is what a Linux admin
// panel calls the disk it booted from and not what a household owner calls
// the storage inside their Quark.
func TestRootDeviceName(t *testing.T) {
	cases := []struct {
		name       string
		mountPoint string
		want       string
	}{
		{"the appliance's own root", "/", "Built-in storage"},
		{"an unset mount point", "", "Built-in storage"},
		{"a relative nothing", ".", "Built-in storage"},
		{"a named mount keeps its name", "/mnt/photos", "photos"},
		{"a trailing slash does not change the name", "/mnt/photos/", "photos"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := rootDeviceName(tc.mountPoint); got != tc.want {
				t.Errorf("rootDeviceName(%q) = %q, want %q", tc.mountPoint, got, tc.want)
			}
		})
	}
}

func TestSingleRootDetector_ExposesOnlyInternalRoot(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	if err := SetupFilesDir(); err != nil {
		t.Fatalf("SetupFilesDir: %v", err)
	}

	d := NewSingleRootDetector()
	devices, err := d.DetectDevices()
	if err != nil {
		t.Fatalf("DetectDevices: %v", err)
	}
	if len(devices) != 1 {
		t.Fatalf("DetectDevices returned %d devices, want 1", len(devices))
	}
	if !devices[0].IsInternal || devices[0].UsbInfo != nil {
		t.Errorf("device = %+v, want internal root with nil UsbInfo", devices[0])
	}

	rd, ok := d.(rootDetector)
	if !ok {
		t.Fatal("NewSingleRootDetector does not implement rootDetector")
	}
	roots, err := rd.DetectRoots()
	if err != nil {
		t.Fatalf("DetectRoots: %v", err)
	}
	if len(roots) != 1 || !roots[0].IsInternal || roots[0].UsbInfo != nil {
		t.Errorf("DetectRoots = %+v, want single internal root", roots)
	}
}

func TestCustomFileInfo_WithName(t *testing.T) {
	cases := []struct {
		name string
		in   string
		want string
	}{
		{"adds trailing slash", "photos", "photos/"},
		{"preserves existing slash", "photos/", "photos/"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			info := NewCustomFileInfo().WithName(tc.in)
			if info.Name() != tc.want {
				t.Errorf("Name() = %q, want %q", info.Name(), tc.want)
			}
			if !info.IsDir() {
				t.Error("expected IsDir() true for name ending with /")
			}
		})
	}
}

type stubPartition struct {
	mountPath string
	mountErr  error
}

func (p stubPartition) FsType() string { return "ext4" }
func (p stubPartition) Mount(context.Context) (string, error) {
	if p.mountErr != nil {
		return "", p.mountErr
	}
	return p.mountPath, nil
}
func (p stubPartition) Unmount(context.Context) error { return nil }
func (p stubPartition) MountPath() (string, error)    { return "", errors.New("not mounted") }
func (p stubPartition) Path() string                  { return "/dev/fake1" }
func (p stubPartition) SizeBytes() (int, error)       { return 1 << 30, nil }
func (p stubPartition) Stat() (*unix.Statfs_t, error) { return nil, errors.New("not mounted") }

type stubUsbDevice struct {
	serial    string
	mountPath string
	partition Partition
}

func (d stubUsbDevice) GetPath() string                 { return "/org/freedesktop/UDisks2/drives/fake" }
func (d stubUsbDevice) GetVendorID() string             { return "" }
func (d stubUsbDevice) GetProductID() string            { return "" }
func (d stubUsbDevice) GetManufacturer() string         { return "Fake" }
func (d stubUsbDevice) GetProduct() string              { return "Drive" }
func (d stubUsbDevice) GetSerial() string               { return d.serial }
func (d stubUsbDevice) GetMountPath() string            { return d.mountPath }
func (d stubUsbDevice) BlockDevicePath() (string, bool) { return "/dev/fake", true }
func (d stubUsbDevice) IsStorageDevice() bool           { return true }
func (d stubUsbDevice) Partitions() ([]Partition, error) {
	return []Partition{d.partition}, nil
}

func TestAutoMountDevice_FailureCarriesMountError(t *testing.T) {
	dev := stubUsbDevice{
		serial:    "fake-serial",
		partition: stubPartition{mountErr: errors.New("udisks2 Filesystem.Mount: wrong fs type, boom")},
	}

	_, err := AutoMountDevice(dev)
	if err == nil {
		t.Fatal("AutoMountDevice succeeded with a failing mount")
	}
	for _, want := range []string{"failed to mount device", "wrong fs type, boom"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("error %q does not contain %q", err, want)
		}
	}
}

func TestAutoMountDevice_SuccessInitializesDataDir(t *testing.T) {
	mountDir := t.TempDir()
	dev := stubUsbDevice{
		serial:    "SER-123",
		partition: stubPartition{mountPath: mountDir},
	}

	res, err := AutoMountDevice(dev)
	if err != nil {
		t.Fatalf("AutoMountDevice: %v", err)
	}
	if res == nil || res.Serial != "SER-123" || res.MountTargetPath != mountDir {
		t.Fatalf("result = %+v, want serial SER-123 at %s", res, mountDir)
	}
	filesDir := filepath.Join(mountDir, "quark", "data", "files")
	if _, err := os.Stat(filesDir); err != nil {
		t.Errorf("expected data files dir at %s: %v", filesDir, err)
	}
}

func TestAutoMountDevice_AlreadyMountedIsNoOp(t *testing.T) {
	dev := stubUsbDevice{
		serial:    "SER-123",
		mountPath: "/media/quark/SER-123",
		partition: stubPartition{mountErr: errors.New("should not be called")},
	}
	res, err := AutoMountDevice(dev)
	if err != nil || res != nil {
		t.Fatalf("AutoMountDevice(already mounted) = %+v, %v; want nil, nil", res, err)
	}
}

// roPartition records how it was mounted.
type roPartition struct {
	stubPartition
	calls *[]string
}

func (p roPartition) MountReadOnly(context.Context) (string, error) {
	*p.calls = append(*p.calls, "ro")
	return p.mountPath, nil
}

func (p roPartition) Mount(ctx context.Context) (string, error) {
	*p.calls = append(*p.calls, "rw")
	return p.stubPartition.Mount(ctx)
}

func (p roPartition) Unmount(context.Context) error {
	*p.calls = append(*p.calls, "unmount")
	return nil
}

func TestAutoMountDeviceForRestore_BackupDriveStaysReadOnlyAndUntouched(t *testing.T) {
	mountDir := t.TempDir()
	repo := filepath.Join(mountDir, "quark", "data", "files", BackupsDir, "restic")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(repo, "config"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	var calls []string
	dev := stubUsbDevice{serial: "BK-1", partition: roPartition{stubPartition{mountPath: mountDir}, &calls}}

	res, err := AutoMountDeviceForRestore(dev)
	if err != nil || res == nil || res.MountTargetPath != mountDir {
		t.Fatalf("AutoMountDeviceForRestore = %+v, %v", res, err)
	}
	if len(calls) != 1 || calls[0] != "ro" {
		t.Errorf("mount calls = %v, want one read-only mount and nothing else", calls)
	}
}

func TestAutoMountDeviceForRestore_OrdinaryDriveIsRemountedForWriting(t *testing.T) {
	mountDir := t.TempDir()
	var calls []string
	dev := stubUsbDevice{serial: "USB-1", partition: roPartition{stubPartition{mountPath: mountDir}, &calls}}

	if _, err := AutoMountDeviceForRestore(dev); err != nil {
		t.Fatalf("AutoMountDeviceForRestore: %v", err)
	}
	if got := filepath.Join(calls...); got != filepath.Join("ro", "unmount", "rw") {
		t.Errorf("mount calls = %v, want read-only, unmount, then the ordinary mount", calls)
	}
	if _, err := os.Stat(filepath.Join(mountDir, "quark", "data", "files")); err != nil {
		t.Errorf("the ordinary drive got no files directory: %v", err)
	}
}

func TestHoldsQuarkBackup_LegacyFolderBackup(t *testing.T) {
	mountDir := t.TempDir()
	if HoldsQuarkBackup(mountDir) {
		t.Fatal("an empty drive holds no backup")
	}
	run := filepath.Join(mountDir, "quark", "data", "files", BackupsDir, "2026-01-02 03.04")
	if err := os.MkdirAll(run, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(run, "backup_manifest.json"), []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	if !HoldsQuarkBackup(mountDir) {
		t.Error("a drive with a legacy folder backup was not recognized")
	}
}

// sizedPartition is a partition with a fixed filesystem type and size.
type sizedPartition struct {
	path   string
	fsType string
	size   int
}

func (p sizedPartition) FsType() string                        { return p.fsType }
func (p sizedPartition) Mount(context.Context) (string, error) { return "", nil }
func (p sizedPartition) Unmount(context.Context) error         { return nil }
func (p sizedPartition) MountPath() (string, error)            { return "", errors.New("not mounted") }
func (p sizedPartition) Path() string                          { return p.path }
func (p sizedPartition) SizeBytes() (int, error)               { return p.size, nil }
func (p sizedPartition) Stat() (*unix.Statfs_t, error)         { return nil, errors.New("not mounted") }

func TestPickPartition(t *testing.T) {
	const mib = 1 << 20
	cases := []struct {
		name       string
		partitions []Partition
		want       string
	}{
		{
			name: "Microsoft reserved then exFAT data (#4017)",
			partitions: []Partition{
				sizedPartition{"/dev/sda1", "", 16 * mib},
				sizedPartition{"/dev/sda2", "exfat", 953_000 * mib},
			},
			want: "/dev/sda2",
		},
		{
			name: "EFI system partition then data",
			partitions: []Partition{
				sizedPartition{"/dev/sda1", "vfat", 200 * mib},
				sizedPartition{"/dev/sda2", "ntfs", 900_000 * mib},
			},
			want: "/dev/sda2",
		},
		{
			name:       "a single partition",
			partitions: []Partition{sizedPartition{"/dev/sda1", "ext4", 32_000 * mib}},
			want:       "/dev/sda1",
		},
		{
			name:       "a whole-disk filesystem",
			partitions: []Partition{sizedPartition{"/dev/sda", "ext4", 64_000 * mib}},
			want:       "/dev/sda",
		},
		{
			name: "equal sizes keep the first",
			partitions: []Partition{
				sizedPartition{"/dev/sda1", "ext4", mib},
				sizedPartition{"/dev/sda2", "ext4", mib},
			},
			want: "/dev/sda1",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := PickPartition(tc.partitions)
			if err != nil {
				t.Fatalf("PickPartition: %v", err)
			}
			if got.Path() != tc.want {
				t.Errorf("PickPartition chose %s, want %s", got.Path(), tc.want)
			}
		})
	}
}

func TestPickPartition_NoFilesystem(t *testing.T) {
	for name, partitions := range map[string][]Partition{
		"no filesystem on any partition": {
			sizedPartition{"/dev/sda1", "", 16 << 20},
			sizedPartition{"/dev/sda2", "", 1 << 30},
		},
		"no partitions": nil,
	} {
		t.Run(name, func(t *testing.T) {
			if _, err := PickPartition(partitions); !errors.Is(err, ErrNoFilesystem) {
				t.Errorf("PickPartition = %v, want ErrNoFilesystem", err)
			}
		})
	}
}
