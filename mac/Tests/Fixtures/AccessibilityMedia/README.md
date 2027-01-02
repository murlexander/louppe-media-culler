# Media accessibility fixture

`captioned-described.mov` is generated test data: eight seconds of blue H.264
video, two silent AAC tracks, English SDH text, and French subtitle text.
Subtitles use `tx3g`, not ffmpeg's default legacy QuickTime `text` sample entry.
The latter exposed selectable tracks but produced no decoded caption cues on
macOS 27.2. A standalone legible-output check requires the actual `[Silence]` text.
The second audio track has Apple's described-video characteristic; the English
subtitle track has its spoken-dialog and music/sound accessibility tags.
The silent described-audio stub tests metadata and selection, not narration.
There is no recorded speech, third-party media, or personal metadata.

Tests read the committed file; ffmpeg is needed only to regenerate it:

```sh
python3 Tests/Fixtures/AccessibilityMedia/generate.py
```

Verify decoding without creating an inactive AppKit application (which can
defer caption presentation until it owns the foreground):

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc \
  -parse-as-library Tests/Fixtures/AccessibilityMedia/verify.swift \
  -o /private/tmp/louppe-verify-caption
/private/tmp/louppe-verify-caption Tests/Fixtures/AccessibilityMedia/captioned-described.mov
```

The generator adds documented QuickTime `tagc` atoms because ffmpeg's disposition
flags alone do not produce AVFoundation's Apple accessibility characteristics.
It requires `mdat` before `moov` so appending track metadata cannot alter media
chunk offsets. It is intentionally limited to this generated five-track file.

The media speed test, the screenshots of Info and `verify-louppe` open this file. No
test checks that captions or described audio are chosen, so try them by hand in Gallery
and Grid after changing playback: the automatic choice, a choice in the subtitle menu,
and the next item. macOS may add transcript choices of its own.

References: [Apple media characteristics](https://developer.apple.com/documentation/avfoundation/avmediacharacteristic),
[QuickTime media characteristic tags](https://developer.apple.com/documentation/quicktime-file-format/user_data_atoms),
[AVFoundation media selection](https://developer.apple.com/documentation/avfoundation/selecting-subtitles-and-alternative-audio-tracks).
