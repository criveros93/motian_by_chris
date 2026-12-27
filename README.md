<p align="center">
  <img src="resources/logos/Motian-logo.png" width="128" alt="Motian logo">
</p>

<h1 align="center">Motian by Chris</h1>

<p align="center">A native macOS video editor built to get cinematic results in one click.</p>

Motian joins clips, applies color and effects, creates slow motion, and builds movies automatically. The preview and the export share the same rendering engine, so what you see is what you get. Your original files are never modified.

It is written in Swift with SwiftUI, AVFoundation, and Metal, with no external dependencies.

## Features

**Editing**
- Join, split, trim, reorder, and duplicate clips on the timeline.
- 12 transitions, including dissolve, zoom, whip pan, flash, and burn. Pick one and the viewer plays that cut right away.
- Text with 8 styles and animations.
- Layers: put photos, logos, 80 stickers, or another video on top, then drag and resize them in the picture.
- Music with waveforms, fades, and automatic lowering when someone speaks.
- 16 built-in sound effects, plus voice recording over your video.
- Cut to the music: Motian finds the beats, bars, and big moments of a song, then cuts your video on them or moves your existing cuts to match.
- Undo and redo, autosave, and recovery of your work.

**Effects and color**
- 50 one-click effects, including Teal & Orange, Film Noir, Super 8, VHS, Glitch, Dolly Zoom, and Echo Trails.
- Exposure, temperature, brightness, contrast, saturation, and curves.
- `.cube` LUTs, including those made for Apple Log.
- Scopes: waveform, RGB parade, vectorscope, and histogram.

**Motion and cutout**
- Ready-made moves, plus keyframes for position, scale, rotation, and opacity.
- Stabilization, and subject tracking when you change the video's shape.
- Background removal for people, pets, and objects, with no green screen. Or keep the background and limit effects to the subject.
- Text and layers that follow a person, pet, or object you click.
- Green or blue screen removal, masks, and color, blurred, or video backgrounds.

**Speed**
- From 10% to 400%, with smooth slow motion using generated in-between frames.
- Speed ramps, reverse, and freeze frames.

**Audio**
- Voice isolation, auto leveling, voice clarity, bass, and treble.

**Smart tools**
- **Auto Movie:** picks the best moments, cuts them to the beat of the music, and applies a style.
- **Styles:** 8 styles that dress the whole project.
- **Captions:** 8 animated styles that highlight each word as it's spoken. They can also try to pick up a song's lyrics.
- Auto enhance and silence removal.

Captions, analysis, background removal, and voice isolation run on your Mac. Recording your voice asks for microphone access the first time; recordings are saved in `~/Library/Application Support/Motian/Recordings`. macOS may download a language model the first time you create captions in that language.

## Requirements

- macOS 26 or later.
- Xcode 26.2 or later (includes Swift 6.2).

The project is developed and tested on an Apple silicon Mac (M5).

## Installation

```sh
git clone https://github.com/criveros93/motian_by_chris.git
cd motian_by_chris
./scripts/build-app.sh
open build/Motian.app
```

The script builds the app and places it at `build/Motian.app`. To keep it handy, drag it to your Applications folder.

> Open the app with `open` or by double-clicking it. Typing just `build/Motian.app` in the terminal gives "permission denied", because a macOS app is a folder.

## Getting started

1. Click **Import…** and choose your videos and photos.
2. Drag them to the timeline, or use **Auto Movie** to let Motian make the first cut.
3. Select a clip and adjust its look in the panel on the right.
4. Click **Export…**. Next to it, you can choose HEVC (smaller file) or ProRes 422 (best quality), and the size: original, 4K, 1080p, or 720p.

### Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Play or pause | Space |
| Previous / next frame | ← / → |
| Import videos or photos | ⌘I |
| Split at playhead | ⌘B |
| Duplicate / delete | ⌘D / ⌫ |
| Add text / music | ⌘T / ⇧⌘M |
| Add layer | ⇧⌘L |
| Record voice | ⇧⌘R |
| Auto Movie | ⌥⌘A |
| Freeze frame | ⌥⌘F |
| Reverse | ⌥⌘R |
| Add or remove keyframe | ⌥⌘K |
| Show or hide scopes | ⌥⌘S |
| Save / export | ⌘S / ⌘E |

## Supported formats

| Footage | Supported |
| --- | --- |
| SDR (H.264, HEVC, ProRes) | Yes |
| ProRes 422 with Apple Log | Yes |
| HLG HDR | Yes |
| Photos (JPEG, PNG, HEIC, and more) | Yes |
| PQ HDR | Not yet |
| ProRes RAW | Not yet |

Exports are always SDR Rec. 709.

## Development

```sh
swift build    # build
swift test     # run the tests
```

To try the app without touching your saved work, point it to a different autosave file:

```sh
mkdir -p /tmp/motian-test
MOTIAN_AUTOSAVE=/tmp/motian-test/auto.json build/Motian.app/Contents/MacOS/Motian
```

| Folder | Contents |
| --- | --- |
| `Sources/MotianCore` | Project model, Metal rendering, audio, and analysis |
| `Sources/MotianApp` | SwiftUI interface |
| `Sources/MotianCLI` | Engine checks from the terminal |
| `Tests` | Engine and editor tests |
| `scripts` | Build the app and its icon |
| `resources` | Logos and icon |

`MotianCLI` creates image sheets for checking the engine. Its command names and the code comments are in Spanish. For example, this renders every effect on one video:

```sh
swift run -c release MotianCLI efectos effects.jpg video.mov
```

## Roadmap

- ProRes RAW and PQ HDR.
