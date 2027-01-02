# Remuse

Remuse is a Mac app that turns Blu-rays, 4K discs and MKV remuxes into MP4 files for Apple TV, iPhone and QuickTime. The video is copied without quality loss.

**Insert a disc of a series, check the list and press Rip.** Remuse recognizes the series and season, works out which episodes are on the disc, and gets their titles and descriptions from TMDB. You get named, tagged and sorted MP4s without typing a single file name.

- **[Rip](#rip-a-disc)** Blu-rays and DVDs, with the episodes recognized and named for you
- **[Convert](#convert-files)** MKV files, one at a time or whole folders
- **[Info](#look-into-files):** see what is inside a file, compare two versions, or check a whole library

## Download

Get `Remuse.dmg` from the [latest release](https://github.com/oll1/Remuse/releases/latest) and drag Remuse to Applications. Later, Remuse tells you about new versions and downloads them with one click. It also shows at the start which of the programs below are missing and how to install them. You need:

- macOS 14 or later, Apple silicon or Intel
- ffmpeg: `brew install ffmpeg`
- Optional, to add details and checksums to MKVs: `brew install mkvtoolnix`
- [MakeMKV](https://www.makemkv.com) in the Applications folder, only for ripping discs
- a free [TMDB API key](https://www.themoviedb.org/settings/api), entered in the app's settings. It is optional, but episode recognition, titles and descriptions depend on it

## Rip a disc

MakeMKV alone gives you files such as `title_t03.mkv`. You then have to find out which episode each one is, look up its title, rename it, sort it into a folder, convert it and add the details. Remuse does this for you:

<p align="center">
  <img src="docs/rip-view.png" width="700" alt="The Rip view with disc 2 of a series: three titles are recognized as episodes 4 to 6 and named, a combined title and an extra are left out. Below are the options for the output">
  <br>
  <em>Disc 2 of a series (example data). Episodes 4 to 6 are recognized by their lengths. The "play all" title and the extra stay off.</em>
</p>

1. **Reads the disc** as soon as it is inserted and the Rip view is open.
2. **Recognizes the series or movie** and the season from the name of the disc, and finds it on TMDB.
3. **Selects the right titles:** all episodes, or the movie. Extras, duplicates and "play all" titles stay off.
4. **Recognizes the episodes.** Discs don't say which episode is which, so Remuse compares the length of each title with the episodes on TMDB. If disc 2 starts with episode 4, it says "The lengths fit episodes 4–6 better", and one click on **Use** corrects all numbers.
5. **Names the files** with the titles from TMDB and sorts them into folders:

   ```
   Show (2015)/Season 01/Show (2015) - S01E04 - Episode Title.mkv
   ```

6. **Converts finished episodes to MP4** while the next one is still being ripped, and adds the title, description, date, genre and network. The poster is optional.

You see all names and numbers before anything is ripped, and can change them. The next disc of the same series continues with the next episode.

Good to know:

- Recognition needs episodes of different lengths. If they are too similar, or TMDB doesn't have the lengths, Remuse says so, and you check the order yourself.
- If several series or movies have the same name, you choose the right one from a list.
- A rip contains the best English audio track. Other languages on the disc can be added with a switch.
- Movies stay MKV unless you turn on "Convert to MP4 after ripping".

## Convert files

Drop in MKV files or a folder, check the title and tracks, and press Start.

<p align="center">
  <img src="docs/convert-view.png" width="800" alt="The Convert view with three episodes: one is finished and bit-identical, one is being converted, one is waiting">
  <br>
  <em>Three episodes in the queue (example data). The first one is finished and checked. Its details come from TMDB.</em>
</p>

### What happens to the file

- **Video** is copied untouched (H.264 and HEVC), including HDR10. Dolby Vision from discs is converted to profile 8.1, which Apple devices support.
- **Audio** is converted to ALAC (lossless, up to 5.1) or E-AC-3. The best English track is chosen, and more languages can be added. The original TrueHD or Atmos track can be kept as well.
- **Subtitles** in English are included. The picture subtitles of Blu-rays become text, using the text recognition built into macOS.
- **Details** are added: titles, description, date, genre, network, chapters and the HD/4K flag, and optionally the poster.
- **MKVs get the same details** and checksums right after ripping. Older MKVs can get them from a finished MP4 in the Info view, with the cover. Picture and sound are not changed. When such an MKV is converted later, its details are used.
- **Every MP4 is compared with the original.** "Bit-identical" means that video and audio are exactly the same. See [Find damage years later](#find-damage-years-later).

### What saves you work

- **Missing details can be added later.** "Reload Details…" in the Info view compares an MP4 or MKV with TMDB and lists what is missing or different. You choose what is written. The ID on TMDB is stored in the file, so it is found at once the next time.
- **Names are read from the files,** such as `Movie (2022) - 2160p.mkv` or `Show (2015) - S01E02 - Episode Title.mkv`. TMDB adds what is missing. Versions such as "Director's Cut" are kept apart from the usual film.
- **Whole seasons:** choose the series for one episode, and the others use it too. "Continue Series" numbers files without useful names.
- **Wrong episode numbers are noticed:** if the length of a file fits another episode better, Remuse says so and can correct it.
- **Folders can be added again:** files that already have an MP4 are left out.
- **Finished MP4s can be updated** with missing details, posters, chapters, checksums and better track names, without converting them again.
- **Subtitle editor:** shows each picture next to its text and marks doubtful lines. Corrections are remembered for the series.
- **Network drives:** Remuse measures the speed and works on the Mac when that is faster. Copies can be checked completely.
- **Originals can be removed automatically,** only when the MP4 is bit-identical. Off by default.

Progress is shown on the Dock icon and the Touch Bar.

## Look into files

<p align="center">
  <img src="docs/info-view.png" width="800" alt="The Info view comparing two files of the same film, with a verdict, quality scores and marked differences">
  <br>
  <em>The same film from a disc and from the web (example data). The score says which one to keep, and why.</em>
</p>

<p align="center">
  <img src="docs/info-details.png" width="800" alt="The Info view of one MP4: general information with a unique ID that is marked as valid, and the details of the episode with a link to reload them and its ID on TMDB">
  <br>
  <em>One file (example data). "Reload Details…" gets what is missing from TMDB, and the ID opens the page there.</em>
</p>

**One file:** video, HDR type, Dolby Vision layers, audio, subtitles and chapters, a quality score from 0 to 100, signs of re-encoding, and whether it plays on Apple devices. "Worth a look" lists what is missing or odd, and Remuse can repair some of it.

**Two files:** differences are marked, so you can decide which one to keep. "Compare Every Frame" in the "…" menu checks whether picture and sound are bit-identical.

**One file, before and after:** if an update left the old information in an MP4, "Compare with Earlier Version" shows what changed. You can also remove the old information.

### Compare the picture

<p align="center">
  <img src="docs/picture-view.png" width="800" alt="The Picture view: one frame from two files, split by a line through a face. The left half is sharp, the right half is blurred by compression">
  <br>
  <em>One frame, two files, enlarged twice: sharp on the left of the line, strongly compressed on the right (example data).<br>Picture: <a href="https://durian.blender.org">Sintel</a>, © Blender Foundation, <a href="https://creativecommons.org/licenses/by/3.0/">CC BY 3.0</a></em>
</p>

Numbers only say so much, so look for yourself. "Picture" shows the same moment of both files:

- **Split** puts both on top of each other. Drag the line across the picture to see what changes. **Side by Side** shows them next to each other.
- **Zoom** up to 8× and drag the picture to any detail.
- **Step** through the video frame by frame. If one file has a different intro, **Find Scene** lines up both by itself, up to an hour apart.
- **Save** the comparison as a PNG in full size, with the file names and times.

### Check a whole library

Drop in a folder to get all videos in one list, with score, sound and problems. Remuse finds missing episodes and copies, and can:

- search and filter, for example for 1080p movies with a score below 60, and work only on those
- sort files into series and seasons, or show everything as covers
- mark episodes that don't fit their season, such as one in 720p among 1080p
- show what you have: how much is 4K or Dolby Vision, and the space each series needs. Click a bar to see its files
- list films and seasons with a low score, as a shopping list for better versions
- get missing details from TMDB for a whole season, with one list to confirm
- rename MP4s to fit their details, with a preview and undo
- add everything without an MP4 to the queue
- copy titles, descriptions and covers from the MP4s to their MKVs, and add checksums
- check files for damage, and [help repair them](#repair-what-is-damaged)

You can also start from Finder: right-click videos or a folder and choose "Show Info in Remuse" or "Convert with Remuse".

<p align="center">
  <img src="docs/covers.png" width="800" alt="A library as covers: eight films and series with small labels such as 4K, DV and Atmos. An orange label shows how many files are worth a look">
  <br>
  <em>All films and series at a glance. Orange labels show where something is missing or worth a look (example data).</em>
</p>

<p align="center">
  <img src="docs/series.png" width="800" alt="One series with its two seasons and their episodes. In Season 01, episode 3 is marked because it is 720p and most of the season is 1080p, and episode 7 is missing">
  <br>
  <em>Series and seasons with their score and size. Episodes that don't fit the rest of their season are marked (example data).</em>
</p>

<p align="center">
  <img src="docs/overview.png" width="640" alt="The Overview window: 25 files with 376 GB, bars for resolution, HDR and sound, the space each series needs in total and per hour, and a list of the lowest scores">
  <br>
  <em>The overview shows what you have, what needs the most space, and where a better version would help most (example data).</em>
</p>

<p align="center">
  <img src="docs/reload-details.png" width="640" alt="The Reload Details window: five episodes with their missing details ticked. Another title and another genre are shown next to the old ones and not ticked. One episode has a warning that its number may be wrong">
  <br>
  <em>Missing details for a whole season. What is different is only replaced when you tick it, and episodes that may have the wrong number are marked (example data).</em>
</p>

<p align="center">
  <img src="docs/copy-details.png" width="640" alt="The window Copy Details to MKVs: a list of five episodes shows which details each MKV gets from its MP4. The last one is not selected, because the lengths of both files are different">
  <br>
  <em>Your MKVs can have the same titles, descriptions and covers as the MP4s. You see what will change first, and pairs that may not belong together are left out (example data).</em>
</p>

## Find damage years later

Drives age, and copies go wrong without a warning. A film can have broken spots for years before anyone notices. Remuse therefore gives the video and every audio track its own checksum, a kind of fingerprint, and stores it inside the file.

<p align="center">
  <img src="docs/checksums.png" width="800" alt="The Info view of an MP4 after a damage check: the video and the audio track each have a checksum with a green mark and the note Not changed since the conversion">
  <br>
  <em>After "Check for Damage" (example data): the video and the audio track are still the same as on the day of the conversion.</em>
</p>

- **One checksum per track:** you see whether the video or a certain audio track is damaged. Even a single wrong bit is found.
- **Details can change:** a new title, poster or file name doesn't affect the checksums. Tracks that another program moved are still recognized.
- **They travel with the file,** so it can be checked on any Mac, even after moving it to another drive.
- **Fast:** checksums use XXH3 with 128 bits. The speed of the drive is usually the limit, not the Mac.
- **Unique ID:** made from all checksums with SHA-256. Two MP4s with the same ID have the same picture and sound, whatever they are called. Each MP4 also stores the ID of its MKV as "Source Unique ID", so you always know where it came from.

New MP4s get their checksums while converting, and older ones with an update or with "Calculate Unique ID" in the Info view. MKVs without checksums get them when they are converted, which changes only their tags and can be turned off. The Info view adds them to a single MKV or a whole folder, and new rips can get them right away. This needs MKVToolNix. Subtitles are not covered.

### Repair what is damaged

<p align="center">
  <img src="docs/repair.png" width="640" alt="The window Repair a Damaged File: a backup with the same picture and sound was found in a backup folder, and so was the MKV that the MP4 was made from">
  <br>
  <em>Both ways to repair an episode, found by their IDs (example data).</em>
</p>

When a check finds damage, "Repair…" looks for an undamaged source:

- **Restore a backup:** recognized by its unique ID, even under another name.
- **Convert the MKV again:** with the same details, tracks and cover as before.

The damaged file is only replaced once the new one was checked. For this you need the MKV or a backup, so keep one of what matters to you.

## Limits

- Apple devices can't play Atmos from TrueHD. The converted track has no height information, and 7.1 becomes 5.1. If you keep the original track as well, other players can use it.
- The extra picture detail of Dolby Vision discs with a full second layer (FEL) is lost. Remuse shows which discs have it.
- VC-1 video, used by some older Blu-rays, and Dolby Vision profile 5 from streaming services are not converted.
- Text recognition for subtitles is English only, and small typos are possible.

## Privacy

With a TMDB key, titles from file names, names of discs and titles you type are sent to TMDB. Remuse also asks GitHub for new versions, which can be turned off, and downloads one only when you click the button. Your videos stay on your Mac and your drives.

## Build it yourself

You need the Xcode command line tools: `xcode-select --install`

```sh
./App/build.sh
open App/build/Remuse.app
```

Checks for the conversion code: `cd App && swift run CoreCheck`. Before a release, also run them on the optimized code, which can behave differently: `swift run -c release -Xswiftc -enable-testing CoreCheck`

The [runbook](RUNBOOK.md) has step-by-step instructions, troubleshooting and the reasons behind the design.

## License

[MIT](LICENSE). The app includes [dovi_tool](https://github.com/quietvoid/dovi_tool), also under the MIT license, and [xxHash](https://github.com/Cyan4973/xxHash) under the BSD 2-Clause license.

This product uses the TMDB API but is not endorsed or certified by TMDB.
