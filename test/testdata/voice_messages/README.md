# Voice message clips

Sounds in the containers a voice message can arrive in, for `test/utils/voice_message_joiner_test.dart` (#5839). Each is a
generated tone.

| File                | What it is                                     | Made with                                                          |
| ------------------- | ---------------------------------------------- | ------------------------------------------------------------------ |
| `plain.m4a`         | 48 kHz mono AAC in ordinary MP4                | `ffmpeg -c:a aac`                                                  |
| `apple.m4a`         | the same, from Apple's encoder                 | `afconvert -f m4af -d aac@48000`                                   |
| `fragmented.m4a`    | 48 kHz mono AAC in fragmented MP4              | `ffmpeg -movflags frag_keyframe+empty_moov+default_base_moof`      |
| `plain_44100.m4a`   | 44.1 kHz mono AAC, which can't join the others | `ffmpeg -c:a aac`                                                  |
| `firefox.wav`       | 16 kHz mono WAV, as Firefox records            | `ffmpeg`                                                           |
