package storageutil

import "testing"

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
