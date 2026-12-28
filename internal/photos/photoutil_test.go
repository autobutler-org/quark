package photos

import (
	"image"
	"image/color"
	_ "image/jpeg" // Import JPEG decoder
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

func createTestImage(t *testing.T, path string, width, height int) {
	t.Helper()

	img := image.NewRGBA(image.Rect(0, 0, width, height))
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			img.Set(x, y, color.RGBA{uint8(x % 256), uint8(y % 256), 128, 255})
		}
	}

	f, err := os.Create(path)
	if err != nil {
		t.Fatalf("Failed to create test image: %v", err)
	}
	defer f.Close()

	if err := png.Encode(f, img); err != nil {
		t.Fatalf("Failed to encode test image: %v", err)
	}
}

func TestGenerateThumbnail_Crops(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name          string
		width, height int
	}{
		{"square", 200, 200},
		{"landscape", 400, 200},
		{"portrait", 200, 400},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			imagePath := filepath.Join(t.TempDir(), tc.name+".png")
			createTestImage(t, imagePath, tc.width, tc.height)

			result, err := GenerateThumbnail(GenerateThumbnailParams{FilePath: imagePath, Width: 50, Height: 50})
			if err != nil {
				t.Fatalf("GenerateThumbnail failed: %v", err)
			}
			if result.Thumbnail == nil {
				t.Fatal("Expected non-nil thumbnail")
			}
			if result.Format != "png" {
				t.Errorf("Expected format 'png', got %q", result.Format)
			}
			bounds := result.Thumbnail.Bounds()
			if bounds.Dx() != 50 || bounds.Dy() != 50 {
				t.Errorf("Expected 50x50 thumbnail, got %dx%d", bounds.Dx(), bounds.Dy())
			}
		})
	}
}

func TestFlipHorizontal(t *testing.T) {
	t.Parallel()
	img := image.NewRGBA(image.Rect(0, 0, 2, 2))
	img.Set(0, 0, color.RGBA{255, 0, 0, 255})
	img.Set(1, 0, color.RGBA{0, 255, 0, 255})

	flipped := applyExifOrientation(img, 2)

	r1, g1, _, _ := flipped.At(0, 0).RGBA()
	r2, g2, _, _ := flipped.At(1, 0).RGBA()

	if g1 <= r1 {
		t.Error("Expected left pixel to be green after horizontal flip")
	}

	if r2 <= g2 {
		t.Error("Expected right pixel to be red after horizontal flip")
	}
}

func TestFlipVertical(t *testing.T) {
	t.Parallel()
	img := image.NewRGBA(image.Rect(0, 0, 2, 2))
	img.Set(0, 0, color.RGBA{255, 0, 0, 255})
	img.Set(0, 1, color.RGBA{0, 255, 0, 255})

	flipped := applyExifOrientation(img, 4)

	r1, g1, _, _ := flipped.At(0, 0).RGBA()
	r2, g2, _, _ := flipped.At(0, 1).RGBA()

	if g1 <= r1 {
		t.Error("Expected top pixel to be green after vertical flip")
	}

	if r2 <= g2 {
		t.Error("Expected bottom pixel to be red after vertical flip")
	}
}

func TestGenerateThumbnail_Errors(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name     string
		fileName string
		content  []byte
	}{
		{"missing file", "", nil},
		{"unsupported file type", "document.psd", []byte("fake psd content")},
		{"invalid image", "invalid.jpg", []byte("not an image")},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			path := "/nonexistent/file.jpg"
			if tc.fileName != "" {
				path = filepath.Join(t.TempDir(), tc.fileName)
				if err := os.WriteFile(path, tc.content, 0o644); err != nil {
					t.Fatal(err)
				}
			}
			result, err := GenerateThumbnail(GenerateThumbnailParams{FilePath: path, Width: 50, Height: 50})
			if err == nil {
				t.Fatal("Expected error")
			}
			if result != nil {
				t.Error("Expected nil result on error")
			}
		})
	}
}

func TestSortPhotos_ByAddedDefaultsNewestFirst(t *testing.T) {
	t.Parallel()
	photos := []PhotoSummary{
		{FileName: "old.jpg", MTime: 100},
		{FileName: "new.jpg", MTime: 300},
		{FileName: "mid.jpg", MTime: 200},
	}
	sortPhotos(photos, "", "")
	want := []string{"new.jpg", "mid.jpg", "old.jpg"}
	for i, name := range want {
		if photos[i].FileName != name {
			t.Fatalf("got order %v, want %v", photoNames(photos), want)
		}
	}
}

func TestSortPhotos_ByAddedAscending(t *testing.T) {
	t.Parallel()
	photos := []PhotoSummary{
		{FileName: "new.jpg", MTime: 300},
		{FileName: "old.jpg", MTime: 100},
		{FileName: "mid.jpg", MTime: 200},
	}
	sortPhotos(photos, SortAdded, OrderAsc)
	want := []string{"old.jpg", "mid.jpg", "new.jpg"}
	for i, name := range want {
		if photos[i].FileName != name {
			t.Fatalf("got order %v, want %v", photoNames(photos), want)
		}
	}
}

func TestSortPhotos_ByNameCaseInsensitive(t *testing.T) {
	t.Parallel()
	photos := []PhotoSummary{
		{FileName: "Charlie.jpg"},
		{FileName: "alpha.jpg"},
		{FileName: "Bravo.jpg"},
	}
	sortPhotos(photos, SortName, OrderAsc)
	want := []string{"alpha.jpg", "Bravo.jpg", "Charlie.jpg"}
	for i, name := range want {
		if photos[i].FileName != name {
			t.Fatalf("got order %v, want %v", photoNames(photos), want)
		}
	}
}

func photoNames(photos []PhotoSummary) []string {
	names := make([]string, len(photos))
	for i, p := range photos {
		names[i] = p.FileName
	}
	return names
}
