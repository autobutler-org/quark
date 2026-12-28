package photos

import (
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const sampleLensfunXML = `<!DOCTYPE lensdatabase SYSTEM "lensfun-database.dtd">
<lensdatabase version="2">
  <mount>
    <name>Canon EF</name>
    <compat>M42</compat>
  </mount>
  <mount>
    <name>Canon EF-S</name>
    <compat>Canon EF</compat>
  </mount>
  <mount>
    <name>TestFixed</name>
  </mount>
  <mount>
    <name>Micro 4/3 System</name>
  </mount>

  <camera>
    <maker>Canon</maker>
    <model>Canon EOS 5D Mark III</model>
    <model lang="en">EOS 5D Mark III</model>
    <mount>Canon EF</mount>
    <cropfactor>1</cropfactor>
  </camera>
  <camera>
    <maker>Canon</maker>
    <model>Canon EOS 650D</model>
    <model lang="en">EOS 650D</model>
    <mount>Canon EF-S</mount>
    <cropfactor>1.613</cropfactor>
  </camera>
  <camera>
    <maker>Olympus Imaging Corp.</maker>
    <maker lang="en">Olympus</maker>
    <model>E-M10</model>
    <mount>Micro 4/3 System</mount>
    <cropfactor>2</cropfactor>
  </camera>
  <camera>
    <maker>Acme</maker>
    <model>Pocket 1</model>
    <mount>TestFixed</mount>
    <cropfactor>5.6</cropfactor>
  </camera>

  <lens>
    <maker>Canon</maker>
    <model>Canon EF 16-35mm f/2.8L USM</model>
    <mount>Canon EF</mount>
    <cropfactor>1</cropfactor>
    <calibration>
      <distortion model="ptlens" focal="16" a="0.02" b="-0.04" c="-0.02"/>
      <distortion model="ptlens" focal="24" a="0.01" b="-0.02" c="0.0"/>
      <vignetting model="pa" focal="16" aperture="2.8" distance="1" k1="-0.4" k2="-0.2" k3="0.1"/>
      <vignetting model="pa" focal="16" aperture="2.8" distance="1000" k1="-0.3" k2="-0.1" k3="0.05"/>
      <vignetting model="pa" focal="16" aperture="5.6" distance="1000" k1="-0.1" k2="0.0" k3="0.0"/>
      <vignetting model="pa" focal="24" aperture="2.8" distance="1000" k1="-0.2" k2="-0.05" k3="0.01"/>
      <vignetting model="pa" focal="24" aperture="5.6" distance="1000" k1="-0.06" k2="0.0" k3="0.0"/>
    </calibration>
  </lens>

  <lens>
    <maker>Canon</maker>
    <model>Canon EF-S 10-22mm f/3.5-4.5 USM</model>
    <mount>Canon EF-S</mount>
    <cropfactor>1.613</cropfactor>
    <calibration>
      <distortion model="poly3" focal="10" k1="-0.03"/>
      <distortion model="poly3" focal="22" k1="0.01"/>
    </calibration>
  </lens>

  <lens>
    <maker>Canon</maker>
    <model>Canon EF 50mm f/1.8 STM</model>
    <mount>Canon EF</mount>
    <cropfactor>1</cropfactor>
    <calibration>
      <distortion model="poly3" focal="50" k1="-0.012"/>
    </calibration>
  </lens>

  <lens>
    <maker>Olympus</maker>
    <model>Olympus M.Zuiko Digital 17mm f/1.8</model>
    <mount>Micro 4/3 System</mount>
    <cropfactor>2</cropfactor>
    <aspect-ratio>4:3</aspect-ratio>
    <calibration>
      <distortion model="poly5" focal="17" k1="-0.025" k2="0.004"/>
    </calibration>
  </lens>

  <lens>
    <maker>Acme</maker>
    <model>Acme Pocket 1 4.5mm f/2.0</model>
    <model lang="en">fixed lens</model>
    <mount>TestFixed</mount>
    <cropfactor>5.6</cropfactor>
    <aspect-ratio>4:3</aspect-ratio>
    <calibration>
      <distortion model="poly3" focal="4.5" k1="-0.04"/>
    </calibration>
  </lens>
</lensdatabase>`

func TestLensfunParseMatchAndInterpolate(t *testing.T) {
	t.Parallel()
	db, err := LoadLensfunXML(strings.NewReader(sampleLensfunXML))
	if err != nil {
		t.Fatal(err)
	}
	if db.CameraCount() != 4 || db.LensCount() != 5 {
		t.Fatalf("loaded %d cameras, %d lenses", db.CameraCount(), db.LensCount())
	}

	t.Run("interpolates ptlens distortion and pa vignetting across focal and aperture", func(t *testing.T) {
		p := db.Match(&ExifData{
			Make:        "Canon Inc.",
			Model:       "Canon EOS 5D Mark III",
			LensModel:   "EF16-35mm f/2.8L USM",
			FocalLength: 20,  // midpoint between 16 and 24
			Aperture:    4.2, // midpoint between 2.8 and 5.6
		})
		if p == nil {
			t.Fatal("expected matched lens profile")
		}
		if p.Distortion == nil || p.Distortion.Model != LensDistortionModelPTLens {
			t.Fatalf("distortion = %+v, want ptlens", p.Distortion)
		}
		wantScale := math.Hypot(1.5, 1)
		if math.Abs(p.Distortion.Scale-wantScale) > 1e-9 {
			t.Errorf("distortion scale = %v, want %v", p.Distortion.Scale, wantScale)
		}
		if math.Abs(p.Distortion.A-0.015) > 1e-9 || math.Abs(p.Distortion.B-(-0.03)) > 1e-9 || math.Abs(p.Distortion.C-(-0.01)) > 1e-9 {
			t.Errorf("distortion = (%v, %v, %v), want (0.015, -0.03, -0.01)", p.Distortion.A, p.Distortion.B, p.Distortion.C)
		}
		if p.Vignetting == nil || p.Vignetting.Model != LensVignettingModelPA {
			t.Fatalf("vignetting = %+v, want pa", p.Vignetting)
		}
		if math.Abs(p.Vignetting.Scale-1.0) > 1e-9 {
			t.Errorf("vignetting scale = %v, want 1", p.Vignetting.Scale)
		}
		// At f=16, ap=4.2: k1 = avg(-0.3, -0.1) = -0.2.
		// At f=24, ap=4.2: k1 = avg(-0.2, -0.06) = -0.13.
		// Midpoint at f=20: k1 = -0.165.
		if math.Abs(p.Vignetting.K1-(-0.165)) > 1e-9 {
			t.Errorf("vignetting k1 = %v, want -0.165", p.Vignetting.K1)
		}
	})

	t.Run("full-frame lens on APS-C body scales crop factor", func(t *testing.T) {
		p := db.Match(&ExifData{
			Make:        "Canon",
			Model:       "Canon EOS 650D",
			LensModel:   "Canon EF 16-35mm f/2.8L USM",
			FocalLength: 16,
			Aperture:    2.8,
		})
		if p == nil {
			t.Fatal("expected full-frame lens to match via EF-S compat mount")
		}
		wantDistScale := (1.0 / 1.613) * math.Hypot(1.5, 1)
		if math.Abs(p.Distortion.Scale-wantDistScale) > 1e-9 {
			t.Errorf("distortion scale = %v, want %v", p.Distortion.Scale, wantDistScale)
		}
		wantVigScale := 1.0 / 1.613
		if math.Abs(p.Vignetting.Scale-wantVigScale) > 1e-9 {
			t.Errorf("vignetting scale = %v, want %v", p.Vignetting.Scale, wantVigScale)
		}
	})

	t.Run("APS-C lens does not match full-frame body", func(t *testing.T) {
		p := db.Match(&ExifData{
			Make:        "Canon",
			Model:       "Canon EOS 5D Mark III",
			LensModel:   "Canon EF-S 10-22mm f/3.5-4.5 USM",
			FocalLength: 10,
		})
		if p != nil {
			t.Fatalf("APS-C lens should not match full-frame body, got %+v", p)
		}
	})

	t.Run("poly5 with 4:3 aspect ratio computes 5/3 scale", func(t *testing.T) {
		p := db.Match(&ExifData{
			Make:        "OLYMPUS IMAGING CORP.",
			Model:       "E-M10",
			LensModel:   "M.Zuiko Digital 17mm f/1.8",
			FocalLength: 17,
		})
		if p == nil || p.Distortion == nil {
			t.Fatal("expected poly5 lens match")
		}
		if p.Distortion.Model != LensDistortionModelPoly5 {
			t.Fatalf("model = %q, want poly5", p.Distortion.Model)
		}
		if math.Abs(p.Distortion.Scale-5.0/3.0) > 1e-9 {
			t.Errorf("scale = %v, want 5/3", p.Distortion.Scale)
		}
		if p.Vignetting != nil {
			t.Errorf("expected nil vignetting without calibration/aperture, got %+v", p.Vignetting)
		}
	})

	t.Run("fixed-lens camera matches when EXIF LensModel is empty", func(t *testing.T) {
		p := db.Match(&ExifData{
			Make:        "Acme",
			Model:       "Pocket 1",
			FocalLength: 4.5,
		})
		if p == nil || p.Distortion == nil || p.Distortion.Model != LensDistortionModelPoly3 {
			t.Fatalf("expected fixed-lens poly3 match, got %+v", p)
		}
	})

	t.Run("different aperture lens does not false-match", func(t *testing.T) {
		p := db.Match(&ExifData{
			Make:        "Canon",
			Model:       "Canon EOS 5D Mark III",
			LensModel:   "Canon EF 50mm f/1.4 USM",
			FocalLength: 50,
		})
		if p != nil {
			t.Fatalf("50mm f/1.4 should not match 50mm f/1.8, got %+v", p)
		}
	})

	t.Run("missing focal length or unknown camera returns nil", func(t *testing.T) {
		if p := db.Match(&ExifData{Make: "Canon", Model: "Canon EOS 5D Mark III", LensModel: "Canon EF 50mm f/1.8 STM"}); p != nil {
			t.Errorf("zero focal length matched %+v", p)
		}
		if p := db.Match(&ExifData{Make: "Unknown", Model: "Camera X", LensModel: "Canon EF 50mm f/1.8 STM", FocalLength: 50}); p != nil {
			t.Errorf("unknown camera matched %+v", p)
		}
	})
}

func TestLensfunSourceMissingDirDegradesGracefully(t *testing.T) {
	t.Parallel()
	src := NewLensfunSource(filepath.Join(t.TempDir(), "missing"))
	if src.DB() != nil {
		t.Fatal("expected nil DB for missing dir")
	}
	if p := src.Match(&ExifData{Make: "Canon", Model: "Canon EOS 5D Mark III", LensModel: "Canon EF 50mm f/1.8 STM", FocalLength: 50}); p != nil {
		t.Fatalf("expected nil match, got %+v", p)
	}
}

func TestLoadRealLensfunDir(t *testing.T) {
	t.Parallel()
	dir := filepath.Join("..", "..", "data", "lensfun")
	if _, err := os.Stat(dir); err != nil {
		t.Fatalf("expected committed data/lensfun directory: %v", err)
	}
	db, err := LoadLensfunDir(dir)
	if err != nil {
		t.Fatalf("LoadLensfunDir(%q): %v", dir, err)
	}
	if db.CameraCount() < 500 {
		t.Errorf("CameraCount() = %d, want >= 500", db.CameraCount())
	}
	if db.LensCount() < 1000 {
		t.Errorf("LensCount() = %d, want >= 1000", db.LensCount())
	}

	// Verify real cameras and lenses match across SLR, MIL, and phones.
	cases := []struct {
		name string
		exif ExifData
	}{
		{
			name: "Canon 5D Mark III + EF 16-35mm f/2.8L USM",
			exif: ExifData{
				Make: "Canon", Model: "Canon EOS 5D Mark III",
				LensModel: "EF16-35mm f/2.8L USM", FocalLength: 20, Aperture: 4,
			},
		},
		{
			name: "Canon EOS 650D + EF-S 10-22mm",
			exif: ExifData{
				Make: "Canon", Model: "Canon EOS 650D",
				LensModel: "EF-S10-22mm f/3.5-4.5 USM", FocalLength: 12, Aperture: 4.5,
			},
		},
		{
			name: "Apple iPhone XS fixed lens",
			exif: ExifData{
				Make: "Apple", Model: "iPhone XS",
				FocalLength: 4.25, Aperture: 1.8,
			},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			p := db.Match(&tc.exif)
			if p == nil {
				t.Fatalf("expected match for %+v", tc.exif)
			}
			if err := p.Validate(); err != nil {
				t.Fatalf("matched profile failed validation: %v (%+v)", err, p)
			}
			if p.IsIdentity() {
				t.Fatalf("matched profile is identity: %+v", p)
			}
		})
	}
}
