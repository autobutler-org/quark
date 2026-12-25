# Photo edits: Save, Save as copy and Revert

<!-- cspell:ignore PCHIP interpolant Fritsch Butland Pchip hexcone smoothstep colorsys rasterizes bilateral MurmurHash unsharp finalizer rasterizer rasterizing gofont ptlens poly3 poly5 PanoTools Hugin -->

Every photo editing tool finishes the same way (#4163): the person chooses **Save**, which applies the edit to the
photo, or **Save as copy**, which writes it as a new photo. A saved edit is a real, rendered image file. The Quark
does not keep an edit as instructions to apply at view time, so every client, `/frame` and a share link show the
edit without knowing one was made. Markup also keeps the marks it drew beside the kept original, so the editor
can reopen them (#4644, below), and an adjust Save keeps its adjustments the same way so they can be copied onto
other photos (#4656); the photo is still the rendered file, and nothing reads either to show it. `pkg/util/photoeditutil` holds the logic, and `internal/server/api/v0/photos/`
serves it.

This page describes what each editing tool calls when the person is done, the render pipeline a tool that renders on
the Quark goes through, the tools built on it (light and color, #4204, levels and curves, #4536, hue, saturation and luminance by color, #4537, sharpening, noise reduction, clarity, vignette and grain, #4538, perspective and lens correction, #4206, and
blur, pixelate, red eye, the clone stamp and spot heal, #4207, #4512, #4513 and #4514, and markup, #4196), and the viewer's **Revert to original** and **Download original**, which work on any photo
an edit was saved over.

## What is stored, and where

```text
Trip/
  beach.jpg                    ← the photo, holding the saved edit
  beach (edited).jpg           ← a Save as copy: an ordinary photo
  .quark-originals/
    beach.jpg                  ← the file beach.jpg held before its first Save
    beach.jpg.json             ← the marks a markup Save drew over it (#4644), or the adjustments of an adjust Save (#4656)
```

- **Save** puts the rendered file at the photo's own path and name. Albums, favorites, shares and the stored
  rotation are keyed on the path, so they stay with the photo. The file that was there is copied to
  `.quark-originals/<name>` beside it first, unless an original is already kept: a second Save replaces the photo
  again and leaves the first original, the camera's, alone.
- **Save as copy** writes `<name> (edited).<ext>` beside the photo, or in a folder on the same drive the person
  picks, as ` (1)`, ` (2)` and so on when the name is taken. It never replaces a file. The photo that was edited
  is not read or written. The copy is an upload like any other: it shows up in Photos and joins no album.
- **Revert** writes the kept original back over the photo, byte for byte, and then removes the kept copy and the
  marks kept beside it.
- **`.quark-originals` is reserved** the way `.quark-versions` is: `storageutil.IsInternalName` names it, so the
  listings, the recursive walk, the file-name index, Photos, search and folder zips all skip it. Folder sizes
  count it, because it takes up real disk space. A path inside it is refused as a photo to edit.

## The rendered file

The request body of `POST /photos/edit` is the rendered image, streamed to disk and never held in memory. Whether a
tool renders on the client or on the Quark is that tool's choice: a renderer on the Quark calls
`photoeditutil.Store.Save` with its own reader.

- The first 512 bytes name the format: JPEG, PNG, WebP, GIF or BMP. Anything else is `415`.
- **Save** needs the photo's own format, because the photo keeps its name: a JPEG cannot take the place of
  `IMG_1.heic`. A mismatch is `422`, which a client answers by offering Save as copy.
- **Save as copy** keeps the photo's extension when the content is in that format and takes the content's own
  otherwise, so a JPEG rendered from a HEIC lands as `IMG_1 (edited).jpg`.

## Rendering on the Quark

A tool that renders its edit on the Quark goes through `pkg/util/photorenderutil`, so every such tool reads, orients
and writes a photo the same way, and only the pixels differ.

- **`Decode`** reads the photo's EXIF orientation and decodes it once through `photoutil.DecodeImage`, which refuses
  an image over the decode budget (`413`). A format it cannot decode, such as camera RAW, is `415`. The tool
  sees the photo upright (`Photo.At`, `Photo.Size`), the way a person does, whatever orientation the file carries.
  A tool that maps each output pixel to a point between source pixels reads it with `Photo.Sample`, bilinearly
  between the pixel centers around it.
- **The tool is a `Renderer`**, whose `Render` fills a rectangle of the upright output. The pipeline asks for one
  band of stored rows at a time as the encoder reads them, so the output is never held whole beside the source. A
  tool that reads around each pixel asks for taller bands through `Output.BandRows`. For a JPEG the band is rounded
  up to a multiple of 16 rows, the height of the blocks `image/jpeg` encodes: a band edge inside a block would make
  the encoder ask for the bands either side of it in turn for every block across, rendering each again and again.
- **What is written.** A JPEG stays a JPEG in its stored frame, so its EXIF orientation still applies. It keeps its
  EXIF, ICC profile, JFIF and comments. The size the EXIF gives (`PixelXDimension` and `PixelYDimension`, and
  `ImageWidth` and `ImageLength` when the camera wrote them) is set to the new one. The EXIF's embedded thumbnail (IFD1) and maker note are zeroed and IFD1 is
  unlinked, because both are pictures of the photo before the edit. XMP, the multi-picture index and Adobe's
  transform are dropped. A PNG stays a PNG with no metadata. Anything else is written as a JPEG, so only **Save as
  copy** can hold it (`422` on Save).
- **`Save`** pipes the encoder into `photoeditutil`'s `Save` or `SaveCopy`, so the kept original, Revert, events and
  backups work as for an uploaded edit.

## Light and color (#4204)

`pkg/util/photoadjustutil` applies seven sliders, each a number from -1 to 1 that the person sets, 0 leaving the
photo alone: highlights, shadows, whites, blacks, local contrast, vibrance and tint. There are no automatic values.
`POST /photos/edit/adjust/preview` draws the editor's preview, a JPEG no larger than 1280 pixels on its long side
by default; `POST /photos/edit/adjust` renders the photo at full size and saves it. Both run the code below, so the
preview is what Save writes. Each takes an IO semaphore decode slot, since each decodes the whole photo.

Each channel is sRGB-encoded, from 0 to 1, and transparent pixels pass through. The luminance L is
0.2126 R + 0.7152 G + 0.0722 B. For each pixel, in this order:

0. **Noise reduction, then sharpening** (#4538) read the pixels around each one, below.
1. **Tint** scales red and blue by 1 + 0.1 × tint and green by 1 − 0.1 × tint.
2. **Tone curve.** L moves to T(L), the clamp to 0 to 1 of
   L + blacks × 0.15 (1 − L)³ + shadows × 0.945 L (1 − L)² + highlights × 0.945 L² (1 − L) + whites × 0.15 L³,
   made to never fall as L rises. Shadows and highlights move the tone by at most 0.14, at one-third and
   two-thirds luminance; blacks and whites move the ends by 0.15. The curve is tabulated at 1025 points and read
   with linear interpolation.
3. **Local contrast** adds 0.4 × localContrast × (0.5 − M) × 4 T (1 − T), clamped to 0 to 1. M is the
   luminance of the pixel's surroundings: the photo's upright luminance averaged onto a grid 128 cells on its long
   side, blurred by three box blurs of radius 5 cells each way (about 5% of the photo's long side), and read
   bilinearly at the pixel's center. The mask is built from the full photo for the preview too.
   **Clarity** (#4538) then adds clarity × (L₀ − C) × 4 T (1 − T), clamped, below.
4. The color is scaled by the new luminance over L, which keeps its hue, and each channel is clamped to 0 to 1. A
   black pixel becomes the gray of its new luminance.
5. **Vibrance** moves each channel away from the luminance Y of the result by a factor of
   1 + vibrance × (1 − S), S being its largest channel minus its smallest, and clamps it.

6. **Levels, then curves** (#4536) map each channel on its own through its channel curve, below.
7. **Color bands** (#4537) shift the hue, saturation and lightness of each band of hue, below.
8. **Vignette** (#4538) darkens or lightens the pixel by how far it is from the center, below.
9. **Grain** (#4538) adds film grain, below.

### Levels and curves (#4536)

The same request carries them beside the sliders, as data: `levels` and `curves`, each with `rgb`, `red`, `green`
and `blue`, any of which can be left out. They apply after step 5, to each channel's sRGB-encoded value v from 0
to 1, in this order for channel c: c's level, the RGB level, c's curve, the RGB curve. So the RGB settings shape
what the channel's own ones leave, and a curve shapes what levels leave.

- **A level** is `{black, white, gamma}`: v becomes ((v − black) / (white − black))^(1 / gamma), clamped to 0 to
  1 before the power. 0 ≤ black < white ≤ 1, and gamma runs from 0.1 to 10, 1 changing nothing; above 1 it
  brightens the middle tones. The editor shows black and white as 0 to 255 and moves gamma on a log scale with 1.00
  in the middle.
- **A curve** is 2 to 16 points `{x, y}`, each from 0 to 1, x strictly rising. The curve through them is PCHIP,
  the monotone piecewise cubic Hermite interpolant of Fritsch and Butland, with SciPy's `PchipInterpolator`
  slopes: at an inner point 0 where the line to its neighbors turns (or is flat on either side), and otherwise
  the weighted harmonic mean (w₁ + w₂) / (w₁ / d₋ + w₂ / d₊), with w₁ = 2h₊ + h₋ and w₂ = h₊ + 2h₋, h and d being
  the widths and slopes of the lines either side; at an end, ((2h₀ + h₁) d₀ − h₀ d₁) / (h₀ + h₁), set to 0 when
  its sign differs from d₀ and to 3 d₀ when d₀ and d₁ differ in sign and it is larger than that. Two points make
  a straight line. The curve never overshoots its points, and it is flat past the first and the last. A curve on
  the diagonal from (0, 0) to (1, 1) changes nothing.
- **Tabulated.** For each of red, green and blue the four steps are worked out exactly at 1025 values from 0 to
  1 and read with linear interpolation, as the tone curve is. A channel nothing changes is left alone.

The editor shows one channel of each at a time, picked above its panel, and draws the curve with the same PCHIP
(`PhotoCurve` in `quark_widgets`), so the line on screen is the one the photo goes through. The Quark answers
400 for a level or curve that breaks these rules.

### Hue, saturation and luminance by color (#4537)

The same request carries `hsl`, with any of eight bands: `red`, `orange`, `yellow`, `green`, `aqua`, `blue`,
`purple` and `magenta`. Each is `{hue, saturation, luminance}`, every one from -1 to 1, 0 changing nothing; the
Quark answers 400 outside that. They apply last, after levels and curves, to the color as step 6 leaves it.

- **Bands.** The bands are centered at red 0°, orange 30°, yellow 60°, green 120°, aqua 180°, blue 240°, purple
  270° and magenta 300°, and red again at 360°. The bands are narrower where the eye tells hues apart more finely
  (red to yellow, blue to magenta).
- **HSL.** The color becomes hue H in degrees, saturation S and lightness L by the usual hexcone formulas: with
  max and min its largest and smallest channels and C = max − min, L = (max + min) / 2 and
  S = C / (1 − |2L − 1|). A color with C = 0, a gray, is left as it is.
- **Blend.** H falls between two neighboring centers c₀ ≤ H < c₁, t = (H − c₀) / (c₁ − c₀) of the way. The weight
  of c₁'s band is w = t² (3 − 2t) (smoothstep) and of c₀'s band 1 − w, so a color at a center takes only that
  band, the weights always add to 1, and the falloff from one center reaches 0 at its neighbors with no seam.
  Between magenta and red, c₀ is 300° and c₁ 360°.
- **Near grays.** Every blended shift is multiplied by g = min(1, C / 0.25): full strength from a chroma of 0.25
  (64 of 255) up, falling in proportion to nothing at gray, since a near gray's hue is mostly noise.
- **Shifts.** With dh, ds and dl the blended, weighted shifts: H turns by 30° × dh, wrapping around 360°;
  S becomes S × (1 + ds), clamped to 0 to 1, so -1 turns the band gray and 1 doubles its saturation; and L moves
  0.5 × dl of the way to 1 when dl is above 0, and 0.5 × |dl| of the way to 0 below. The color is turned back
  from HSL to RGB and each channel clamped to 0 to 1.

The editor shows one band at a time, picked from eight swatches above its three sliders. Presets carry the bands
with everything else.

### Detail and effects (#4538)

The same request carries the detail and effects sliders. `clarity`, `sharpenRadius`, `vignetteAmount`,
`vignetteMidpoint`, `vignetteRoundness`, `vignetteFeather` and `grainSize` are from -1 to 1; `sharpenAmount`,
`sharpenThreshold`, `noiseLuminance`, `noiseColor` and `grainAmount`, which have no opposite, are from 0 to 1. 0 is
the middle setting of each shaping slider (radius, threshold, midpoint, roundness, feather, size), and nothing
changes while the amount it shapes is 0. The Quark answers 400 outside those ranges. The constants live in
`internal/photos/adjust_detail.go`.

**Every radius is a share of the photo's long side**, in units of 1/4000 of it: one unit is one pixel of a photo
4000 pixels long, two of one 8000 long, and 0.32 of a 1280-pixel preview of either. A preview and the save so blur
the same share of the picture. A Gaussian of sigma s pixels is sampled at whole pixels out to ⌈3s⌉ and normalized.
**Below half a pixel**, where sampling leaves only the center tap, it is the three taps (s²/2, 1 − s², s²/2), which
spread by the same variance s²: the effect shrinks smoothly toward nothing as the radius does, which is what the
full render averaged down to that pixel shows. Sharpening at 1 unit is close to invisible at 1280 pixels for the
same reason: it works at the scale of the photo's own pixels.

- **Step 0, noise reduction and sharpening**, run on the photo's colors before tint, so the tone steps do not change
  how much noise or detail they find. With Y the luminance, the color is split into Y, R − Y and B − Y.
  - **Luminance noise** (`noiseLuminance` n): Y goes through a bilateral filter of spatial sigma 1 unit, across the
    rows and then down the columns. Each value becomes the mean of its neighbors weighted by the Gaussian and by
    exp(−Δ² / 2σᵣ²), Δ being how far a neighbor's value is from its own and σᵣ = 0.1 n, so edges more than about
    σᵣ high are kept. The range weight is tabulated at 4097 differences from 0 to 1 and read at the nearest.
  - **Color noise** (`noiseColor` c): R − Y and B − Y are blurred by a Gaussian of 3 units, across then down, and
    each moves c of the way to its blur.
  - Back to RGB: R = Y + (R − Y), B = Y + (B − Y), G = (Y − 0.2126 R − 0.0722 B) / 0.7152, each clamped to 0 to 1.
  - **Sharpening** is an unsharp mask on the luminance. B is Y blurred by a Gaussian of 1.5 + `sharpenRadius` units
    (0.5 to 2.5), and the detail D = Y − B. Below the threshold τ = 0.1 × `sharpenThreshold`, D becomes D × |D| / τ,
    so faint detail and noise are spared and there is no step at τ. 2 × `sharpenAmount` × D is added to each
    channel, which keeps the hue, and each is clamped.
- **Clarity** is midtone contrast against a medium-radius blur, in step 3. C is the photo's luminance averaged
  onto a grid 512 cells on its long side and blurred by three box blurs of radius 4 cells each way, about 0.9% of
  the long side, read bilinearly like the local contrast mask and built from the full photo for the preview too.
  L₀ is the pixel's luminance as step 0 leaves it, before tint. T moves by clarity × (L₀ − C) × 4 T (1 − T): at -1
  a midtone's difference from its surroundings is flattened away, and at 1 doubled. A blur this wide (about 80
  pixels on a 50 MP photo) would need a halo of hundreds of rows, so it is read from the grid instead.
- **Vignette**, step 8. Each pixel's center is at u and v from -1 to 1 across the output each way. Roundness above
  0 scales u by 1 + roundness × (W / long − 1) and v by 1 + roundness × (H / long − 1), toward a circle; below 0
  the distance's exponent rises from 2 to p = 2 − 6 × roundness, toward a rounded rectangle. The distance is
  d = (|u|ᵖ + |v|ᵖ)^(1/p), so at 0 the vignette is an oval following the frame, 1 at the middle of each edge. With
  the midpoint m = 0.85 + 0.45 × midpoint and the half-width h = 0.3 × (1 + 0.9 × feather), s is the smoothstep of
  d from m − h to m + h, and k = amount × s. Each channel becomes c × (1 + k) when k is below 0, darkening toward
  black, and c + k (1 − c) above, lightening toward white.
- **Grain**, step 9, last. The grain is value noise: a lattice of values from -1 to 1, one per cell of
  2 × 2^size units, each the 32-bit (i × 0x8da6b343) XOR (j × 0xd8163841) XOR 0x5bd1e995 through MurmurHash3's
  finalizer, over 2³², stretched to -1 to 1, from that fixed seed. Between lattice points it blends the four
  around it by the smoothstep of where it falls, across then down. Its coordinates are in cells of the photo, so a
  preview and the save draw the same grain. Each output pixel averages it at n × n points spread evenly over the
  pixel, n = ⌈2 / cell in pixels⌉ held to 1 to 4: a preview pixel covering many cells shows their mean, as the save
  averaged down does, instead of an aliased sample. 0.15 × amount × that mean is added to each channel, which is
  clamped. The same edit renders the same grain every time.

**The halo.** A pixel after step 0 depends on the pixels within the halo of it: the wider noise reduction kernel's
radius plus the sharpening kernel's. The renderer runs step 0 over its band plus the halo all around, clipped to the
photo, with the photo's edges repeating, and keeps the band: every stage leaves wrong only the pixels within its
own radius of a cut edge, so a pixel of the band comes out exactly as it would from the whole photo at once
(`TestDetailRendersTheSameInAnyPieces` checks this byte for byte, in row bands and in the column strips of a JPEG
turned a quarter). The renderer asks for bands four times the halo, so the margin is shared by more rows, and holds
four planes of 32-bit floats the size of a band and its halo, reused from band to band. On a 50 MP photo the halo
is at most 37 rows: a band of 160 rows and four planes of 234 × 8660 values, 32 MiB. Each stage runs its rows on
every CPU.

### Preview and test vectors

A preview pixel is the average of the photo pixels it covers, adjusted, so it differs from the full render
averaged down only where the adjustment bends sharply inside one preview pixel.
`internal/photos/testdata/adjust_vectors.json` holds test vectors: a uniform photo, its settings and the color
it must become within 1 of 255, worked out from the formula above by a separate implementation (the levels and
curves ones with NumPy and SciPy's `PchipInterpolator`, the color band ones with Python's `colorsys`), for every
channel's level and curve, every color band, colors between two bands and across magenta and red, and a gray that
must not move. The tests run each
through the save and the preview, and compare a scaled-down preview of a varied photo with its full render.

The detail and effects read around a pixel or where it is, so a uniform photo cannot test them.
`internal/photos/testdata/detail_vectors.json` holds probe pixels of a test pattern (checks, ramps and hashed noise,
drawn from the same integer formula on both sides) at two sizes: 4000 pixels long, where every kernel is sampled,
and 600, where every one is below half a pixel. They were worked out by `testdata/detail_vectors.py`, which shares
no code with the Go renderer, works in float64 and computes the range weight with `exp` itself, for each slider
alone, the shaping sliders at their ends, and everything at once. Each must come out within 1 of 255 on the save,
rendered in bands and written, and on the preview at the photo's own size, rendered in one piece.
`TestDetailPreviewShowsWhatTheSaveWrites` draws a 1600 × 1200 pattern at 400 pixels and compares it with the full
render averaged down: within 2 of 255 on average for each adjustment, sharpening the furthest at 1.4.

A 50 MP JPEG save peaked at 144 MiB of heap above what the process held before it (the decoded photo is most of
it), measured by `TestSaveHeapAt50MP` with `QUARK_HEAP_TEST=1`; levels and curves add three arrays of 1025
numbers. With every detail and effect set as well it peaked at 227 MiB and took 13.6 s on 8 CPUs, 17.9 s on 4: the
four planes are 32 MiB of it, and the rest is the collector's headroom over the bigger live heap. That was measured
on an x86-64 workstation, not the ARM board, so the board's time will be longer; its heap should not differ, since
the planes depend only on the photo's width and the halo.

## Geometry: perspective and lens (#4206, #4510)

The **Straighten** tab of the photo viewer's **Edit** straightens a photo's perspective and corrects its lens,
and the Quark renders the result. `POST /photos/edit/geometry/preview` draws the editor's preview, a JPEG no larger
than 1280 pixels on its long side by default; `POST /photos/edit/geometry` renders the photo at full size and saves
it. Both take the settings as JSON, not an image, and both run `internal/photos/geometry.go`, so the preview is what
Save writes. Each takes an IO semaphore decode slot, since each decodes the whole photo.

### The settings

Every slider runs from -1 to 1. Points are fractions of the photo's upright width and height, and inside the math a
point is measured from the center in units of half the diagonal, so a corner is at radius 1 whatever the photo's
shape and size. That is why a preview 2048 px wide and a 50 MP original give the same result.

| Setting       | What it does                                                                                       |
| ------------- | -------------------------------------------------------------------------------------------------- |
| `vertical`    | Above 0 the top edge of the photo is drawn in by up to 35% each side and stretched to fill the frame; below 0 the bottom |
| `horizontal`  | The same for the right edge, above 0, or the left                                                  |
| `corners`     | Four points, top-left clockwise, that become the photo's corners; they take the place of the sliders |
| `distortion`  | Manual lens model `r_d = r_u (1 - k + k r_u²)` with `k = -0.2 × distortion`: above 0 removes barrel distortion |
| `vignette`    | Manual gain `1 / (1 + k r²)` with `k = -0.5 × vignette`: at 1 a corner is brightened twice over    |
| `lensProfile` | Automatic lensfun correction (`poly3`, `poly5`, `ptlens` distortion and `pa` vignetting), replacing the manual lens sliders (#4510) |
| `cropToClean` | Crops to the largest centered rectangle, in the photo's proportions, with nothing empty in it     |

The keystone sliders and the corners are one mechanism: each describes the quadrilateral of the photo that a
projective transform (a homography, solved from the four point pairs) stretches onto the frame. A slider only ever
draws an edge in, so it never reaches outside the photo. The corners editor starts from the quadrilateral the sliders
describe, and moving a slider afterwards goes back to the sliders.

### Automatic lens profiles (#4510)

When a photo's EXIF `Make`, `Model`, `LensModel` (or a fixed-lens camera mount), `FocalLength` and optionally
`FNumber` match an entry in the offline **lensfun** lens database, `GET /photos/metadata` returns `lensProfile` with
the interpolated distortion and vignetting parameters for that shot.

- **License boundary.** The lensfun XML files (`data/lensfun/`, refreshed by `gmake generate/backend/lensfun`) are
  licensed under **CC-BY-SA 3.0**. They ship beside the Quark binary (in GoReleaser tarballs as `lensfun/`, and in
  Docker and Nix packages under `share/quark/lensfun/`) and are loaded from disk at runtime (`internal/photos/lensfun.go`),
  never embedded via `//go:embed`, so Quark's Go source stays MIT. Settings › About credits lensfun and lists the
  database in the SBOM.
- **Models and normalization.** Distortion supports lensfun's `poly3` (`r_d = r_u (1 - k₁ + k₁ r_h²)`), `poly5`
  (`r_d = r_u (1 + k₁ r_h² + k₂ r_h⁴)`), and `ptlens` (`r_d = r_u (a r_h³ + b r_h² + c r_h + 1 - a - b - c)`),
  linearly interpolated across calibrated focal lengths. Lensfun's Hugin radius `r_h` is measured in units of half the
  calibration sensor's shorter side, so it converts to Quark's half-diagonal radius `r_q` by
  `scale = (crop_calibration / crop_camera) × hypot(aspect_calibration, 1)` (`r_h = scale × r_q`). Vignetting supports lensfun's
  Pablo D'Angelo `pa` model (`gain = 1 / (1 + k₁ r_v² + k₂ r_v⁴ + k₃ r_v⁶)`), interpolated across `1/distance`
  (evaluated at 1000 m), aperture, and focal length, with `scale = crop_calibration / crop_camera` (`r_v = scale × r_q`).
- **Editor behavior.** When `lensProfile` matches, the Lens tool starts with **Automatic lens correction** on and
  applies the profile in both preview and save. Turning the switch off clears `lensProfile` and reveals the manual
  **Distortion** and **Dark corners** sliders. A photo with no matching profile shows only the manual sliders.

### Order

The corrections apply in a fixed order, from the camera's side out:

1. The EXIF orientation, so every setting is in the photo as it is shown.
2. Lens distortion and vignetting, which belong to the lens that took the photo.
3. Perspective, so the corners are placed on the lens-corrected photo.
4. The crop to the clean rectangle.

The editors that come later in the epic (#4157) slot in after this: straighten, the crop a person draws, and the
quarter turn come after the crop to the clean rectangle. The stored rotation (#1014) still applies on top when the
photo is shown, as it does to any photo; the editor works on the photo as the file shows it.

### Rendering and the preview

Each output pixel is mapped back to the point of the source it comes from and sampled bilinearly through
`Photo.Sample`. The geometry renderer is a `photorenderutil.Renderer`, and the save goes
through `photorenderutil` (see [Rendering on the Quark](#rendering-on-the-quark) above), which decodes the photo
once, asks for the output 16 rows at a time, and handles the EXIF orientation and the metadata a JPEG keeps. A point
that maps outside the photo is empty, which a JPEG writes as black; **Crop empty edges** is how to leave none.

The preview runs the same mapping on the full photo's coordinates, at a smaller output size. Each preview pixel
averages up to 4 × 4 samples of the mapping, one per photo pixel it covers, so a shrunk preview does not alias.
The editor asks for one a moment after a slider or a corner rests. On **Corners** it asks for the photo with only
the lens corrections, the one the corners are placed on, and draws the corners over it.

`internal/photos/testdata/geometry_vectors.json` holds mapping vectors that pin the formulas above — both the manual
sliders and the lensfun `poly3`, `poly5`, `ptlens`, and `pa` models — in Go (`internal/photos/geometry.go`) and Dart
(`PhotoGeometryMapper` in `packages/quark_widgets/lib/src/models/photo_geometry.dart`). The tests
photograph a grid of straight lines through each lens model and a tilted view, correct it through the whole save path,
and require every line to come out straight within 1 px on a 600 × 400 photo; they also compare a preview with the
full render shrunk.

## Retouch: blur, pixelate, red eye, clone and heal

`POST /photos/edit/retouch` (#4207) hides regions a person draws, to share a photo without a face or a house number,
takes the red out of eyes lit by a flash inside circles a person draws around them (#4512), and paints pixels copied
from one place over another with a round brush, the clone stamp (#4513), or heals a spot from a nearby patch
(#4514). The viewer opens it from **More › Retouch**. The edit is a list of regions, each a rectangle, an ellipse or
a freehand outline in fractions of the upright photo, with an effect and a strength, or a clone or heal stroke,
applied in order. `pkg/util/photoretouchutil` renders it and
`quark_widgets`' `PhotoRetouchRenderer` previews it with the same integer math, held to the same bytes by
`pkg/util/photoretouchutil/testdata/vectors.json`.

- **Blur** is three box blurs approximating a Gaussian. **Pixelate** sets each pixel to the mean of its square block,
  on a grid from the photo's top-left corner. Only pixels whose centers lie inside the shape change.
- **Red eye** (`redEye`) always takes an ellipse, which the editor locks its shape to, and ignores the strength. Inside
  the ellipse a pixel whose red is above 60 and more than 1.5 times both its green and its blue has its red set to the
  mean of the two, which takes out the color and darkens it; every other pixel keeps its value. The ratio is compared
  as `2r > 3·max(g, b)`, in whole numbers, so Go and Dart agree. The threshold is a classic one: a flash-lit pupil is
  far past it, while skin and the white of the eye fall short. Nothing detects an eye or a face. A pixel reads only
  itself, so the region has no halo and costs a band nothing beyond its own rows.
- **Clone** (`clone`) always takes a `stroke`: an open path of points, a `brush` (`size` as a share of the long side,
  up to 25%, `hardness` and `opacity`) and an `offset`, where the pixels come from relative to where they land, in
  fractions of the photo. It is a region kind rather than a step kind of its own, so undo, redo, select and remove are
  the ones the other regions use, and the brush is the input markup (#4196) can share. The editor sets the offset to
  the picked source less the stroke's first point, so every stroke starts copying at the source. A pixel within
  `hardness` × the radius of the path gets the full `opacity`; past that the weight falls in a straight line to nothing
  at the radius. The weight is rounded to 256ths and blended as `(dst·(256 − w) + src·w + 128) >> 8`, with each float
  product rounded on its own so Go (which may fuse a multiply and an add) and Dart agree. The source is the photo as
  the regions before the stroke left it, never the stroke itself, so a stroke over its own source does not smear. A
  pixel whose source is off the photo keeps its value.
- **Heal** (`heal`) is a clone stroke whose copy is moved to the spot's colors. Its ring is the pixels farther than
  the brush's radius from the path and nearer than the radius plus half of it (at least 2 pixels). The shift is the
  mean red, green and blue of that ring less the mean of the same ring `offset` away, over the ring pixels with both
  on the photo, as the regions before the heal left them, rounded; each copied pixel gets it added, kept from 0 to
  255 (to its alpha in Go's premultiplied pixels), and blends in with the brush's feathered weight as a clone does.
  The editor picks the `offset` when the stroke ends, by classic patch matching on the preview as the steps before
  it leave it (`PhotoRetouchRenderer.findHealOffset`): the sum of squared differences between the spot's ring,
  thinned to 512 pixels, and the ring at each candidate offset, on a grid at most 48 a side and a quarter of the brush
  apart or closer, in a window twice the ring's size around the spot. A candidate's ring box has to clear the spot's
  and lie on the photo. Ties go to the nearer offset, then to the first in rows from the top, so the search is
  deterministic. The offset travels in the request, so the Quark never searches, and the preview and the save use
  the same patch. A selected clone or heal draws a ring where it copies from; dragging the ring moves the source as
  a step of its own. No AI, no learned model, no generative fill.
- **The floor.** A region's blur standard deviation is at least 0.4% of the photo's long side and an eighth of the
  region's short side; a block is at least 0.8% of the long side and a sixth of the short side. A face or a line of
  text drawn around closely comes out as a smear or a few flat blocks, whatever its size. Strength raises that up to
  four times, capped at 3% (blur) and 6% (blocks) of the long side.
- **Tiles.** For each band, the renderer walks the regions from last to first to find the area each one has to read,
  applies only the regions that reach the band, and copies the band out. A region far from a band costs it nothing.
  A clone's source can be anywhere in the photo, so it is not a halo: the first band a stroke reaches renders the
  stroke's whole source area, with the regions before it applied, into a buffer of its own and keeps it for the
  bands after (up to 4M pixels across all strokes, past which each band renders only the part it needs). A stroke
  touches only the bands under its brush. A heal's shift needs its whole ring, so before the first band renders,
  each heal, in order, sums its ring and the ring offset away 256 rows at a time, each band rendered with the
  regions before it on a buffer of its own; every band then adds the same shift.
- **One decode at a time.** The save takes an IO semaphore decode slot, as light and color does, since it decodes the
  whole photo.
- **Undo, redo and removal** live in the editor (`PhotoRetouchController`): each region drawn, each removal and each
  source moved is a step, and only the regions as they stand are sent on save.
- **Redaction and the original.** Save keeps the unedited photo in `.quark-originals`, which anyone who can read the
  folder can download. The editor says so under the tools: share the photo as it shows, never **Download original**.

## Markup: pen, highlighter, arrows, shapes and text (#4196, #4641)

`POST /photos/edit/markup` draws on a photo, the way a person circles a detail or points at something before sharing
it. The viewer opens it from the **Markup** tab of **Edit**. The edit is a list of marks drawn in order, each a `tool`, its points
in fractions of the upright photo, an opaque `color` and a `width` as a fraction of the photo's long side (up to 10%).
`internal/photos/markup.go` renders it and `quark_widgets`' `PhotoMarkupCanvas` previews it with Flutter's own
stroking, so the two agree in shape rather than to the byte.

- **Pen** is a line through the points with round caps and joins. **Highlighter** is the same line at 40% opacity,
  rasterized as one outline, so it is no darker where it crosses itself. **Arrow** is a line from the first point to
  the second with a head of two lines at 30° to the shaft, four line widths long or the shaft's length if that is
  shorter. **Rectangle** and **ellipse** are outlines of the box with opposite corners at their two points.
- **Pen pressure (#4643).** A pen or highlighter line drawn with a stylus that reports pressure carries `pressures`,
  one per point from 0 to 1, and is that fraction of its `width` at each point. `PhotoMarkupCanvas` reads
  `PointerEvent.pressure` against `pressureMin` and `pressureMax`; a mouse, a finger, or a stylus without a range
  sends none, and a line without them renders byte for byte as it did before.
- **Text** (#4641) is a box whose one point is its top-left corner, with `text` and a `size`, its em as a fraction
  of the photo's long side (up to 25%), and no `width`. It is set in Go Regular, the font in
  `golang.org/x/image/font/gofont`: `quark_widgets` bundles the same TTF as its `GoRegular` family, and
  `TestMarkupTextFontMatchesTheEditors` fails if the two files differ. The box does not wrap: each newline starts a
  line, 1.2 ems below the last, and the first baseline sits 0.95 ems below the top. Glyphs advance by the font's
  advances with no kerning (Go Regular has no kerning to apply), so the preview and the save set each glyph in the
  same place. A text mark holds at most 500 characters on 20 lines, an edit 2,000 characters in all, and the Quark
  refuses a character Go Regular cannot draw, such as an emoji, rather than save something the preview did not
  show. `internal/photos/markup_text.go` lays it out.
- **Rendering.** Each mark becomes a set of closed outlines, a disc at each point and a rectangle along each segment,
  all wound the same way so overlaps cover a pixel once, and `golang.org/x/image/vector` fills them. Between two
  points pressed differently, the segment is the trapezoid on the two discs' outer tangents. A glyph's contours keep
  the font's winding instead, so the counter of an "o" stays empty, and its curves are flattened to within a tenth of
  a pixel. Points snap to 1/256 of a pixel, and each fill starts on a 64-row tile, because `vector`'s fixed-point
  math carries rounding from one row to the next. Together these make a band rasterize a mark exactly as the whole photo would, with no seam between
  bands. A band only touches the marks whose bounds reach it.
- **The eraser** in the editor removes a whole mark it touches, as a step of the history. Nothing erases pixels of
  the photo.
- **Undo and redo** live in the editor (`PhotoMarkupController`): each mark drawn and each mark erased is a step, and
  only the marks as they stand are sent on save. A saved markup can be reopened and changed (below).
- **Not yet.** No AI: no shape or handwriting recognition.

### A saved signature (#4642)

The **Signature** tool places one signature per account. The person draws it once on `quark_widgets`'
`PhotoSignaturePad`, and it is kept as pen strokes in a box: each point in fractions of the box, the box's width over
its height (`aspect`, 0.1 to 10), and the line's width as a fraction of the box's long side. After that a tap on the
photo places it centered there at 35% of the photo's width, and a drag sizes it from where the drag starts, keeping
its shape. A box that would leave the photo is moved and shrunk onto it. **Change signature** redraws it.

Placing it is the client's: `PhotoMarkupSignature.place` turns each stroke into an ordinary `pen` mark, scaled into
the box in the color picked, with its width scaled from the box to the photo. `PhotoMarkupController` adds those marks
as one step, so one undo takes the whole signature off. `POST /photos/edit/markup` gets nothing new, so a placed
signature saves, copies and reverts as any markup does, and the Quark never draws a signature as such.

The signature is account data kept as presets are, in one JSON file in the account's home on the internal drive,
`users/<username>/.quark-photo-signature.json`, rather than in a table. `internal/photos/signature.go` reads and
writes it; `storageutil.IsInternalName` hides it from every listing. `GET`, `PUT` and `DELETE
/photos/markup/signature` act only on the signed-in caller's own file, so no account can read or change another's,
and a request without an account is 403. A signature holds 1 to 32 strokes and at most 4,096 points, and a `PUT` body
over 1 MiB is 413. Deleting it leaves the photos it was placed on as they are: a placed signature is pixels in the
file.

### Reopening a saved markup (#4644)

The saved photo is still the rendered file, but a **Save** over it also keeps the marks, so the editor can open them
again and they can be erased, undone or added to.

- **Where.** `.quark-originals/<name>.json`, beside the kept original, holds `{"photo": {"size", "modTime"},
  "markup": {"marks": [...]}}`. It is a companion of the original in `sidecarutil` (`ManagerConfig.Companions`), so
  it moves when the photo is moved or renamed, stays while the photo waits in the trash, and is swept with the
  original once the photo is gone for good. Backups carry it with the rest of `.quark-originals`. No table holds it.
- **Only while they describe the photo.** `photo` is the photo's size and modified time just after the save that wrote
  the marks. Anything else that writes the photo afterwards (another tool's Save, an upload over it, a date fix)
  leaves a photo the marks no longer describe, and reading them reports none. `EditStore.Save` also drops them on
  any save that does not pass marks of its own, so every other editor flattens them by saving.
- **Always from the original.** Marks are kept only when the photo is the kept original with them drawn on: on the
  Save that keeps the original, or on one rendered from it. When the photo carries kept marks, `SaveMarkup` renders
  from the original rather than the photo, so a mark taken out is gone rather than painted over. Markup saved over a
  photo another tool already changed draws over that edit, as before, and keeps no marks, since rendering them again
  from the original would throw the other edit away.
- **Reopening.** `GET /photos/edit/markup` answers the kept marks, and `GET /photos/edit/markup/base` an upright
  preview of what they are drawn over: the original, or the photo itself when it carries none. The editor starts its
  history from the kept marks over that preview, so **Save** is off until something changes and Undo stops there.
- **Taking every mark back.** Saving no marks over a photo that carries kept marks reverts it: the original comes
  back byte for byte, with the marks and the kept copy gone. **Save as copy** needs a mark, and a copy keeps no marks.
- **Other editors.** Only markup is kept this way so far. Another editor's settings would join the same file as a
  field of their own; until one does, its Save flattens the marks.

## Presets, history and applying to many photos (#4205)

The editor keeps a session's history in `PhotoAdjustController` on the client. Each change is a step named after
what it did ("Shadows +30", "Preset Warm", "Reset"), and a slider drag is one step from touch to release. Undo and
redo walk the steps, and a change made after an undo drops the steps that were ahead. **Show original** shows the
preview of the photo as the session opened, which the editor draws first anyway. History is not stored: a Save
renders the edit into the file, so the next session starts from the saved photo, and **Revert to original** still
brings back the kept original.

**A preset** is a name and a set of the light and color values, levels, curves, color bands, detail and effects above, nothing else: no crop,
geometry, retouch or markup. An account's presets are one JSON file, `users/<username>/.quark-photo-presets.json`, in its home on the
internal drive, rather than rows in a table (`AGENTS.md`, "Minimizing Database Usage"). The per-account settings
row was not used because a new account starts from a copy of an admin's settings (#1914), which would hand it the
admin's presets. `storageutil.IsInternalName` hides the file from every listing, the way it hides
`.quark-originals`, and a [backup](backup.md) carries it with the rest of the home. The handlers name the file from
the signed-in caller's username, so no request reaches another account's. `photos.PresetStore` writes it under one
lock, through `vfs.Write`, so two clients saving at once keep both presets. An account keeps at most 200 presets,
each named in 1 to 64 characters, unique without regard to case.

**Apply preset** on a selection queues one job of kind `photo_apply_preset`. It stores the adjustments themselves,
not the preset's id, so renaming or deleting the preset while it runs changes nothing. For each photo in turn, the
job checks the account's access as it stands then, takes an IO semaphore decode slot, and calls
`photoadjustutil.Save`, so each photo finishes exactly as a save in the editor does: over the photo with its own
original kept, so it reverts on its own, or as a copy with **Save as copies**. A photo the Quark cannot save over
(anything but JPEG or PNG) gets a copy, which is all the editor offers for one. A photo that fails is recorded and
the job goes on, ending failed with "n of m photos could not be edited". Its progress shows in the jobs list.

| Method   | Route                        | Needs                                                                 |
| -------- | ---------------------------- | --------------------------------------------------------------------- |
| `GET`    | `/photos/presets`            | a signed-in account; lists its own                                     |
| `POST`   | `/photos/presets`            | a signed-in account; 409 for a taken name, 422 past 200               |
| `PATCH`  | `/photos/presets/{id}`       | a signed-in account; 404 for an id it does not have                   |
| `DELETE` | `/photos/presets/{id}`       | a signed-in account; 404 for an id it does not have                   |
| `POST`   | `/photos/edit/adjust/batch`  | what `/photos/edit/adjust` needs, for every photo, before it queues   |

The app forgets a photo's cached bytes on any `upload` event for it, so a photo the job saved over shows its edit
on every client.

## Auto-fix, and copy and paste edits (#4197)

**Auto** in the editor asks `POST /photos/edit/adjust/auto` for levels chosen from the photo's own histogram, and
applies them as one step named "Auto". Nothing is saved: the editor previews and saves them as any adjustment, and
pressing **Auto** again puts back the levels it replaced. It only sets the Levels panel's values, which the panel
then shows and the person can move on from; every slider stays where it was. The math is classic and
deterministic, in `internal/photos/autofix.go`:

1. The photo is averaged onto a grid at most 256 pixels on its long side, transparent pixels left out. A photo
   whose mean luma is within 0.02 of black or white is too dark or too bright to judge, and gets nothing.
2. **Gray-world white balance.** Each channel's mean `m_c` is brought to the mean of the three, `m̄`, by that
   channel's level gamma `γ_c = ln(m_c) / ln(m̄)`, held to 0.8 to 1.25. If any channel's mean is within 0.02 of
   black or white, the photo is not balanced.
3. **Auto levels.** The balanced pixels' integer Rec. 709 luma, in 256 bins, gives the RGB black point at the bin
   below which 0.5% of the pixels fall and the white point at the bin above which 0.5% fall. Black is at most 0.25
   and white at least 0.75, so a dark or bright photo is not stretched into noise.
4. **A gentle midtone curve.** The RGB gamma is the square root of the gamma that would bring the leveled mean luma
   to 0.5, held to 1/1.5 to 1.5.

A black point within 0.01 of 0, a white point within 0.01 of 1 and a gamma within 0.01 of 1 are left at the
identity, and every value is rounded to 0.001, so floating-point noise between machines cannot move a result.
`TestAutoFix_FixturesArePinned` pins the exact values on a fixed set of photos (the format corpus's PNG and JPEG
and synthetic ramps); a change to the formula that moves one changes this section too.

**Copy edits** in the editor copies its adjustments as they stand (light, color, per-color HSL, levels and curves; never crop,
geometry, retouch or markup) to a clipboard the app keeps for the session. **Paste edits** in the editor applies
them as one step. **Paste edits** on a selection sends them to `POST /photos/edit/adjust/batch` as one job, named
"Edit n photos", the same job **Apply preset** queues: each photo is saved over with its own original kept, so it
reverts on its own, unless the person picks **Save as copies**.

**Copy edits** also works on a saved photo (#4656). The adjust Save that keeps a photo's original keeps its
adjustments as the edit's instructions, the `adjustments` field of `.quark-originals/<name>.json` beside that
original, the same file a markup Save keeps its marks in (#4644), so they follow a move, go with a revert and are
swept with the original. `GET /photos/metadata` returns them as `editAdjustments`, and the viewer's menu offers
**Copy edits** for such a photo, filling the same clipboard as the editor. So the clipboard lasting only as long
as the app loses nothing that cannot be copied again after a reload or on another device. A photo pasted onto and
saved over keeps the pasted adjustments as its own: they are what made it. The instructions hold only while the
photo is what that Save wrote, so a second adjust Save, which starts from the edited photo rather than the
original, drops them along with any other Save does, and the photo offers no **Copy edits** until it is reverted
and adjusted again. No table holds them.
`TestPhotoPasteEdits_FiftyPhotos` pastes onto 50 photos, checks every one got the same edit and kept its original
byte for byte, and reverts them one at a time.

## Order of writes

| Step           | What happens                                                                    | A crash here leaves                               |
| -------------- | ------------------------------------------------------------------------------- | ------------------------------------------------- |
| Save, 1        | Copy the photo to `.quark-originals/<name>`, refused if one is there            | The photo untouched, perhaps with a copy of itself kept |
| Save, 2        | Stream the edit over the photo through `vfs.Write` (temp file, fsync, rename)   | The old photo or the new one, never part of each  |
| Revert, 1      | Stream the kept original over the photo the same way                            | The edited photo, original still kept             |
| Revert, 2      | Delete the kept original                                                        | The reverted photo with its original still kept; a second Revert finishes |

Revert writes the original rather than renaming it into place, so the photo's modified time moves forward. The
thumbnail cache and the backup mirror both read a modified time that went backwards as "nothing changed", and a
rename would bring back the original's old time. The cost is that a reverted photo carries the time of the revert.

Save, Save as copy and Revert each publish `upload` for the file they wrote, so open clients, the photo index, the
thumbnail version and the backup mirror all see the change. Work on one photo runs under one lock, from a fixed
set of striped mutexes on the `photoeditutil.Store` in `deputil.Dependencies`.

## Following the photo

`Store.Watch` subscribes to the event bus, on every drive:

- **Rename or move** (`move`): the kept original moves to `.quark-originals/<new name>` beside the photo's new
  path. An original already there belonged to the file the move replaced, and gives way. A folder move needs
  nothing: its `.quark-originals` travels inside it.
- **Trash** (`delete`): the original stays where it is, so restoring the photo from the trash brings Revert back
  with it. A trashed folder takes its originals into the trash.
- **Permanent delete** (`trash_changed`): for each folder that has had a delete since startup, an original is
  removed when its photo no longer exists and no trash item would restore to that path.

## Backups

A kept original is the only copy of the camera's bytes, so a backup holds it although no listing shows it.
`storageutil.IsBackedUpInternalName` names the folder, and `walkBackedUp` in `pkg/backup` is the walk that visits
it. The snapshot run, its manifest, verify, restore and the live mirror's reconcile all use that walk, and the
mirror copies a folder's originals whenever it copies something in the folder. So a restored photo can still be
reverted. `.quark-versions` is not backed up: it is history that retention prunes anyway.

## Access

| Method | Route                 | Needs                                                              |
| ------ | --------------------- | ------------------------------------------------------------------ |
| `POST` | `/photos/edit` with `mode=replace` | write on the photo                                    |
| `POST` | `/photos/edit` with `mode=copy`    | read on the photo, write on the folder the copy goes to |
| `POST` | `/photos/edit/geometry` | as `/photos/edit` for the same `mode`                            |
| `POST` | `/photos/edit/geometry/preview` | read on the photo                                        |
| `POST` | `/photos/edit/retouch` | as `/photos/edit`, by its `mode`                                  |
| `POST` | `/photos/edit/markup` | as `/photos/edit`, by its `mode`                                   |
| `GET` `PUT` `DELETE` | `/photos/markup/signature` | a signed-in account; only its own signature              |
| `GET`  | `/photos/edit/markup` | read on the photo                                                  |
| `GET`  | `/photos/edit/markup/base` | read on the photo                                             |
| `GET`  | `/photos/edit/raw-develop` | read on the RAW photo                                         |
| `PUT`  | `/photos/edit/raw-develop` | write on the RAW photo (writes only `.quark-originals/<name>.json`) |
| `POST` | `/photos/edit/raw-develop/preview` | read on the RAW photo                                 |
| `POST` | `/photos/edit/raw-develop/auto` | read on the RAW photo                                    |
| `POST` | `/photos/edit/raw-develop/export` | read on the RAW photo, write on the destination folder |
| `POST` | `/photos/edit/revert` | write on the photo                                                 |

## Camera RAW development (#4208)

The **Develop** tab of the photo viewer's **Edit** opens the RAW development editor for camera RAW photos. Unlike
destructive raster saves, the original RAW file is **never modified** and never duplicated into `.quark-originals/`:

- **Recipe storage.** **Save** writes only the small JSON `RawDevelopRecipe` (`exposure`, `warmth`, `tint`,
  `highlights`, `whiteBalance`) inside `.quark-originals/<name>.json` (`EditInstructions.RawDevelop`), stamped with
  the RAW file's size and modified time. `sidecarutil`'s companion-only `Follow` and `Sweep` move it with the RAW
  file and clean it up on trash purge.
- **Sensor decoding and bounded memory.** When LibRaw's `dcraw_emu` (preferred) or `dcraw` is on `PATH` and the
  namespace implements `vfs.HostPather`, the Quark streams 16-bit linear sRGB PPM directly from stdout (`-4 -o 1
  -H 2` or `-H 5` when highlight recovery is active, `-h` half-size for previews and Auto, `-q 3` AHD for full-size
  export). Every stream checks `MaxDecodePixels` and `MaxDecodeBytes` from the PPM header before allocating buffers,
  serializes heavy sensor decodes one at a time (`rawDevelopSem` on top of `iosemutil.Raw`), scales preview rows
  down into a bounded accumulator, and streams full-size JPEG exports 16 rows at a time into `EditStore.SaveCopy`.
  Without an external RAW decoder or host path, the Quark falls back to decoding the embedded RAW preview in pure Go
  and applies the same linear-light white balance, EV exposure, highlight reconstruction, and sRGB transfer math.
| `GET`  | `/photos/metadata`    | read on the photo; `originalPath` is set once an edit was saved over it, `editAdjustments` while an adjust Save's instructions are kept |
| `GET`  | `/files/download`     | read on the folder; this is how **Download original** fetches `originalPath` |

Access is granted on a path and everything under it, so whoever can read a photo's folder can read its kept
original, and nobody else can.

## Known gaps

| What happens                                                        | Result                                                                |
| ------------------------------------------------------------------- | --------------------------------------------------------------------- |
| A file is uploaded over an edited photo, or to the path of one waiting in the trash | The kept original stays, so the new file offers Revert to a photo it never was |
| A photo is moved to another drive                                   | Its original stays on the first drive, hidden, and Revert is gone     |
| A move event is missed (subscriber overflow, restart)               | The original is left at the old path until a delete in that folder sweeps it |
| Revert                                                              | The stored rotation, which is an instruction and not part of the file, is kept |
| A redacted photo saved over                                         | Its kept original still shows what was hidden, to anyone who can read the folder, until **Revert** or the photo is deleted |
| An account's home is renamed or missing                             | Its presets go with the home, or saving one is refused until the home is repaired |
| Two Quark instances save presets for one account at the same moment | One of the two presets can be lost: the lock is per process |
