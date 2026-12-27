# Video trim and remux playback matrix

<!-- cspell:ignore testsrc keyint lavfi libx264 ExoPlayer libmpv elst demuxes stts mvhd mdhd ffprobe -->

A trim (`POST /videos/trim`) and a remux (the convert job) copy streams without re-encoding (#2378), so a trim
between keyframes carries a lead-in: the frames back to the keyframe before the start. sprocket keeps the
lead-in and hides it, and how it hides it depends on the container. Whether the clip starts at the requested
frame therefore depends on the player as well as the file. This page lists each kind of clip Quark writes, how it
hides its lead-in, and what each of Quark's players is expected to do with it (#3418). It also gives the manual
pass that fills in the observed column.

The file half of every row is automated in
[`internal/videos/playback_matrix_test.go`](../../internal/videos/playback_matrix_test.go): where the clip says it
starts (`actualStartMs`), how long it lasts, and that its audio is within one AAC frame (about 21 ms) of its
video. That bound is the best a copy can do. A wider offset is a bug to file. Do not fix it by re-encoding.

## The players

| Client  | Player                                                                          |
| ------- | ------------------------------------------------------------------------------- |
| iOS     | `video_player` → AVPlayer (AVFoundation)                                         |
| Android | `video_player` → ExoPlayer (Media3)                                              |
| Web     | the browser's `<video>` element                                                  |
| Linux, macOS, Windows | `video_player_media_kit` → libmpv, which demuxes with ffmpeg (#3151, #5678) |

## The matrix

"Expected" is what each player's own documentation and sprocket's notes under "Trim" in its package
documentation say. "Observed" is filled in by the manual pass below. A row whose observed start is the
keyframe while `actualStartMs` is the requested start shows a wrong label, so it gets its own bug ticket.

| Clip                                          | How the lead-in is hidden                                         | `actualStartMs`      | Automated check                                                                              |
| --------------------------------------------- | ----------------------------------------------------------------- | -------------------- | -------------------------------------------------------------------------------------------- |
| mp4 → mp4 trim between keyframes              | one `elst` entry per track                                        | the requested start  | video edit skips the lead-in; audio edit skips less than one AAC frame; tracks play the same length within an AAC frame; duration is end − start |
| mkv → mkv trim between keyframes              | `CodecDelay` per track (RFC 9559)                                 | the requested start  | duration is end − start                                                                      |
| trim into `.ts`                               | not hidden: a transport stream cannot hide a frame                | the keyframe         | start is the keyframe; the clip covers keyframe to end, within 3 frames on B-frame sources (1 frame without B-frames; #5058) |
| mkv → mp4 remux                               | fragmented MP4, `elst` in the movie header                        | n/a (nothing is cut) | output is fragmented; the two tracks' edits are within an AAC frame of each other; duration matches the source |

What each player is expected to show from the start of the clip:

| Clip                | iOS (AVPlayer)                    | Android (ExoPlayer)                                   | Web                                                                         | Linux (libmpv)                                                   |
| ------------------- | --------------------------------- | ----------------------------------------------------- | --------------------------------------------------------------------------- | ---------------------------------------------------------------- |
| mp4 → mp4 trim      | requested start (honors `elst`)   | requested start (honors a single-entry `elst`)        | requested start: Safari is AVFoundation; Chrome demuxes with ffmpeg; Firefox reads `elst` | requested start, or the frame after it (ffmpeg drops a frame that begins before the edit) |
| mkv → mkv trim      | does not play Matroska            | keyframe: its Matroska extractor reads `CodecDelay` for Opus only | Matroska is not a format browsers promise to play; where it plays, unverified | requested start (ffmpeg honors `CodecDelay` on every track)      |
| trim into `.ts`     | keyframe (lead-in shown)          | keyframe                                              | keyframe where TS plays at all (Safari)                                     | keyframe                                                         |
| mkv → mp4 remux     | source start                      | source start                                          | source start                                                                | lead-in at negative times: ffmpeg reads a fragmented file's `elst` as a shift |

### Observed

Not yet run on devices. Fill in one cell per player with the frame number the clip opens on (see the checklist),
the date, and the build.

| Clip              | iOS | Android | Web (browser) | Linux |
| ----------------- | --- | ------- | ------------- | ----- |
| mp4 → mp4 trim    |     |         |               |       |
| mkv → mkv trim    |     |         |               |       |
| trim into `.ts`   |     |         |               |       |
| mkv → mp4 remux   |     |         |               |       |

## Manual pass

1. Make a source whose frames name themselves and whose audio beeps on the second, with a keyframe only every
   three seconds, the sparse GOP a phone writes:

   ```bash
   ffmpeg -f lavfi -i testsrc=size=640x360:rate=24:duration=6 \
     -f lavfi -i sine=frequency=1000:beep_factor=4:duration=6 \
     -c:v libx264 -g 72 -keyint_min 72 -sc_threshold 0 -bf 0 -c:a aac -ar 48000 sparse.mp4
   ffmpeg -i sparse.mp4 -c copy sparse.mkv
   ```

   `testsrc` draws a running counter, so the first frame on screen names where the clip starts. The beep lands on
   each whole second, where the counter turns over.
2. Upload both. In the video viewer, trim each from 1.8 s to 3.5 s. Convert `sparse.mkv` to MP4.
3. Open each clip in every player and record the counter on its first frame. A clip that hides its lead-in opens
   at 1.8 s. One that does not opens at 0, the keyframe. Check that the saved message names the start
   `actualStartMs` gives.
4. Scrub across a whole second and listen. A beep that is audibly off its counter turnover is far beyond the
   21 ms bound and is a bug. The bound itself is below what an ear can judge, and the automated test holds it.
5. Check the duration each player shows against the expected length: 1.7 s for a trim, and the source's 6 s for
   the remux.

The `.ts` row cannot be reached from the app: a TS source cannot be trimmed (it is a 422), and a trim keeps the
source's container, so nothing writes a TS clip today. The automated test covers it through `Trim` directly.

### Why a TS clip can probe longer than its MP4 twin (#5058)

The TS probe matches `ffprobe` and is honest about the packets in the file; two container differences explain why a
`.ts` output can probe longer than the same cut or file in `.mp4`:

- **B-frame reordering on trim (+1 to +2 video frames past the MP4 cut, up to +3 past the requested end):** without
  re-encoding (#2378), sprocket cuts by decode time (`stts`). In a B-frame pyramid, the last kept samples include
  backward-reference P-frames whose presentation timestamp (`PTS`) lands after the decode end (needed to decode the
  preceding B-frames). An MP4's `mvhd`/`mdhd` duration sums decode durations (`stts`), while TS has no movie header and
  measures to the end of the highest `PTS` — matching `ffprobe` and sprocket's own `TestTrimIntoTS`. Non-B-frame
  sources probe within one frame.
- **Audio priming on whole-file remux (+1 AAC frame, ~21 ms):** an MP4 AAC track's `elst` skips its 1024-sample priming
  frame. When remuxed whole into TS, that priming frame is stamped one AAC frame before the first video frame, and the
  TS probe measures from the earliest `PTS` across streams to the end of the last video frame.
