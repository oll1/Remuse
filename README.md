# Remuse

Turns Blu-ray and 4K UHD remuxes (MKV, e.g. from MakeMKV) into MP4 files for QuickTime and Apple TV. The video is copied without quality loss.

- **Video:** H.264 and HEVC are copied untouched, including HDR10. HEVC is tagged `hvc1`, which Apple players need. Files with VC-1, used by some older Blu-rays, are skipped with a warning, because Apple devices can't play it. The app keeps the Dolby Vision of discs by converting it to profile 8.1 for Apple devices. It shows whether the second picture layer of the disc has extra detail (FEL), which gets lost, or not (MEL). Without "Keep Dolby Vision", it is saved as HDR10. Profile 5, used by streaming services, has no HDR10 picture and is skipped.
- **Audio:** converted to ALAC (lossless, default) or E-AC-3. The English track is picked automatically, otherwise the default track. The app can include more tracks, such as German. 7.1 is mixed down to 5.1. The app can add the original TrueHD or Atmos track unchanged after it, or use only that one (Format: Dolby Atmos). With only that one, Apple devices play no sound. The size of each choice is shown next to it. Apple's players ignore that track, others can play it.
- **Subtitles:** English tracks are included. Image subtitles (PGS) are converted to text with the text recognition built into macOS, so small typos are possible.
- **Tags:** movie or series, season and episode, plus chapters and the HD/4K flag. Also description, date, genre and network, when the MP4 was created, and the versions of Remuse and ffmpeg that made it.

Step-by-step instructions, troubleshooting and design decisions are in the [runbook](RUNBOOK.md).

## Requirements

- macOS 14 or later, Apple silicon or Intel
- ffmpeg: `brew install ffmpeg`. The app tells you when it is missing
- Xcode command line tools, only for building the app yourself: `xcode-select --install`
- MakeMKV in the Applications folder, only for ripping discs

## Install

Download `Remuse.dmg` from the [latest release](https://github.com/oll1/Remuse/releases/latest) and drag Remuse to Applications. Or build it yourself:

```sh
./App/build.sh
open App/build/Remuse.app
```

## Use

Drop in MKV files or a folder (subfolders are included), check the title and tracks, and press Start.

- **File names** fill in the fields, for example `Movie (2022) - 2160p.mkv` or `Show (2015) - S01E02 - Episode Title.mkv`.
- **Rip Blu-rays and DVDs** with [MakeMKV](https://www.makemkv.com): switch to the Rip view and insert a disc. Its titles are read, and the movie or episodes are preselected. The lengths from TMDB help to check the episode numbers. Choose the title, press Rip, and series are converted to MP4 right afterwards. Movies stay MKV.
- **Info:** the third view shows what is inside a file: video, HDR, Dolby Vision, audio, subtitles, details and chapters. Drop two files, such as an MKV and its MP4, to compare them. Differences are marked, and a score from 0 to 100 helps to decide which one to keep. It also shows signs of re-encoding, and whether the file plays on Apple devices. "Measure Dolby Vision Layers" reads the whole file and shows how big the second layer is.
  - "Compare Every Frame" checks whether picture and sound of two files are bit-identical.
  - "Picture" shows the same frame of both files, side by side or split, with zoom. The view can be saved as a PNG with the names of both files above it.
  - "Worth a look" lists what is missing or odd, such as subtitles, chapters or a wrong default track. Remuse can fix some of it.
  - The whole report can be copied as text.
  - Drop a folder, such as a series on a network drive, to get a list of all videos with score, HDR type, sound and problems. It also shows missing episodes, and which copy is better when a film or episode is there twice. From there you can rename MP4s to fit their details, add everything without an MP4 to the queue, and check files for damage.
- **Wrong episode numbers:** when the length of a file fits another episode on TMDB clearly better, the queue and the list of a folder say so.
- **Progress on the Dock icon:** an orange bar for ripping, a blue one for converting.
- **Audio:** the best English track is chosen: lossless first, then the most channels. A rip only contains this one, unless you choose more languages.
- **Touch Bar:** shows the queue, the progress and a Start/Stop button while the app is in front.
- **Choosing a series** for one episode also uses it for all other episodes of that series in the queue.
- **Title suggestions, episode titles, descriptions, dates, genres, networks and posters (optional)** come from TMDB and need a free [API key](https://www.themoviedb.org/settings/api), entered in the app's settings. Titles from file names, names of discs and titles you type are then sent to TMDB.
- **Seasons:** set up the first episode, then use "Continue Series" to number all files below it.
- **Subtitle editor (optional):** "Check Subtitles" reads the subtitles twice and shows each picture next to its text. Lines that were read differently are marked. Corrections are saved and used for the MP4. Corrected names are suggested again in the other episodes of the series.
- **Save in the same folder as the original** puts each MP4 next to its source file, also on network drives.
- **Season folders:** episodes are sorted into `Show (2015)/Season 01/`. Can be turned off.
- **Remove originals:** optional, off by default. Only when the MP4 is bit-identical.
- **Already converted files** are recognized by the name of their MP4 and left out, so a whole folder can be added again.
- **Full check of copies:** optional. Reads MP4s back from a NAS or USB disk after the queue is finished and compares all of them.
- **New versions:** the app tells you when there is a newer release on GitHub.
- **Quality check:** every MP4 is compared with the original. "Bit-identical" means the video and the audio are exactly the same.
- **Update finished MP4s:** adds missing details (description, date, genre and more), corrects wrong audio names and broken chapters, shortens the title of episodes to the episode title, and makes the names of the tracks visible in more players. Add the MP4s or a folder and press Start. Video, audio and subtitles are not changed, so it only takes a moment.
- Files on other drives, such as a NAS or USB disk: the app measures the speed first. Below 500 MB/s, the original is copied to the Mac if its subtitles have to be read, and the MP4 is created and checked on the Mac, then copied. Faster drives are used directly.

Checks for the conversion code: `cd App && swift run CoreCheck`. Before a release, also run them on the optimized code, which can behave differently: `swift run -c release -Xswiftc -enable-testing CoreCheck`

This product uses the TMDB API but is not endorsed or certified by TMDB.

## Known limitations

- Atmos height information is lost, unless the original track is kept.

## License

[MIT](LICENSE). The app includes [dovi_tool](https://github.com/quietvoid/dovi_tool), also under the MIT license.
