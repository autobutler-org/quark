package storageutil

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/sys/unix"
)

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
