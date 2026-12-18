package storageutil

import (
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
	"unicode/utf8"
)

// mockDetector is a Detector implementation for use in tests. The counter is
// mutex-guarded so concurrent callers can assert on it.
type mockDetector struct {
	devices []Device
	err     error
	delay   time.Duration
	mu      sync.Mutex
	calls   int
}

func (m *mockDetector) DetectDevices() ([]Device, error) {
	m.mu.Lock()
	m.calls++
	m.mu.Unlock()
	time.Sleep(m.delay)
	return m.devices, m.err
}

func (m *mockDetector) callCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.calls
}

// mockUsbDevice is a minimal UsbDevice implementation for use in tests.
type mockUsbDevice struct {
	serial     string
	mountPoint string
}

func (m *mockUsbDevice) GetPath() string                  { return "" }
func (m *mockUsbDevice) GetVendorID() string              { return "" }
func (m *mockUsbDevice) GetProductID() string             { return "" }
func (m *mockUsbDevice) GetManufacturer() string          { return "" }
func (m *mockUsbDevice) GetProduct() string               { return "" }
func (m *mockUsbDevice) GetSerial() string                { return m.serial }
func (m *mockUsbDevice) GetMountPath() string             { return m.mountPoint }
func (m *mockUsbDevice) BlockDevicePath() (string, bool)  { return "", false }
func (m *mockUsbDevice) IsStorageDevice() bool            { return true }
func (m *mockUsbDevice) Partitions() ([]Partition, error) { return nil, nil }

func TestStorageService_GetManagedDevices(t *testing.T) {
	tempDir := t.TempDir()
	filesDir := ConstructFilesDir(tempDir)
	if err := os.MkdirAll(filesDir, 0755); err != nil {
		t.Fatalf("failed to create files dir: %v", err)
	}

	mock := &mockDetector{
		devices: []Device{
			{Name: "test-disk", MountPoint: tempDir, IsInternal: true},
		},
	}
	svc := NewStorageService(mock)

	devices, err := svc.GetManagedDevices()
	if err != nil {
		t.Fatalf("svc.GetManagedDevices() error = %v", err)
	}
	if len(devices) != 1 {
		t.Fatalf("expected 1 managed device, got %d", len(devices))
	}
	if devices[0].Name != "test-disk" {
		t.Errorf("expected device name 'test-disk', got %q", devices[0].Name)
	}
}

// Device detection shells out once per volume on macOS, and every file request
// asked for the managed devices at least twice (#2191).
func TestStorageService_GetManagedDevices_Cached(t *testing.T) {
	tempDir := t.TempDir()
	if err := os.MkdirAll(ConstructFilesDir(tempDir), 0755); err != nil {
		t.Fatalf("failed to create files dir: %v", err)
	}
	mock := &mockDetector{devices: []Device{{Name: "test-disk", MountPoint: tempDir, IsInternal: true}}}
	svc := NewStorageService(mock)

	first, err := svc.GetManagedDevices()
	if err != nil {
		t.Fatalf("svc.GetManagedDevices() error = %v", err)
	}
	first[0].Name = "changed by caller"
	second, err := svc.GetManagedDevices()
	if err != nil {
		t.Fatalf("svc.GetManagedDevices() error = %v", err)
	}
	if mock.callCount() != 1 {
		t.Errorf("expected 1 detection for 2 calls, got %d", mock.callCount())
	}
	if second[0].Name != "test-disk" {
		t.Errorf("a caller's edit leaked into the cache: got %q", second[0].Name)
	}

	svc.InvalidateDeviceCache()
	if _, err := svc.GetManagedDevices(); err != nil {
		t.Fatalf("svc.GetManagedDevices() error = %v", err)
	}
	if mock.callCount() != 2 {
		t.Errorf("expected a fresh detection after invalidation, got %d calls", mock.callCount())
	}
}

// rootsDetector counts which detection path the service took.
type rootsDetector struct {
	mockDetector
	rootCalls int
}

func (r *rootsDetector) DetectRoots() ([]Device, error) {
	r.mu.Lock()
	r.rootCalls++
	r.mu.Unlock()
	time.Sleep(r.delay)
	return r.devices, r.err
}

func (r *rootsDetector) rootCallCount() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.rootCalls
}

// File requests resolve their roots without full detection (#2195).
func TestStorageService_GetManagedRoots(t *testing.T) {
	tempDir := t.TempDir()
	devices := []Device{{MountPoint: tempDir, IsInternal: true}}

	detector := &rootsDetector{mockDetector: mockDetector{devices: devices}}
	svc := NewStorageService(detector)
	for range 2 {
		roots, err := svc.GetManagedRoots()
		if err != nil {
			t.Fatalf("svc.GetManagedRoots() error = %v", err)
		}
		if len(roots) != 1 || roots[0].FilesDir != ConstructFilesDir(GetDataDirForDevice(tempDir)) {
			t.Fatalf("svc.GetManagedRoots() = %+v, want the one device at %s", roots, tempDir)
		}
	}
	if _, err := svc.FindManagedDeviceBySerial(""); err != nil {
		t.Fatalf("svc.FindManagedDeviceBySerial() error = %v", err)
	}
	if detector.rootCallCount() != 1 || detector.callCount() != 0 {
		t.Errorf("expected 1 cached root detection and no full one, got %d and %d", detector.rootCallCount(), detector.callCount())
	}
	svc.InvalidateDeviceCache()
	if _, err := svc.GetManagedRoots(); err != nil {
		t.Fatalf("svc.GetManagedRoots() error = %v", err)
	}
	if detector.rootCallCount() != 2 {
		t.Errorf("expected a fresh root detection after invalidation, got %d", detector.rootCallCount())
	}

	// A Detector without DetectRoots falls back to full detection.
	fallback := &mockDetector{devices: devices}
	if roots, err := NewStorageService(fallback).GetManagedRoots(); err != nil || len(roots) != 1 {
		t.Fatalf("fallback GetManagedRoots() = %+v, %v", roots, err)
	}
	if fallback.callCount() != 1 {
		t.Errorf("expected the fallback to run DetectDevices once, got %d", fallback.callCount())
	}
}

// Every request that missed the cache used to run its own detection, so a
// lapse under load stampeded into one subprocess-heavy scan per request
// (#2197). One detection per lapse serves every waiter.
func TestStorageService_ConcurrentMissesDetectOnce(t *testing.T) {
	tempDir := t.TempDir()
	if err := os.MkdirAll(ConstructFilesDir(tempDir), 0755); err != nil {
		t.Fatalf("failed to create files dir: %v", err)
	}
	detector := &rootsDetector{mockDetector: mockDetector{
		devices: []Device{{Name: "test-disk", MountPoint: tempDir, IsInternal: true}},
		delay:   20 * time.Millisecond,
	}}
	svc := NewStorageService(detector)

	var wg sync.WaitGroup
	for range 15 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if devices, err := svc.GetManagedDevices(); err != nil || len(devices) != 1 {
				t.Errorf("svc.GetManagedDevices() = %+v, %v", devices, err)
			}
			if roots, err := svc.GetManagedRoots(); err != nil || len(roots) != 1 {
				t.Errorf("svc.GetManagedRoots() = %+v, %v", roots, err)
			}
		}()
	}
	wg.Wait()

	if got := detector.callCount(); got != 1 {
		t.Errorf("expected 1 full detection for 15 concurrent callers, got %d", got)
	}
	if got := detector.rootCallCount(); got != 1 {
		t.Errorf("expected 1 root detection for 15 concurrent callers, got %d", got)
	}
}

// blockingDetector pauses inside its first detection so a test can invalidate
// mid-flight. It reads the devices before pausing, so the paused detection
// returns what was mounted when it started, not what the test swaps in.
type blockingDetector struct {
	mockDetector
	once    sync.Once
	started chan struct{}
	release chan struct{}
}

func (b *blockingDetector) DetectDevices() ([]Device, error) {
	devices, err := b.mockDetector.DetectDevices()
	b.once.Do(func() {
		close(b.started)
		<-b.release
	})
	return devices, err
}

// A detection that started before an invalidation predates whatever the caller
// invalidated for, so it must not be the answer later callers see.
func TestStorageService_InvalidateDuringDetection(t *testing.T) {
	before, after := t.TempDir(), t.TempDir()
	for _, dir := range []string{before, after} {
		if err := os.MkdirAll(ConstructFilesDir(dir), 0755); err != nil {
			t.Fatalf("failed to create files dir: %v", err)
		}
	}
	detector := &blockingDetector{
		mockDetector: mockDetector{devices: []Device{{Name: "before", MountPoint: before}}},
		started:      make(chan struct{}),
		release:      make(chan struct{}),
	}
	svc := NewStorageService(detector)

	done := make(chan struct{})
	go func() {
		defer close(done)
		if _, err := svc.GetManagedDevices(); err != nil {
			t.Errorf("svc.GetManagedDevices() error = %v", err)
		}
	}()

	<-detector.started
	svc.InvalidateDeviceCache()
	detector.devices = []Device{{Name: "after", MountPoint: after}}
	close(detector.release)
	<-done

	devices, err := svc.GetManagedDevices()
	if err != nil {
		t.Fatalf("svc.GetManagedDevices() error = %v", err)
	}
	if len(devices) != 1 || devices[0].Name != "after" {
		t.Errorf("svc.GetManagedDevices() = %+v, want the device detected after invalidation", devices)
	}
	if got := detector.callCount(); got != 2 {
		t.Errorf("expected the invalidated detection to be discarded and re-run, got %d detections", got)
	}
}

// A failed detection is not cached, so the next call tries again.
func TestStorageService_DetectionErrorNotCached(t *testing.T) {
	tempDir := t.TempDir()
	if err := os.MkdirAll(ConstructFilesDir(tempDir), 0755); err != nil {
		t.Fatalf("failed to create files dir: %v", err)
	}
	detector := &mockDetector{
		devices: []Device{{Name: "test-disk", MountPoint: tempDir, IsInternal: true}},
		err:     errors.New("detection failed"),
	}
	svc := NewStorageService(detector)

	if _, err := svc.GetManagedDevices(); err == nil {
		t.Fatal("svc.GetManagedDevices() = nil error, want the detector's failure")
	}
	detector.err = nil
	devices, err := svc.GetManagedDevices()
	if err != nil {
		t.Fatalf("svc.GetManagedDevices() error = %v", err)
	}
	if len(devices) != 1 {
		t.Errorf("svc.GetManagedDevices() = %+v, want the device detected after the failure", devices)
	}
	if got := detector.callCount(); got != 2 {
		t.Errorf("expected the failure not to be cached, got %d detections", got)
	}
}

func TestStorageService_IsolatedFromDefault(t *testing.T) {
	// Constructing a StorageService with a mock should return a non-nil instance.
	mock := &mockDetector{}
	svc := NewStorageService(mock)
	if svc == nil {
		t.Fatal("expected non-nil StorageService")
	}
}

func TestStorageService_FindManagedDeviceBySerial(t *testing.T) {
	tempDir := t.TempDir()
	filesDir := ConstructFilesDir(tempDir)
	if err := os.MkdirAll(filesDir, 0755); err != nil {
		t.Fatalf("failed to create files dir: %v", err)
	}

	serial := "ABC123"
	usbInfo := &mockUsbDevice{serial: serial, mountPoint: tempDir}
	mock := &mockDetector{
		devices: []Device{
			{Name: "usb-disk", MountPoint: tempDir, IsInternal: false, UsbInfo: usbInfo},
		},
	}
	svc := NewStorageService(mock)

	device, err := svc.FindManagedDeviceBySerial(serial)
	if err != nil {
		t.Fatalf("FindManagedDeviceBySerial() error = %v", err)
	}
	if device == nil {
		t.Fatal("expected to find device, got nil")
	}
	if device.Name != "usb-disk" {
		t.Errorf("expected 'usb-disk', got %q", device.Name)
	}
}

func TestStorageService_FindManagedDeviceBySerial_EmptySerial(t *testing.T) {
	tempDir := t.TempDir()
	filesDir := ConstructFilesDir(tempDir)
	if err := os.MkdirAll(filesDir, 0755); err != nil {
		t.Fatalf("failed to create files dir: %v", err)
	}

	mock := &mockDetector{
		devices: []Device{
			{Name: "internal", MountPoint: tempDir, IsInternal: true},
		},
	}
	svc := NewStorageService(mock)

	// Empty serial should return first internal device
	device, err := svc.FindManagedDeviceBySerial("")
	if err != nil {
		t.Fatalf("FindManagedDeviceBySerial() error = %v", err)
	}
	if device == nil {
		t.Fatal("expected to find internal device, got nil")
	}
	if device.Name != "internal" {
		t.Errorf("expected 'internal', got %q", device.Name)
	}
}

func TestGetDataDirForDevice(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	wantSystem := GetDataDir()
	cases := []struct {
		name       string
		mountPoint string
		want       string
	}{
		{"system root", "/", wantSystem},
		{"macOS system volume", "/System/Volumes/Data", wantSystem},
		{"external device", "/Volumes/External", "/Volumes/External/quark/data"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := GetDataDirForDevice(tc.mountPoint); got != tc.want {
				t.Errorf("GetDataDirForDevice(%q) = %q, want %q", tc.mountPoint, got, tc.want)
			}
		})
	}
}

func TestDetermineFileTypeFromPath(t *testing.T) {
	tests := []struct {
		path     string
		expected FileType
	}{
		{"document.pdf", FileTypePDF},
		{"presentation.pptx", FileTypeSlideshow},
		{"macros.pptm", FileTypeSlideshow},
		{"show.ppsx", FileTypeSlideshow},
		// OpenDocument presentations are classified as slideshows (#3275).
		{"deck.odp", FileTypeSlideshow},
		{"DECK.ODP", FileTypeSlideshow},
		// Legacy binary .ppt has no reader and stays generic (#3268).
		{"presentation.ppt", FileTypeGeneric},
		{"photo.png", FileTypeImage},
		// SVG is XML, not a raster codec — it must not land in the image
		// bucket that feeds thumbnails and JPEG conversion (#1806).
		{"logo.svg", FileTypeSvg},
		{"LOGO.SVG", FileTypeSvg},
		{"photo.jpg", FileTypeImage},
		{"photo.jpeg", FileTypeImage},
		{"video.mp4", FileTypeVideo},
		{"video.mov", FileTypeVideo},
		{"video.mkv", FileTypeVideo},
		{"video.webm", FileTypeVideo},
		{"video.avi", FileTypeVideo},
		{"video.wmv", FileTypeVideo},
		{"video.flv", FileTypeVideo},
		{"book.epub", FileTypeEpub},
		{"novel.fb2", FileTypeFB2},
		{"novel.fb2.zip", FileTypeFB2},
		{"novel.fbz", FileTypeFB2},
		{"NOVEL.FB2.ZIP", FileTypeFB2},
		{"book.mobi", FileTypeMobi},
		{"book.azw3", FileTypeMobi},
		{"book.azw", FileTypeMobi},
		{"BOOK.AZW3", FileTypeMobi},
		{"document.docx", FileTypeDocx},
		{"macros.docm", FileTypeDocx},
		{"letter.odt", FileTypeDocx},
		{"letter.rtf", FileTypeDocx},
		{"notes.qdoc", FileTypeQdoc},
		{"budget.qsheet", FileTypeQsheet},
		{"deck.qslide", FileTypeQslide},
		{"budget.xlsx", FileTypeXlsx},
		{"macros.xlsm", FileTypeXlsx},
		{"BUDGET.XLSX", FileTypeXlsx}, // Test case insensitivity
		// The legacy binary format is not OOXML, so it stays unclassified
		// rather than promising a conversion that cannot run (#1741).
		{"legacy.xls", FileTypeGeneric},
		{"archive.zip", FileTypeArchive},
		{"backup.tar.zst", FileTypeArchive},
		{"logs.txz", FileTypeArchive},
		{"comic.cbz", FileTypeCBZ},
		{"comic.cbr", FileTypeCBR},
		{"comic.cb7", FileTypeCB7},
		{"comic.cbt", FileTypeCBT},
		{"app.apk", FileTypeArchive},
		{"lib.jar", FileTypeArchive},
		{"pkg.whl", FileTypeArchive},
		{"file.txt", FileTypeText},
		{"photo.cr2", FileTypeImage},
		{"photo.cr3", FileTypeImage},
		{"photo.nef", FileTypeImage},
		{"photo.arw", FileTypeImage},
		{"photo.dng", FileTypeImage},
		{"photo.orf", FileTypeImage},
		{"photo.rw2", FileTypeImage},
		{"photo.raw", FileTypeImage},
		{"song.mp3", FileTypeAudio},
		{"track.wav", FileTypeAudio},
		{"music.flac", FileTypeAudio},
		{"clip.aac", FileTypeAudio},
		{"sound.ogg", FileTypeAudio},
		{"voice.m4a", FileTypeAudio},
		{"book.m4b", FileTypeAudio},
		{"IMAGE.PNG", FileTypeImage},     // Test case insensitivity
		{"PHOTO.CR2", FileTypeImage},     // RAW case insensitivity
		{"generic.bin", FileTypeGeneric}, // Unknown/generic type
		// Plain text
		{"readme.md", FileTypeText},
		{"notes.txt", FileTypeText},
		{"CHANGES.log", FileTypeText},
		{"config.env", FileTypeText},
		{"readme.rst", FileTypeText},
		// Code / markup (FileTypeCode)
		{"main.go", FileTypeCode},
		{"script.py", FileTypeCode},
		{"app.js", FileTypeCode},
		{"component.jsx", FileTypeCode},
		{"component.tsx", FileTypeCode},
		{"style.css", FileTypeCode},
		{"style.scss", FileTypeCode},
		{"index.html", FileTypeCode},
		{"data.json", FileTypeCode},
		{"config.yaml", FileTypeCode},
		{"config.toml", FileTypeCode},
		{"schema.sql", FileTypeCode},
		{"main.rs", FileTypeCode},
		{"App.java", FileTypeCode},
		{"Main.kt", FileTypeCode},
		{"util.swift", FileTypeCode},
		{"widget.dart", FileTypeCode},
		{"lib.c", FileTypeCode},
		{"header.h", FileTypeCode},
		{"class.cpp", FileTypeCode},
		{"setup.sh", FileTypeCode},
		{"main.rb", FileTypeCode},
		// .ts stays video (MPEG-2 transport stream)
		{"stream.ts", FileTypeVideo},
	}

	for _, tt := range tests {
		t.Run(tt.path, func(t *testing.T) {
			result := DetermineFileTypeFromPath(tt.path)
			if result != tt.expected {
				t.Errorf("DetermineFileTypeFromPath(%s) = %s; want %s", tt.path, result, tt.expected)
			}
		})
	}
}

// TestRawImageExtensions walks the one RAW list (#4200): every extension, in
// either case, is an image, is RAW, and has an image/ MIME type. Three lists
// used to disagree, so a .raf was an image with no image/ type and Photos
// left it out.
func TestRawImageExtensions(t *testing.T) {
	want := []string{
		".raw", ".cr2", ".cr3", ".nef", ".nrw", ".arw", ".srf", ".sr2", ".orf", ".rw2", ".pef", ".dng",
		".raf", ".rwl", ".x3f", ".3fr", ".iiq", ".erf", ".mrw", ".srw", ".kdc", ".dcr", ".mos",
	}
	slices.Sort(want)
	if got := RawImageExtensions(); !slices.Equal(got, want) {
		t.Fatalf("RawImageExtensions() = %v; want %v", got, want)
	}
	for _, lower := range RawImageExtensions() {
		for _, ext := range []string{lower, strings.ToUpper(lower)} {
			if got := DetermineFileTypeFromPath("photo" + ext); got != FileTypeImage {
				t.Errorf("DetermineFileTypeFromPath(photo%s) = %s; want %s", ext, got, FileTypeImage)
			}
			if !IsRawImageExtension(ext) {
				t.Errorf("IsRawImageExtension(%q) = false; want true", ext)
			}
			if got := ImageMIMETypeFromExtension(ext); !strings.HasPrefix(got, "image/") {
				t.Errorf("ImageMIMETypeFromExtension(%q) = %q; want an image/ type", ext, got)
			}
		}
	}
}

// TestRasterImageExtensions: the other image list is images that are not RAW,
// JPEG XL among them.
func TestRasterImageExtensions(t *testing.T) {
	if !slices.Contains(RasterImageExtensions(), ".jxl") {
		t.Errorf("RasterImageExtensions() = %v; want .jxl in it", RasterImageExtensions())
	}
	for _, lower := range RasterImageExtensions() {
		for _, ext := range []string{lower, strings.ToUpper(lower)} {
			if got := DetermineFileTypeFromPath("photo" + ext); got != FileTypeImage {
				t.Errorf("DetermineFileTypeFromPath(photo%s) = %s; want %s", ext, got, FileTypeImage)
			}
			if IsRawImageExtension(ext) {
				t.Errorf("IsRawImageExtension(%q) = true; want false", ext)
			}
			if got := ImageMIMETypeFromExtension(ext); !strings.HasPrefix(got, "image/") {
				t.Errorf("ImageMIMETypeFromExtension(%q) = %q; want an image/ type", ext, got)
			}
		}
	}
	for _, ext := range []string{".svg", ".mp4", ".pdf", ""} {
		if IsRawImageExtension(ext) {
			t.Errorf("IsRawImageExtension(%q) = true; want false", ext)
		}
	}
}

func TestImageMIMEType_RawFormats(t *testing.T) {
	tests := []struct {
		ext  string
		want string
	}{
		{".cr2", "image/x-canon-cr2"},
		{".cr3", "image/x-canon-cr3"},
		{".nef", "image/x-nikon-nef"},
		{".arw", "image/x-sony-arw"},
		{".dng", "image/x-adobe-dng"},
		{".orf", "image/x-olympus-orf"},
		{".rw2", "image/x-panasonic-rw2"},
		{".raw", "image/x-raw"},
		{".raf", "image/x-fuji-raf"},
		{".pef", "image/x-pentax-pef"},
		{".nrw", "image/x-nikon-nrw"},
		{".srf", "image/x-sony-srf"},
		{".sr2", "image/x-sony-sr2"},
		{".x3f", "image/x-sigma-x3f"},
		{".mrw", "image/x-minolta-mrw"},
		{".srw", "image/x-samsung-srw"},
		{".kdc", "image/x-kodak-kdc"},
		{".dcr", "image/x-kodak-dcr"},
		{".3fr", "image/x-hasselblad-3fr"},
		{".erf", "image/x-epson-erf"},
		{".mos", "image/x-leaf-mos"},
		{".iiq", "image/x-phaseone-iiq"},
		{".rwl", "image/x-leica-rwl"},
		{".jxl", "image/jxl"},
		{"JXL", "image/jxl"},
	}
	for _, tt := range tests {
		got := ImageMIMETypeFromExtension(tt.ext)
		if got != tt.want {
			t.Errorf("ImageMIMETypeFromExtension(%q) = %q; want %q", tt.ext, got, tt.want)
		}
	}
}

func TestAudioMIMETypeFromExtension(t *testing.T) {
	tests := []struct {
		extension string
		expected  string
	}{
		{extension: ".mp3", expected: "audio/mpeg"},
		{extension: ".wav", expected: "audio/wav"},
		{extension: ".flac", expected: "audio/flac"},
		{extension: ".aac", expected: "audio/aac"},
		{extension: ".ogg", expected: "audio/ogg"},
		{extension: ".m4a", expected: "audio/mp4"},
		{extension: ".m4b", expected: "audio/mp4"},
		{extension: ".wma", expected: "audio/x-ms-wma"},
		{extension: ".opus", expected: "audio/opus"},
		{extension: "mp3", expected: "audio/mpeg"},
		{extension: ".MP3", expected: "audio/mpeg"},
		{extension: " .wav ", expected: "audio/wav"},
		{extension: ".unknown", expected: "application/octet-stream"},
		{extension: "", expected: "application/octet-stream"},
	}

	for _, tt := range tests {
		t.Run(tt.extension, func(t *testing.T) {
			result := AudioMIMETypeFromExtension(tt.extension)
			if result != tt.expected {
				t.Errorf("AudioMIMETypeFromExtension(%q) = %q; want %q", tt.extension, result, tt.expected)
			}
		})
	}
}

func TestGetFolderSize(t *testing.T) {
	tmpDir := t.TempDir()

	// Create test files
	os.WriteFile(filepath.Join(tmpDir, "file1.txt"), []byte("12345"), 0644)
	os.WriteFile(filepath.Join(tmpDir, "file2.txt"), []byte("67890"), 0644)

	size, err := GetFolderSize(tmpDir)
	if err != nil {
		t.Fatalf("GetFolderSize failed: %v", err)
	}

	if size != 10 {
		t.Errorf("Expected size 10, got %d", size)
	}
}

func TestGetFolderSize_WithSubdirectories(t *testing.T) {
	tmpDir := t.TempDir()

	os.WriteFile(filepath.Join(tmpDir, "file1.txt"), []byte("abc"), 0644)

	subDir := filepath.Join(tmpDir, "subdir")
	os.Mkdir(subDir, 0755)
	os.WriteFile(filepath.Join(subDir, "file2.txt"), []byte("defgh"), 0644)

	size, err := GetFolderSize(tmpDir)
	if err != nil {
		t.Fatalf("GetFolderSize failed: %v", err)
	}

	// Should be 3 + 5 = 8 bytes
	if size != 8 {
		t.Errorf("Expected size 8, got %d", size)
	}
}

func TestInitializeDeviceDataDir(t *testing.T) {
	// Create a temporary directory to use as a mount point
	tempDir := t.TempDir()

	err := InitializeDeviceDataDir(tempDir)
	if err != nil {
		t.Fatalf("InitializeDeviceDataDir() error = %v", err)
	}

	// Verify the directory structure was created
	// For external devices, the path is: mountPoint/quark/data/files
	dataDir := filepath.Join(tempDir, "quark", "data")
	filesDir := ConstructFilesDir(dataDir)
	if _, err := os.Stat(filesDir); os.IsNotExist(err) {
		t.Errorf("Expected files directory to be created at %s", filesDir)
	}
}

func TestInitializeDeviceDataDir_AlreadyExists(t *testing.T) {
	// Create a temporary directory with existing structure
	tempDir := t.TempDir()
	dataDir := filepath.Join(tempDir, "quark", "data")
	filesDir := ConstructFilesDir(dataDir)
	if err := os.MkdirAll(filesDir, 0755); err != nil {
		t.Fatalf("Failed to create test directory: %v", err)
	}

	// Should succeed even if directory already exists
	err := InitializeDeviceDataDir(tempDir)
	if err != nil {
		t.Errorf("InitializeDeviceDataDir() should succeed when directory exists, got error: %v", err)
	}
}

func TestDetermineFileTypeFromPath_EmptyOrSlashPath(t *testing.T) {
	// Test that "" and "/" are treated as folders
	tests := []struct {
		path string
	}{
		{""},
		{"/"},
	}

	for _, tt := range tests {
		t.Run(tt.path, func(t *testing.T) {
			result := DetermineFileTypeFromPath(tt.path)
			if result != FileTypeFolder {
				t.Errorf("DetermineFileTypeFromPath(%q) = %s; want %s", tt.path, result, FileTypeFolder)
			}
		})
	}
}

func TestDetermineFileTypeFromPath_DoesNotStat(t *testing.T) {
	// A path names a VFS entry, not a host path, so an existing directory is
	// not a folder by its name alone: callers check IsDir (#3720).
	tempDir := t.TempDir()

	result := DetermineFileTypeFromPath(tempDir)
	if result != FileTypeGeneric {
		t.Errorf("DetermineFileTypeFromPath(%s) = %s; want %s", tempDir, result, FileTypeGeneric)
	}
}

// writeFileAt creates parent directories as needed and writes content.
func writeFileAt(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatalf("failed to create parent directories for %s: %v", path, err)
	}
	if err := os.WriteFile(path, []byte(content), 0644); err != nil {
		t.Fatalf("failed to write %s: %v", path, err)
	}
}

// requireFileContent asserts the file exists with exactly the given content.
func requireFileContent(t *testing.T, path, want string) {
	t.Helper()
	got, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("expected %s to exist: %v", path, err)
	}
	if string(got) != want {
		t.Errorf("%s content mismatch: got %q, want %q", path, string(got), want)
	}
}

// TestSetupFilesDir checks the startup setup creates the storage root and
// leaves an existing one alone.
func TestSetupFilesDir(t *testing.T) {
	dataDir := t.TempDir()
	writeFileAt(t, filepath.Join(ConstructFilesDir(dataDir), "keep.txt"), "keep me")

	if err := setupFilesDirIn(dataDir); err != nil {
		t.Fatalf("setupFilesDirIn returned an unexpected error: %v", err)
	}
	requireFileContent(t, filepath.Join(ConstructFilesDir(dataDir), "keep.txt"), "keep me")

	fresh := t.TempDir()
	if err := setupFilesDirIn(fresh); err != nil {
		t.Fatalf("setupFilesDirIn returned an unexpected error: %v", err)
	}
	info, err := os.Stat(ConstructFilesDir(fresh))
	if err != nil {
		t.Fatalf("files directory should exist: %v", err)
	}
	if !info.IsDir() {
		t.Errorf("files storage path should be a directory")
	}
}

// TestGetFilesDirForDeviceUsesFilesName pins the on-disk name for external
// devices.
func TestGetFilesDirForDeviceUsesFilesName(t *testing.T) {
	mountPoint := t.TempDir()
	deviceDataDir := GetDataDirForDevice(mountPoint)

	filesDir, err := GetFilesDirForDevice(mountPoint)
	if err != nil {
		t.Fatalf("GetFilesDirForDevice returned an error: %v", err)
	}

	if want := ConstructFilesDir(deviceDataDir); filesDir != want {
		t.Errorf("files dir mismatch: got %q, want %q", filesDir, want)
	}
	if filepath.Base(filesDir) != "files" {
		t.Errorf("device storage dir should be named files, got %q", filepath.Base(filesDir))
	}
}

// --- Impl function tests (using dependency injection) ---

func TestNumberedName(t *testing.T) {
	for _, tc := range []struct {
		name string
		n    int
		want string
	}{
		{"a.txt", 0, "a.txt"},
		{"a.txt", 2, "a_(2).txt"},
		{"archive.tar.gz", 1, "archive.tar_(1).gz"},
		{"README", 1, "README_(1)"},
		{".env", 1, "file_(1).env"},
	} {
		if got := NumberedName(tc.name, tc.n); got != tc.want {
			t.Errorf("NumberedName(%q, %d) = %q, want %q", tc.name, tc.n, got, tc.want)
		}
	}
}

// An upload's name is made safe for every drive before it is compared or
// written (#4212).
func TestSafeFileName(t *testing.T) {
	long := strings.Repeat("é", 200) + ".HEIC"
	for _, tc := range []struct {
		name, in, want string
	}{
		{"plain", "IMG_0001.HEIC", "IMG_0001.HEIC"},
		{"FAT characters", `a:b*c?"d<e>f|g\h.jpg`, "a_b_c__d_e_f_g_h.jpg"},
		{"control characters", "a\tb\x7f.txt", "a_b_.txt"},
		{"trailing dots and spaces", "notes. . ", "notes"},
		{"nothing left", "...", "file"},
		{"dotfile", ".env", ".env"},
		{"NFD to NFC", "Café.jpg", "Café.jpg"},
		{"too long keeps the extension", long, strings.Repeat("é", 125) + ".HEIC"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := SafeFileName(tc.in); got != tc.want {
				t.Errorf("SafeFileName(%q) = %q, want %q", tc.in, got, tc.want)
			}
		})
	}
	if got := SafeFileName(long); len(got) > MaxFileNameBytes || !utf8.ValidString(got) {
		t.Errorf("shortened name is %d bytes, valid UTF-8 %v", len(got), utf8.ValidString(got))
	}
}

func TestFoldName(t *testing.T) {
	for _, pair := range [][2]string{
		{"IMG_0001.heic", "IMG_0001.HEIC"},
		{"Café.jpg", "CAFÉ.JPG"},
	} {
		if FoldName(pair[0]) != FoldName(pair[1]) {
			t.Errorf("%q and %q fold apart", pair[0], pair[1])
		}
	}
	if FoldName("a.jpg") == FoldName("b.jpg") {
		t.Error("different names fold alike")
	}
}

// A numbered name of a name at the limit stays within it.
func TestNumberedNameStaysWithinTheLimit(t *testing.T) {
	name := strings.Repeat("a", MaxFileNameBytes-4) + ".jpg"
	got := NumberedName(name, 12)
	if len(got) != MaxFileNameBytes || !strings.HasSuffix(got, "_(12).jpg") {
		t.Errorf("NumberedName = %d bytes ending %q", len(got), got[len(got)-10:])
	}
}

// TestWaitForProbes checks that WaitForProbes returns only after the background
// disk probe GetDeviceStatuses starts has finished with the device's data
// directory: its result is cached and its scratch file is gone (#4692).
func TestWaitForProbes(t *testing.T) {
	mount := t.TempDir()
	svc := NewStorageService(&mockDetector{devices: []Device{{Name: "internal", MountPoint: mount, IsInternal: true}}})
	statuses, err := svc.GetDeviceStatuses()
	if err != nil {
		t.Fatal(err)
	}
	if len(statuses) != 1 || statuses[0].DataDir == "" {
		t.Fatalf("statuses = %+v, want one managed device", statuses)
	}
	svc.WaitForProbes()
	if _, err := os.Stat(filepath.Join(statuses[0].DataDir, ".quark-probe-tmp")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("probe file after WaitForProbes: %v", err)
	}
	if _, ok := svc.probeCache.get(statuses[0].DataDir); !ok {
		t.Fatal("probe result not cached after WaitForProbes")
	}
}

func TestGDriveCheckpointIsInternalAndNotBackedUp(t *testing.T) {
	if !IsInternalName(GDriveCheckpointFileName) {
		t.Fatalf("IsInternalName(%q) = false, want true", GDriveCheckpointFileName)
	}
	if IsBackedUpInternalName(GDriveCheckpointFileName) {
		t.Fatalf("IsBackedUpInternalName(%q) = true, want false", GDriveCheckpointFileName)
	}
}

func TestUploadStagingDirIsInternalAndNotBackedUp(t *testing.T) {
	if !IsInternalName(UploadStagingDirName) {
		t.Errorf("IsInternalName(%q) = false, want true", UploadStagingDirName)
	}
	if IsBackedUpInternalName(UploadStagingDirName) {
		t.Errorf("IsBackedUpInternalName(%q) = true, want false", UploadStagingDirName)
	}
}
