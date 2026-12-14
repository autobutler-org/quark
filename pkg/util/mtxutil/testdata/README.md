# MTX test fixtures

- `Roboto-Regular.fntdata` is an embedded font part, unchanged, from a deck Google Slides exported to `.pptx`: an
  Embedded OpenType 2.2 header with flags `0x4`, holding Roboto Regular (version 3.015) compressed with MicroType
  Express. The deck listed it as the regular style of "Roboto Light".
- `Roboto-Regular-latin.ttf` is the same Roboto version as Google Fonts serves it
  (`https://fonts.googleapis.com/css?family=Roboto:400`), a Latin subset of the font above. The tests compare the
  decoded font with it glyph by glyph.

Roboto is by Christian Robertson and is licensed under the Apache License, Version 2.0
(<https://www.apache.org/licenses/LICENSE-2.0>).
