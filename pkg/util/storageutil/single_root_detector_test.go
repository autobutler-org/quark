package storageutil

import "testing"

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
