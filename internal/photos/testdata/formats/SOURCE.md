# Photo format fixture corpus

<!-- cspell:ignore avifenc cjxl libheif libjxl libaom -->

Real files for the photo format tests (#4156), one directory per format or camera brand. Every file here has a
row in the table below. `TestFormatCorpus` in `internal/photos/format_corpus_test.go` reads the table and
fails when a listed file is missing, when its size or SHA-256 differs, or when a file in this directory has no
row.

Rules for adding a file:

- The license has to be known and has to allow redistribution. Prefer CC0;
  [raw.pixls.us](https://raw.pixls.us/) publishes camera samples under it.
- No photo of an identifiable person.
- Pick the smallest sample the camera offers.
- Add the row in the same change as the file. Paths are relative to this directory.

## Files

| File | Camera or tool | Source | License | Bytes | SHA-256 |
| --- | --- | --- | --- | --- | --- |
| `avif/irot-3-exif-6.avif` | avifenc 1.4.2 | generated from the Nikon D2H sample, see Generated files | CC0-1.0 | 7104 | `4680827904776d329c480cedd8773894c35ced48153289e315a9e0e6915f9ad6` |
| `avif/photo.avif` | avifenc 1.4.2 | generated from the Nikon D2H sample, see Generated files | CC0-1.0 | 6918 | `cbe02e9e5ce41de928d349655b03ee1e7c57c290abbf395446d82cec19136c66` |
| `bmp/photo.bmp` | ImageMagick 7.1.2-34 | generated from the Nikon D2H sample, see Generated files | CC0-1.0 | 203574 | `6c81227c87b82ed737b0b1c15f7d5c730c708580e8295c35abc1d37f33250cdc` |
| `heic/flat-30mp.heic` | ImageMagick 7, heif-enc (libheif 1.23.7) | generated, one flat color, see Generated files | CC0-1.0 | 7328 | `dd27574697cd97539584f719516f16cebc26a27f38a9474c18fc9809b14886dd` |
| `heic/irot-3-exif-6.heic` | heif-enc (libheif 1.23.7) | generated from `jpeg/orientation-6.jpg`, see Generated files | CC0-1.0 | 13051 | `7ae98ab9fbd70fba1b915d64cb1a3f33f313ff20a5a5cc556eafb156be3d672c` |
| `heic/photo.heic` | heif-enc (libheif 1.23.6) | generated from the Nikon D2H sample, see Generated files | CC0-1.0 | 13729 | `3ab8d4cb7e5d16d07234dc55bcd1c5f2424a4d6dae92bd73b64853129bbbb597` |
| `jpeg/orientation-6.jpg` | ImageMagick 7.1.2-34, exiv2 0.28.9 | generated from the Nikon D2H sample, see Generated files | CC0-1.0 | 15768 | `b79cd7db77a4ef5f537224a44b90efb8007f600ba2f0928883be853190ef1245` |
| `jxl/orientation-6.jxl` | cjxl 0.13.0 | generated from `jpeg/orientation-6.jpg`, see Generated files | CC0-1.0 | 12862 | `f155d0c072b5e5389862fd368fc8c9492d966e80b820856b213c4d9edfc144f4` |
| `jxl/photo.jxl` | cjxl 0.12.0 | generated from the Nikon D2H sample, see Generated files | CC0-1.0 | 13593 | `f5ed55b296b269b4df98f7fb235ddd929f40486cdba37f0c77f9228f20ed12f7` |
| `png/photo.png` | ImageMagick 7.1.2-34 | generated from the Nikon D2H sample, see Generated files | CC0-1.0 | 106477 | `28ee725b0b93a5d06b0c593a0323a4ca1a5afdd90debbcec1a2228893edd04f8` |
| `tiff/rgb16.tif` | ImageMagick 7.1.2-34 | generated from the Nikon D2H sample, see Generated files | CC0-1.0 | 358852 | `9efdd666e5e5a81b2205f16e4a80bd7af5130712ba0d76a84cdd661e621e1e00` |
| `tiff/tiled.tif` | ImageMagick 7.1.2-34 | generated from the Nikon D2H sample, see Generated files | CC0-1.0 | 208256 | `29192608872074e39cc96ddc0ff61d17526cc191815310caef697c64fd66c24c` |

## Generated files

Every generated file but `heic/flat-30mp.heic` comes from one CC0 photo, a color chart on a porch post with nobody in it: the Nikon D2H
sample from raw.pixls.us.

- Source: <https://raw.pixls.us/getfile.php/5227/nice/Nikon%20-%20D2H%20-%2012bit%2012bit%20compressed%20(Lossy%20(type%201))%20(3:2).NEF>
- License: CC0-1.0
- Size: 3236017 bytes
- SHA-256: `155edb938f884ea7372ce98d4ff5f965c3e413b43b95bc9923da6e92082cf914`

The commands, run on Arch Linux with ImageMagick 7.1.2-34 (Q16-HDRI, LibRaw 0.22.2 for the NEF), avifenc
1.4.2 (libaom 3.15.2), cjxl 0.12.0, heif-enc from libheif 1.23.6 and exiv2 0.28.9. `$SRC` is the NEF. The
encoders are not byte-for-byte reproducible across versions, so a regenerated file needs its row updated.

```bash
# 8-bit RGB PNG, 320x212. The AVIF, JPEG XL and HEIC files are encoded from it.
magick "$SRC" -resize 320x -depth 8 -strip png/photo.png

# JPEG stored on its side (212x320) with EXIF Orientation 6, so it displays upright as 320x212.
magick "$SRC" -resize 320x -rotate -90 -depth 8 -strip -orient right-top -quality 85 jpeg/orientation-6.jpg
exiv2 -M"set Exif.Image.Orientation Short 6" jpeg/orientation-6.jpg

# 16 bits per sample, one strip, Deflate.
magick "$SRC" -resize 320x -depth 16 -strip -compress zip tiff/rgb16.tif

# 8 bits per sample, 128x128 tiles, LZW.
magick "$SRC" -resize 320x -depth 8 -strip -compress lzw -define tiff:tile-geometry=128x128 tiff/tiled.tif

# 24-bit Windows BMP (BITMAPINFOHEADER).
magick "$SRC" -resize 320x -depth 8 -strip BMP3:bmp/photo.bmp

avifenc -q 60 png/photo.png avif/photo.avif

# Stored on its side (212x320) with an irot of 3 (270° anticlockwise, so 90° clockwise), which displays it upright
# as 320x212, and an EXIF Orientation of 6 that says the same thing. exif.bin is a bare big-endian TIFF header
# with one IFD entry, Orientation = 6.
magick png/photo.png -rotate -90 side.png
printf 'MM\x00\x2a\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00\x06\x00\x00\x00\x00\x00\x00' > exif.bin
avifenc -q 60 --irot 3 --exif exif.bin side.png avif/irot-3-exif-6.avif
cjxl -q 85 png/photo.png jxl/photo.jxl
# Stored on its side (212x320) in a container with codestream orientation 6 and EXIF Orientation 6,
# displaying upright as 320x212 (cjxl 0.13.0).
cjxl --lossless_jpeg=0 -q 85 jpeg/orientation-6.jpg jxl/orientation-6.jxl
heif-enc -q 60 -o heic/photo.heic png/photo.png
# heif-enc turns the JPEG's EXIF Orientation 6 into an irot of 3 and keeps the EXIF, as an iPhone portrait photo
# carries both (libheif 1.23.7).
heif-enc -q 60 -o heic/irot-3-exif-6.heic jpeg/orientation-6.jpg
# One color at 6000x5000, over the pixel cap of the embedded HEIC decoder in a few kilobytes.
magick -size 6000x5000 xc:'#336699' -depth 8 flat.png
heif-enc -q 10 -o heic/flat-30mp.heic flat.png
```
