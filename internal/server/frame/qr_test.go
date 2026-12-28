// cspell:ignore zbarimg zbar

package frame_test

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/testkit"
)

// pageQR runs the real qr.js under Node and returns, for each text, the grid it draws as rows of '#' and '.'. A
// mask of -1 lets the encoder choose. Without Node it skips the test, except in CI.
func pageQR(t *testing.T, mask int, texts ...string) [][]string {
	t.Helper()
	node := testkit.LookTool(t, "node", "make setup/node")
	if node == "" {
		t.Skip("node is not installed")
	}
	const script = `
const qr = require('./assets/qr.js');
const input = JSON.parse(process.argv[1]);
process.stdout.write(JSON.stringify(input.texts.map((text) => {
  const code = qr.encode(text, input.mask < 0 ? undefined : input.mask);
  if (!code) return null;
  const rows = [];
  for (let y = 0; y < code.size; y++) {
    let row = '';
    for (let x = 0; x < code.size; x++) row += code.dark(x, y) ? '#' : '.';
    rows.push(row);
  }
  return rows;
})));`
	input, err := json.Marshal(map[string]any{"texts": texts, "mask": mask})
	if err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command(node, "-e", script, string(input)).Output()
	if err != nil {
		t.Fatalf("node failed: %v\n%s", err, out)
	}
	var grids [][]string
	if err := json.Unmarshal(out, &grids); err != nil || len(grids) != len(texts) {
		t.Fatalf("node printed %q (%v), want %d grids", out, err, len(texts))
	}
	return grids
}

// signInAddresses are the kind of address the frame puts in its QR code, from the shortest to one longer than any
// real one, so every version the frame can need is drawn.
var signInAddresses = []string{
	"http://10.0.0.2/display-sign-in?displayCode=abcdefghijklmnopqrstuvwxyz234567",
	"http://192.168.100.200:8080/display-sign-in?displayCode=abcdefghijklmnopqrstuvwxyz234567",
	"https://a-long-quark-name.local:8443/display-sign-in?displayCode=abcdefghijklmnopqrstuvwxyz234567",
	"https://" + strings.Repeat("x", 130) + "/display-sign-in?displayCode=abcdefghijklmnopqrstuvwxyz234567",
}

var finder = []string{"#######", "#.....#", "#.###.#", "#.###.#", "#.###.#", "#.....#", "#######"}

// Every grid is a legal QR size with the three finder patterns in their corners, and an address too long for the
// encoder is refused rather than drawn wrong.
func TestQRCodeHasTheStandardShape(t *testing.T) {
	grids := pageQR(t, -1, append(signInAddresses, strings.Repeat("y", 300))...)
	for i, grid := range grids[:len(signInAddresses)] {
		size := len(grid)
		if size < 21 || size > 57 || (size-17)%4 != 0 {
			t.Fatalf("address %d: grid is %d modules, not a QR size from version 1 to 10", i, size)
		}
		for row := range finder {
			top := grid[row]
			bottom := grid[size-7+row]
			if top[:7] != finder[row] || top[size-7:] != finder[row] || bottom[:7] != finder[row] {
				t.Errorf("address %d: finder pattern row %d is wrong", i, row)
			}
		}
	}
	if grids[len(signInAddresses)] != nil {
		t.Errorf("a 300-byte text was drawn; it does not fit version 10 and should be refused")
	}
}

// The real proof: a QR reader reads back exactly what was encoded, under every mask. It needs zbarimg (the zbar
// tools) and skips without it, except in CI (testkit.LookTool).
func TestQRCodeReadsBack(t *testing.T) {
	zbarimg := testkit.LookTool(t, "zbarimg", "make setup/test-tools")
	if zbarimg == "" {
		t.Skip("zbarimg is not installed")
	}
	texts := append([]string{"hi", "café ✓"}, signInAddresses...)
	dir := t.TempDir()
	for mask := -1; mask < 8; mask++ {
		for i, grid := range pageQR(t, mask, texts...) {
			file := filepath.Join(dir, fmt.Sprintf("code-%d-%d.pbm", mask, i))
			if err := os.WriteFile(file, pbm(grid), 0o600); err != nil {
				t.Fatal(err)
			}
			out, err := exec.Command(zbarimg, "-q", "--raw", file).Output()
			if err != nil {
				t.Errorf("mask %d, text %q: zbarimg read nothing: %v", mask, texts[i], err)
				continue
			}
			if got := strings.TrimSuffix(string(out), "\n"); got != texts[i] {
				t.Errorf("mask %d: zbarimg read %q, want %q", mask, got, texts[i])
			}
		}
	}
}

// pbm draws grid as a plain bitmap, four modules of quiet zone around it and each module 4 pixels wide.
func pbm(grid []string) []byte {
	const quiet, scale = 4, 4
	n := (len(grid) + quiet*2) * scale
	var b strings.Builder
	fmt.Fprintf(&b, "P1\n%d %d\n", n, n)
	for y := range n {
		for x := range n {
			mx, my := x/scale-quiet, y/scale-quiet
			if mx >= 0 && my >= 0 && mx < len(grid) && my < len(grid) && grid[my][mx] == '#' {
				b.WriteString("1 ")
			} else {
				b.WriteString("0 ")
			}
		}
		b.WriteString("\n")
	}
	return []byte(b.String())
}
