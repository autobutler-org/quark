package storageutil

import "testing"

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
