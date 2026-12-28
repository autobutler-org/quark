# Photo format fixture corpus

<!-- cspell:ignore avifenc cjxl libheif libjxl libaom -->

Real files for the photo format tests (#4156), one directory per format or camera brand. Every file here has a
row in the table below. `TestFormatCorpus` in `internal/photos/format_corpus_test.go` reads the table and
fails when a listed file is missing, when its size or SHA-256 differs, or when a file in this directory has no
row.

The RAW camera samples under `raw/` are about 286 MB, so git ignores them. `make setup/raw-samples` downloads
them from our own copy, the public package `ghcr.io/autobutler-org/quark/raw-samples`, and takes a sample that is
not there yet from the URL in its row. It fails when a SHA-256 differs. `.github/workflows/raw-samples.yml`
publishes the package when this file changes on `main`. The Makefile targets that test `internal/photos` run
`make setup/raw-samples` first. `TestFormatCorpus` fails, naming that target, when a sample has not been
fetched.

Rules for adding a file:

- The license has to be known and has to allow redistribution. Prefer CC0;
  [raw.pixls.us](https://raw.pixls.us/) publishes camera samples under it.
- No photo of an identifiable person.
- Pick the smallest sample the camera offers.
- Add the row in the same change as the file. Paths are relative to this directory.
- A RAW sample goes under `raw/` and is not committed. Its source cell is the download URL in angle brackets.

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
| `raw/apple-iphone-12-pro.dng` | Apple iPhone 12 Pro | <https://raw.pixls.us/getfile.php/4264/nice/Apple%20-%20iPhone%2012%20Pro%20-%208bit%20(4:3).DNG> | CC0-1.0 | 29195592 | `e91e77a4533ed7cce551d83330676ea5c47dd5e55fb38adda7819366afdbdfc2` |
| `raw/canon-eos-40d.cr2` | Canon EOS 40D (sRAW2) | <https://raw.pixls.us/getfile.php/2102/nice/Canon%20-%20EOS%2040D%20-%20sRAW2%20(sRAW)%20(3:2).CR2> | CC0-1.0 | 5805950 | `ba644e7dd2abe74eca260e67f0206ff113bf0f62e710f8130611e964d6be5bf1` |
| `raw/canon-eos-r6.cr3` | Canon EOS R6 (3:2) | <https://raw.pixls.us/getfile.php/4659/nice/Canon%20-%20EOS%20R6%20-%203:2.CR3> | CC0-1.0 | 5273174 | `74abb0a113d075ad9887a058082f40dd2a938c4813a08474d82356f11a027778` |
| `raw/epson-r-d1.erf` | Epson R-D1 | <https://raw.pixls.us/getfile.php/2680/nice/Epson%20-%20R-D1%20-%2012bit%20(3:2).ERF> | CC0-1.0 | 9958994 | `09d8e533d93116294a9f3e161ed868e929454c7b946e083b644bd6bb75bcb5e4` |
| `raw/fujifilm-finepix-s5000.raf` | Fujifilm FinePix S5000 | <https://raw.pixls.us/getfile.php/2726/nice/Fujifilm%20-%20FinePix%20S5000%20-%204:3.RAF> | CC0-1.0 | 6851240 | `dabd5e74521a6980156be9fd4b88d0c37b0fe4d0e0e6f5c12db8cffff1b76297` |
| `raw/google-pixel-4-xl.dng` | Google Pixel 4 XL | <https://raw.pixls.us/getfile.php/3502/nice/Google%20-%20Pixel%204%20XL%20-%2016bit%20(4:3).dng> | CC0-1.0 | 11402436 | `0c03a6c93b4b8593cd0e4426166e6389710007238b82eb23861ef191322f0c54` |
| `raw/hasselblad-h3d.3fr` | Hasselblad H3D | <https://raw.pixls.us/getfile.php/2851/nice/Hasselblad%20-%20H3D%20-%2016bit%20(4:3).3FR> | CC0-1.0 | 53594112 | `34fdb93cb215e4f419ae0f7252c57b881fa381003124b4f9c143d27741f211b3` |
| `raw/kodak-dcs760c.dcr` | Kodak DCS760C | <https://raw.pixls.us/getfile.php/1347/nice/Kodak%20-%20DCS760C%20-%2012bit%20(3:2).DCR> | CC0-1.0 | 7547392 | `d0e6bd0a3339daff884e73a08fed8e75b20fe05bba438fc185e3f0bd019d0da8` |
| `raw/leaf-aptus-22.mos` | Leaf Aptus 22 | <https://raw.pixls.us/getfile.php/3196/nice/Leaf%20-%20Aptus%2022%20-%2016bit%20(4:3).mos> | CC0-1.0 | 23423633 | `8a1a101cb3940b0648af54a721d92e6fb8612dd29a0909036ea2753196a00ec2` |
| `raw/leica-d-lux-5.rwl` | Leica D-LUX 5 (1:1) | <https://raw.pixls.us/getfile.php/2811/nice/Leica%20-%20D-LUX%205%20-%201:1.RWL> | CC0-1.0 | 10355200 | `ceeb5e5bf2358c04706e807bc023971e085d969b6f36491a57ecff051a05e8d3` |
| `raw/minolta-dimage-5.mrw` | Minolta DiMAGE 5 | <https://raw.pixls.us/getfile.php/7795/nice/Minolta%20-%20DiMAGE%205%20-%204:3.MRW> | CC0-1.0 | 6422144 | `d60bfd80bcb1f7b9c88b14a5e46ea27885bbf92d990ab30b3939288678fea0d9` |
| `raw/nikon-coolpix-p1000.nrw` | Nikon COOLPIX P1000 (12-bit uncompressed) | <https://raw.pixls.us/getfile.php/3381/nice/Nikon%20-%20COOLPIX%20P1000%20-%2012bit%2012bit%20uncompressed%20(4:3).NRW> | CC0-1.0 | 26472704 | `1d9470ee083f914e51aa0be782161b432f27f87dbef551a59ec435f5dbc289dd` |
| `raw/nikon-d2h.nef` | Nikon D2H (12-bit lossy compressed) | <https://raw.pixls.us/getfile.php/5227/nice/Nikon%20-%20D2H%20-%2012bit%2012bit%20compressed%20(Lossy%20(type%201))%20(3:2).NEF> | CC0-1.0 | 3236017 | `155edb938f884ea7372ce98d4ff5f965c3e413b43b95bc9923da6e92082cf914` |
| `raw/olympus-e-10.orf` | Olympus E-10 | <https://raw.pixls.us/getfile.php/5424/nice/Olympus%20-%20E-10%20-%2016bit%20(4:3).ORF> | CC0-1.0 | 7614592 | `2bfdade72439017a60a47aad1e5bbcb1aca36f2be7a21e94a4257a678fb6f4da` |
| `raw/panasonic-dmc-lx7.rw2` | Panasonic DMC-LX7 (1:1) | <https://raw.pixls.us/getfile.php/7008/nice/Panasonic%20-%20DMC-LX7%20-%201:1.RW2> | CC0-1.0 | 3249664 | `d142a23aca836053ed53e9ce3cb3ed2d434541d734d71a94a6eefadcd08bd31b` |
| `raw/pentax-k10d.pef` | Pentax K10D (12-bit compressed) | <https://raw.pixls.us/getfile.php/2239/nice/Pentax%20-%20K10D%20-%2012bit%2012bit%20compressed%20(3:2).PEF> | CC0-1.0 | 9561139 | `e35ae4154a468be3154f5f462e884ba5941f010d3e8f23d347fbec14809f44d3` |
| `raw/phase-one-p40-plus.iiq` | Phase One P40+ (IIQ S) | <https://raw.pixls.us/getfile.php/8010/nice/Phase%20One%20-%20P40+%20-%20IIQ%20S%20(4:3).IIQ> | CC0-1.0 | 11172571 | `61aa32c5947d386f0d5ee465c5183185df6c9cd7ff7eb66ffec12e84b487878c` |
| `raw/samsung-nx500.srw` | Samsung NX500 (normal compression) | <https://raw.pixls.us/getfile.php/3668/nice/Samsung%20-%20NX500%20-%2012bit%2012bit%20normal%20compression%20(3:2).SRW> | CC0-1.0 | 20750652 | `156e43118811bcecb6fcc600b5f41ee1773c4f00b6a5b2dd72e177e35f6596ab` |
| `raw/sigma-dp1.x3f` | Sigma DP1 | <https://raw.pixls.us/getfile.php/1116/nice/Sigma%20-%20DP1%20-%203:2.X3F> | CC0-1.0 | 10317264 | `44508f7df4191aacaecb6461e1841dae002e5b71a4f95a00aa3f52d1c6d6bc5f` |
| `raw/sony-dsc-f828.srf` | Sony DSC-F828 | <https://raw.pixls.us/getfile.php/1351/nice/Sony%20-%20DSC-F828%20-%204:3.SRF> | CC0-1.0 | 17393344 | `07739f94bcab0c7e198d418ac65172d0dce04bb84a7683ecffd0bfe4b32f6d79` |
| `raw/sony-ilce-7s.arw` | Sony ILCE-7S (14-bit compressed) | <https://raw.pixls.us/getfile.php/1582/nice/Sony%20-%20ILCE-7S%20-%2014bit%2014bit%20compressed%20(3:2).ARW> | CC0-1.0 | 6160384 | `a35ebb2fbec929daa5beb20d1ce5c15a8aac7b1a7a231455387f3df8a7442e07` |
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
