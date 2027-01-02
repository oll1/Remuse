# Runbook

How to use, check and repair Remuse, and why it works the way it does. The [README](README.md) has a short overview of the features.

- **Use:** [Rip a disc](#rip-a-disc) · [Convert a series](#convert-a-series) · [Versions of a film](#different-versions-of-a-film) · [Wrong episode number](#a-file-seems-to-have-the-wrong-episode-number) · [Update existing MP4s](#update-existing-mp4s) · [Look into a file or compare two](#look-into-a-file-or-compare-two) · [Check a folder or library](#check-a-folder-or-a-whole-library) · [Finder and Shortcuts](#use-remuse-from-finder-and-shortcuts)
- **Maintain:** [Update or rebuild the app](#update-or-rebuild-the-app) · [Set up on a new Mac](#set-up-on-a-new-mac) · [Troubleshooting](#troubleshooting)
- **Background:** [Decisions](#decisions) · [Open points](#open-points) · [Ideas for later](#ideas-for-later)

## What goes where

| Source | What to do |
|---|---|
| Series (mostly 5.1) | Convert to MP4 with ALAC audio |
| Movies with 7.1 Atmos | Keep the MKV, or turn on "Also keep the original Atmos track". Without it, converting loses the Atmos data and mixes 7.1 down to 5.1 |

## Rip a disc

For a series, this usually comes down to: insert the disc, check the list, press Rip. Remuse fills in the rest, if a TMDB key is saved in the settings.

**What Remuse does by itself**

| Step | Where it comes from |
|---|---|
| Series or movie, its name and the season | The name of the disc. The year comes from TMDB |
| Which titles are episodes | Their lengths. Extras, duplicates and "play all" titles stay off. Of several copies, the one with the best English sound, then the most languages, is on |
| Order of the episodes | The disc's playlists. MakeMKV's own order is often backwards |
| Which episodes they are | The lengths are compared with all episodes of the season on TMDB |
| Episode titles and file names | TMDB, for example `Show (2015) - S01E04 - Episode Title.mkv` in `Show (2015)/Season 01/` |
| Description, date, genre, network and the optional poster | TMDB, added to the MP4 when converting |

**Steps**

1. Quit MakeMKV if it is open. Open Remuse, switch to the Rip view (the disc icon at the top, or ⌘2) and insert the disc. Reading usually takes about half a minute, with 4K discs a minute or more.
2. Check the type and the series or movie. If TMDB has several with this name, choose the right one with the magnifying glass.
3. For series, check the season. It is 1 when the name of the disc doesn't contain it.
4. Look at the message above the titles (see below) and press **Use** if it suggests other episode numbers. A number can also be changed next to its title.
5. Choose the folder and whether to convert. Series and movies remember this separately: at first, series are converted and movies stay MKV.
6. Press Rip. Finished episodes are converted while the next one is ripped.

**What the message about the lengths means**

| Message | What to do |
|---|---|
| The lengths fit these episodes | Nothing, the numbers are very likely right |
| The lengths fit episodes 4–6 better | Press **Use**. Typical for disc 2 and later, when the first disc wasn't ripped just before |
| The lengths fit this order better | Press **Use**. The disc has the episodes in another order |
| Some episodes are too similar in length | Check the numbers yourself, for example with the list on the disc's case |
| The lengths do not fit these episodes | Usually the wrong season or series, or a double episode. A title in orange is the one that doesn't fit |
| TMDB does not have the lengths | Check the numbers yourself |

The suggestion is not always right. If in doubt, play the start of the first ripped episode before you go on.

**The next disc of the same series** continues after the last ripped episode, as long as Remuse stays open. When the name of the disc has another season, it starts there with episode 1. Otherwise, change the season yourself.

**Good to know**

- A rip contains the best English audio track. Turn on other languages under Audio, such as "Also rip German", to add their best track. They then also end up in the MP4, and the choice is kept for the next discs. Commentary in another format and the simple versions of a lossless track are left out. Without English audio, the choice made in MakeMKV's settings applies.
- Video and subtitles are chosen as set in MakeMKV.
- Titles under 2 minutes are not shown. Only one drive is used at a time.
- The length of each ripped file is checked. If it is incomplete, it is marked and not converted.
- MKVs are never overwritten, and only deleted after converting if that is turned on in the settings. A Blu-ray episode takes about 13 GB, plus the MP4.

## Convert a series

1. If the files are on a network drive, connect it in Finder first.
2. Open `App/build/Remuse.app` and drop in the files or the season folder.
3. Set up the first episode. Names like `Show (2015) - S01E02 - Episode Title.mkv` fill in the fields. For raw MakeMKV files, use "Continue Series" to number the episodes below.
4. Check the audio track, the subtitles and the output folder. For a second language, turn on "Also include" for its track; "Use for All Files" chooses the same languages in the rest of the queue. "Save in the same folder as the original" and "Sort into series and season folders" apply to all files.
5. New series or unusual disc: turn on "Only convert the first 60 seconds (test)" and play the result on the device you watch on.
6. Press Start.
7. Look for "Video and audio are bit-identical to the original". The check doesn't cover subtitles, so play a few places with subtitles on before deleting any MKV.

**Remove originals automatically:** turn on "Remove the original after converting" in the settings. It is off by default and also applies to ripped MKVs that are converted. An original is only removed when video and audio are bit-identical and the MP4 is in its folder, so not after a test, with "Keep Dolby Vision", or after a 7.1 mixdown or E-AC-3 without the original track. It goes to the Trash, which has to be emptied to free the space. Most network drives have no Trash, so there it is deleted at once and can't be restored. Other audio and subtitle tracks are lost with it.

**Check copies completely:** turn on "Check all of each copy on other drives" in the settings. It is off by default. When all files are converted, Remuse reads each MP4 back from the NAS or USB disk and compares all of it. At 110 MB/s, that takes about 1.5 minutes for 10 GB, so it suits a long queue overnight. Stop pauses it and Start continues it. Checks that are still waiting are dropped when you quit or clear the queue. With "Remove the original after converting", the original is only removed after this check.

**Disk space:** the output folder needs about the size of the source file. For files on a slow drive (NAS, USB hard disk), the Mac needs up to twice that size plus 5 GB free, because the original and the MP4 are kept there while converting. With less space, the app works directly on the other drive, which is slower.

## Different versions of a film

A Director's Cut and the usual version are two films, not copies. Remuse stores the version behind the year, in the file name and in the title: `Blade Runner (1982) - Director's Cut.mp4`.

- **Recognized by itself:** Director's Cut, Extended, Theatrical, Unrated, Uncut, Ultimate, Special Edition, IMAX, International and Final Cut, each with "Cut", "Edition" or "Version". Also Plex's `{edition-…}` with any name. Boxes such as "Collector's Edition" don't count, because the film is the same.
- **Typed by hand:** in the field **Version** in the Convert view, also for finished MP4s, or next to the title in the Rip view. Any name works, such as "Black and Chrome".
- **Two versions on one disc:** select both titles in the Rip view and enter a different version next to each.
- **In a library:** only files of the same version count as copies. When copies have different lengths, their note says that they may be different versions. Check that before deleting one.
- **Films called "Final Cut":** in front of the year, "Final Cut" only counts as a version with a "The", as in `Blade Runner The Final Cut (1982)`, because there are films such as "Urban Legends: Final Cut". Behind the year it always counts.
- TMDB has one entry for all versions, so their description and date are the same.

## A file seems to have the wrong episode number

The queue says "The length fits episode 2 better" when TMDB has a clearly better match. It is only a hint: press Play and watch the start. "Use 2" sets the number and gets the title, description and date of that episode. A finished MP4 is then updated with Start, and "Rename" gives it the matching name.

## Update existing MP4s

Adds missing details and repairs two faults of MP4s made before December 25, 2026: the ALAC track is still called "DTS-HD MA 5.1", and with subtitles, the chapters are missing or at the wrong time.

1. Drop the MP4s into the app, or a whole series or library folder. Subfolders are included. MKVs in the folder are added too, to be converted. If their MP4 already exists, they show "Already converted" and are left out, unless "Replace existing files" is on.
2. "Only update this file" is on for MP4s. "Changes" lists what will be done. Files that are complete show "Nothing to update" and are left alone.
3. To correct a detail, edit it in its field. Emptying a field removes it from the file.
4. Press Start. This changes the files directly. Try one file and play it before updating a whole library.

- "Add checksums" is on at first and applies to all files. They later show whether picture or sound was damaged on the drive. For this, each file is read completely once: about 1.5 minutes for 10 GB at 110 MB/s. Without it, an update only takes a moment. Files that already have them are not read. They show that nothing changed since the day they were added, not that the MP4 was still like the original on that day.
- Existing details are kept unless you edit them. One exception: if only the year in the file name differs, the file name wins. Missing ones come from TMDB.
- Movies without a year are not looked up, because a private video could have the same name. They still get a title and type, so don't drop folders with private videos.
- Chapters are restored from the second chapter list in the MP4, so the MKV isn't needed.
- Subtitles that come far too early after a gap of more than 35 minutes can't be repaired this way: convert the MKV again.
- The first update can add a second index to the file: about 1 MB for an episode, and 25 MB for a 4K episode with Dolby TrueHD. Later updates use the space of old ones, so the file stays about the same size.

## Look into a file or compare two

1. Switch to the Info view (the "i" at the top, or ⌘3) and drop in one or two files. Or press "Compare" on a converted file, or right-click any file in the queue and choose "Show Info".
   Under Details, the tag `iTunMOVI`, which some programs write for Apple's apps, is shown as a list with studio, directors, cast and so on. `iTunEXTC` is shown as "Rating", such as "TV-MA (US TV)".
2. Differences have an orange background and a ≠ sign. The filter button at the top hides everything else.
3. For Dolby Vision, "Measure Layers" next to the heading "Dolby Vision" shows the size of the second layer, the Dolby data and the picture. The whole file is read: less than a minute for 20 GB from the internal disk, longer from a network drive. "Measure Dolby Vision Layers" in the "…" menu at the top right does this for both files.
4. "Compare Every Frame" in the "…" menu at the top right reads both files completely and says for the picture and each audio track whether it is bit-identical, an exact 5.1 mix, or has no identical track. Files that were compressed again are always different. A 4K episode of 53 minutes takes a few minutes. Dolby Vision is not compared.
5. "Picture" at the top shows one frame of each file. If a scene starts earlier or later in the right file, press **Find Scene**: Remuse finds the same frame there and moves the right picture to it. It looks up to an hour away, which takes a few seconds when the scene is near, and minutes when it is far away or on a network drive. It needs some movement in the picture. The buttons next to "Right file" move it by hand. The detail of the FEL layer is not visible, because ffmpeg can't show it. "Save Picture…" saves the view as a PNG, with the split and the zoom, in the full size of the video and with the names of the files above and the time of each side below it. HDR is converted to normal colors, so bright parts look different from the video.
6. "Reload Details…" next to the heading "Details" (also in the "…" menu) looks up the file on TMDB and shows what is missing or different, for MP4s and MKVs. This also adds the HD/4K flag or the cover to an MP4 that doesn't have them. Missing details are ticked, different ones only replace what is in the file when you tick them. If TMDB has nothing clear, search for the title there. Nothing is written until you press **Write Details**, and only the tags change. MKVs have no HD/4K flag, because it follows from the resolution.
7. Points with a wrench under "Worth a look" can be repaired: "Fix in the Queue" opens the MP4 there, and Start updates it without converting again.
8. "Compare with Earlier Version" next to the heading "General" (also in the "…" menu) shows what an MP4 said before an update, next to what it says now. It only appears when an update has left the old information in the file. This can be an older state than the last one, and the next update may overwrite it. Picture and sound are stored only once, so only the information is compared. It takes a few seconds, and the file isn't changed. "Remove Earlier Version…" in the "…" menu erases the old information, for example a wrong title that shouldn't stay in the file. This can't be undone, and the file doesn't get smaller.

- An MKV and its MP4 always differ in some points, such as the container and the names of the tracks. "Size of the picture" should be the same. It is only a size: use "Compare Every Frame" for certainty.
- The score has 60 points for the picture (resolution 20, HDR 12, not re-encoded 10, bits per pixel 18), 30 for the best English sound (format 15, channels 10, Atmos or DTS:X 5) and 10 for extras (full subtitles 6, chapters 4). Up to 3 points apart counts as equal. It rates what is in the file, not how good it looks, so watch a scene before deleting anything.
- "Re-encoded" looks for the marks of x264 and x265 and the tags of ffmpeg and HandBrake. "No sign of it" is no proof, because marks can be removed. Some discs are made with x264 themselves, which is only noticed in files from MakeMKV.
- "Plays on Apple devices" is about Apple's own player. Apps such as Infuse play more. The rules were tested with `App/player-test.sh` on an Intel Mac with macOS 26 and an M4 Pro with macOS 27. Only AV1 and 10-bit H.264 differed: they play on the M4, but not on the Intel Mac. iPhone and Apple TV were not tested. It is not part of the score.
- FEL or MEL and the black bars come from five samples of one second, not from the whole video.

## Check a folder or a whole library

1. Switch to the Info view and drop in a folder, or press "Check a Folder…". All subfolders are read, three files at a time. Nothing is changed.
2. Click a column to sort. "Worth a Look", "Copies" and "Missing" at the top show only those files.
3. Select a file for all of its points and the buttons. A double-click opens the full report, and the list button at the top leads back. "Compare Copies" opens both files side by side.
4. "Fix in the Queue" opens an MP4 in the queue. After the update, press "Check Again": only new and changed files are read.

- Series, season and episode come from the tags of MP4s, otherwise from the file names. A wrong tag puts a file in the wrong place, even when its name is right.
- With a TMDB key, all episodes that were already broadcast count. Without one, or when the series is not clearly found, only gaps up to the highest number are missing.
- An MKV and its MP4 also count as copies.

**Search and filters.** The search field looks at names, titles, formats and notes. With several words, all of them have to fit, and accents and capital letters don't matter. "Filter" next to it shows only some resolutions, HDR formats, sounds, file types, movies or episodes, or low scores. Choices of one kind are added up (4K or 1080p), different kinds all have to fit. Each active filter can be removed with its x.

**Three ways to show the list** (buttons on the right): a plain list, series and seasons, or covers.

- **Series and seasons:** fold them open with the arrow or a double-click. Each line shows the average score, the total size and how many episodes are there. A right-click on a series or season works on all of its files. All movies are in one group.
- **Covers:** they come from the files, otherwise from TMDB, and are kept only until the list is closed. Movies without a year in their name are not looked up. Labels show the usual quality. The orange number counts missing episodes and files worth a look. Click a movie for its report, or a series for its episodes. Remove its filter to go back to the covers.

**Differences within a season.** Episodes with a smaller picture, no HDR, weaker sound or a missing language are marked when at least two thirds of the season are better. Seasons need three files for this. "Differs from Its Season" in the filter menu shows only these.

**Overview** (the chart button at the top) shows how many files are 4K, HDR or Dolby Vision and which sound they have, how much space each series needs in total and per hour, and the ten lowest scores. Click one of these to open it, or a bar or a series to see its files in the list. Tests and files that can't be read are not counted.

**What Could Be Better** (in the "…" menu and in the overview) lists films and seasons with a low score, the weakest first, and why. Of several copies, the best one counts. Choose the score at the top right. "Copy List" copies it as text, to take along when looking for discs. Remuse can't know whether a better version was ever released.

The rest of the "…" menu works on the selected files if there are at least two, otherwise on the files that the search and filters show, and without these on the whole list. The first line in the menu says which:

- **Rename Files to Fit Their Details** shows all old and new names first. Only MP4s are renamed, because their details are inside. Files with the same name next to them, such as subtitles, are renamed too. No file is ever replaced, and "Undo the Last Renaming" works until the list is closed. Files stay in their folder, also when the season changed.
- **Reload Details of … Files** compares the files with TMDB and shows one list of what is missing or different. This adds, for example, the TMDB ID and the HD/4K flag to a whole season of older files. Missing details are ticked. Different ones, such as another title, only replace what is in the file when you tick them. Files that may have the wrong episode number, or contain several episodes, are marked and not ticked. Movies without a year are not looked up. Nothing is written until you press **Write to … Files**, and picture and sound are not changed. It can also be found with a right-click on the files. MKVs are only included when MKVToolNix is installed.
- **Copy Details to … MKVs** shows a list of all MKVs whose MP4 has other or more details, or that have no checksums yet, and what will be added. Pairs with different lengths, or an MP4 that was made from another MKV, are marked and not selected. Covers are only listed when the MKV has none. Two switches below the list are on at first. One stores in the MP4s which MKV they belong to. The other adds checksums to MKVs that have none, and shows how much has to be read for that. Turn it off if you only want the details, which take seconds. Needs MKVToolNix.
- **Add … without an MP4 to the Queue** adds MKVs that have no MP4 in this list. Of several copies, only the best one is added. If your MP4s are in another folder, choose both folders together. Nothing starts by itself.
- **Quick Check for Damage** reads 16 MB from 64 places of each file. It finds files that were cut off or damaged in larger areas, but not a single wrong bit.
- **Full Check for Damage** reads everything and finds every change. A network drive with 110 MB/s needs about 2.5 hours per TB. It can be stopped at any time: files that were completely checked in the last 14 days are left out the next time. Right-click files to check only these.

MP4s converted or updated since December 27, 2026 contain checksums of their picture and sound. For any other MP4, click "Calculate Unique ID" in the Info view: it reads the file once and stores the ID and the checksums. This only shows damage from then on. The full check always compares them, so it also finds damage from before the first check, and still works after a file was edited. In the Info view, "Check for Damage" does the same for a single file, and each checksum is shown next to its track. After the check, the result is shown next to the checksum: "Not changed since the conversion" (or since the day the checksum was added), or "Damaged, or changed by another program". The Unique ID is calculated again from the picture and sound as well, and shows "Valid" when it is still the same. If another program added or removed an audio track, the ID is no longer valid, although the remaining tracks can be fine. Damage is also shown at the top. Two MP4s with the same checksum have exactly the same picture or sound. Subtitles, chapters and details are not part of these checksums.

**Checksums in MKVs.** An MKV without checksums gets them when it is converted, and the MP4 then remembers the ID made from them. The MKV is read once more for this. To leave your MKVs as they are, turn off "Add checksums to the MKV" under Output in the Convert view. It is skipped for tests with the first 60 seconds, for repairs, and when the MKV is removed after converting. If the MKV is write-protected or was changed in the meantime, the MP4 is still finished, and Remuse says why the checksums are missing.

MKVs that were converted before get them with "Copy Details to … MKVs" (see above). For a single one, open it in the Info view and click **#** (Add Checksums) at the top right. The shield next to it is "Check for Damage" and turns green when nothing has changed. New rips always get them. All of this needs MKVToolNix (`brew install mkvtoolnix`). Only the tags of the MKV are changed.

**Where an MP4 comes from.** Every new MP4 stores the "Unique ID" of its MKV as "Source Unique ID". An MKV with checksums has the ID made from them, any other the one it got from the program that made it, which MediaInfo shows as well. If you add checksums to an MKV later, its Unique ID changes, but Remuse still recognizes its older MP4s. The Info view says whether two open files belong together. "Copy Details to … MKVs" adds the ID to older MP4s, and replaces the one from before the MKV had checksums.

**Details in MKVs.** Title, series, season, episode, description, date, genre, network and cover can also be stored in the MKV. This needs MKVToolNix too.

- **Ripping:** every MKV gets details and checksums right after its title is ripped. There is no switch for this. The details come from TMDB. The poster is only added when "Add the poster" is on in the Convert view. Without TMDB, only the names chosen for the disc are stored.
- **MKVs you already have:** open the MKV and its MP4 next to each other in the Info view and click **Copy Details to MKV** at the top right. The MKV gets the title, details and cover exactly as they are in the MP4, with your corrections. If the lengths of the two files are too different, Remuse asks first.
- **Converting:** details in the MKV are used, TMDB only fills in what is missing. The cover in the MKV is used when "Add the poster" is on. If the file name has another episode number than the details, the name counts and the details are looked up again.

For all other files, the first check only remembers them. From then on, a file with other content but the same size and date is reported as damaged. Then repair it as described below. What the check remembers is only on this Mac, in `~/Library/Application Support/Remuse/Checksums.json`. If your NAS uses Btrfs or ZFS, its own "scrub" does the same without the network.

## Use Remuse from Finder and Shortcuts

**Finder:** right-click one or more videos or a folder and choose **Convert with Remuse** or **Show Info in Remuse**, usually under Services. Converting only adds the files to the queue, so check them there and press Start. One or two files open in the Info view, more of them or a folder as a list. The entries, "Open With" and the links below always open the Remuse in Applications, never a copy from `App/build`. If they are missing, install the latest release, open it once, then look in System Settings > Keyboard > Keyboard Shortcuts > Services > Files and Folders. A keyboard shortcut can be set there as well.

**Shortcuts:** there are no Remuse actions, but links that the action "Open URLs" can open:

| Link | What happens |
|---|---|
| `remuse://convert?file=/Volumes/Movies/Film.mkv` | Adds the file to the queue |
| `remuse://info?file=/Volumes/Movies/Film.mkv` | Opens it in the Info view |

Repeat `&file=…` for more files. Folders work too. Spaces and special characters in the path have to be encoded, which the action "URL Encode" does. A link never starts a conversion or changes a file.

## Repair a damaged file

When a check finds damage, press **Repair…** next to the file in the list, or at the top of the Info view. Remuse looks for both ways next to the file and in the open list:

- **Restore a backup:** a file with the same unique ID, even under another name. If it is on another drive, choose the file or a folder to search. The backup is copied next to the damaged file, read back completely, and only then put in its place. Subtitles, details and cover are those of the backup. Works for MP4s and MKVs that have checksums.
- **Convert the MKV again:** the MKV is found by the "Source Unique ID", otherwise by film or episode and length. It is added to the queue with the details, tracks, format and cover of the damaged MP4. Check them and press Start. Before converting, the MKV is compared with its own checksums. If it has none, the new picture must match the checksum in the damaged MP4. Dolby Vision can't be compared this way, because a newer `dovi_tool` may write it differently.

If anything doesn't fit, the damaged file stays where it is. Otherwise it goes to the Trash as "Name (damaged)". Most network drives have no Trash, so there it is deleted. The MKV is always kept, whatever the settings say.

## Update or rebuild the app

Quit the app and let running conversions finish first; the build replaces the app.

```sh
git pull
(cd App && swift run CoreCheck)   # must end with "All checks passed"
./App/build.sh
open App/build/Remuse.app
```

After a change, commit and push to `main`.

The app in `App/build` is for trying things out. It has no entries in Finder's right-click menu and doesn't open `remuse://` links, so it never takes them from the Remuse in Applications. Only the app in the installer has them. Copying `App/build/Remuse.app` to Applications therefore removes them.

**Version.** Each build is numbered year.month.commit, for example 2026.12.54f89d4. It is shown under Remuse > About Remuse. A "+" at the end means that the build contains changes that are not committed, so commit before building the version you want to use.

**Signed app for all Macs.** On the Mac with the Developer ID certificate, `build.sh` signs the app and builds it for Apple silicon and Intel. It needs the profile as `~/Apple-Dev/Remuse*.provisionprofile`, or set `REMUSE_PROFILE`. Use the installer (below) for the other Macs instead of building there: an app built without the certificate can't read the shared TMDB key. Certificate, private key and profile don't belong in the repository.

**Installer for the other Macs.** `./App/make-installer.sh` builds the app and puts it into `App/build/Remuse.dmg`. The app in `App/build` is not updated by this. Open it on the other Mac, drag Remuse to Applications, and install ffmpeg there with `brew install ffmpeg`. Apple has to check the disk image, otherwise macOS blocks it. That needs a login, saved once with `xcrun notarytool store-credentials remuse --team-id <team ID>` and an app-specific password from account.apple.com. For an update, quit Remuse and replace the app in the same way.

**New versions.** Remuse asks GitHub for the latest release when it starts, and once a day while it stays open. A line at the bottom of the window tells about a newer one. The arrow downloads the disk image, compares it with the checksum from GitHub and opens it in Finder. Then quit Remuse, drag the new version to Applications and choose Replace. Nothing is downloaded without a click. **Remuse > Check for Updates…** asks right away and always says something. The automatic check can be turned off below it or in the settings. The disk image is kept in `~/Library/Caches` and deleted when Remuse starts the next time.

**Releases.** `make-installer.sh` also uploads the installer to the [releases on GitHub](https://github.com/oll1/Remuse/releases). All changes must be committed and pushed first, otherwise it only builds the disk image and says why it wasn't published. It needs the GitHub command line tool, logged in with `gh auth login`. `build.sh` alone publishes nothing.

**Included dovi_tool.** `make-installer.sh` asks GitHub for the latest version and says when it is newer than the included one. It still makes the release. To update it:

1. In `App/build.sh`, change `dovi_version` and `dovi_checksum`. The checksum (SHA-256) is next to `dovi_tool-…-universal-macOS.zip` on the [releases page](https://github.com/quietvoid/dovi_tool/releases).
2. Run `./App/build.sh`. It stops if the download doesn't match the checksum.
3. Run `CoreCheck` and convert a Dolby Vision file. A new version may write the data differently.
4. Commit, push and make the release.

## Set up on a new Mac

1. Install the [requirements](README.md#download).
2. Clone the repository and build the app as above, or install the signed app from the [latest release](https://github.com/oll1/Remuse/releases/latest).
3. Set the output folder again. With the signed app and iCloud Keychain, the TMDB key is already there; otherwise enter it again.

## Troubleshooting

| Problem | What to do |
|---|---|
| Video doesn't play, only sound | Run `ffprobe -v error -select_streams v -show_entries stream=codec_name,codec_tag_string file.mp4`. HEVC must show `hvc1`. If it shows `hev1`, the file was made by another program or an old version: convert it again |
| "Apple devices can't play VC-1 video, so this file is not converted" | Keep the MKV and play it with VLC, for example. MP4s made from such files before December 26, 2026 only play sound on Apple devices |
| "This Dolby Vision profile 5 video has no normal HDR picture" | Keep the original. Without the Dolby data, its colors turn green and purple. Blu-rays use profile 7 and are not affected |
| The build says that the plugin `SwiftUIMacros` was not found | Build with `App/build.sh`, not `swift build`. The command line tools 27.2 lack this plugin, so `build.sh` uses an older SDK if one is installed. Otherwise update the tools or install Xcode |
| The window looks old, with square corners and a gray sidebar | macOS chooses the design by the SDK noted in the app. Run `vtool -show-build Remuse.app/Contents/MacOS/RemuxApp`: `sdk` must be 26 or newer. `build.sh` corrects a wrong entry and warns if only an older SDK is installed |
| "Text recognition failed" with `nilError`, `unknownError` or `e5rtError` | Fixed on December 25, 2026: update the app and try again. macOS 27.3 broke its own cache when several workers used the text recognition for the first time at once. A single one now prepares it, which also repairs a broken cache. The first file can take up to half a minute longer |
| "The folder … does not exist" | The network drive isn't connected |
| "Not enough space on …" | Free up space on the drive named in the message |
| "Already converted" | An MP4 with this name is already in the output folder, so the file is left out. Its content is not checked. To convert it again, turn on "Replace existing files" in the app's settings. The Rip view says "… already exists" |
| "The copy is damaged" | The MP4 on the other drive is not the one that was written: it is damaged or was changed since. The original is kept. Delete the MP4, convert again, and check the drive and the network if it happens again |
| "The copy could not be checked" | The drive was probably disconnected. The original is kept, and the MP4 may still be fine: play it, or delete it and convert again |
| "The MP4 is … long instead of …" | The source is probably damaged. Create the MKV again |
| Wrong language | Choose the audio track by hand. The disc may label it wrongly |
| "… differs from the original. Keep the original file." | Convert the file again. Versions before December 26, 2026, 14:00 also said this about the audio when the sound starts slightly later than the picture, although nothing was missing. If it happens again, keep the MKV and don't use the MP4 |
| Typos in the subtitles | Use "Check Subtitles", correct the marked lines and convert again |
| A wrong correction keeps being suggested | In the subtitle editor, open "Remembered" and click the word to forget it |
| No description | It is only filled in when the title and year clearly match on TMDB. Choose a suggestion from the search next to the title, or type the description |
| Chapters are missing or all at the same time | The MP4 was made with subtitles before December 25, 2026. See [Update existing MP4s](#update-existing-mp4s) |
| MediaInfo doesn't show the HD/4K flag | It only shows `HDVideo` for the value 1 (720p) and hides 2 (1080p) and 3 (4K). Check with `ffprobe -v error -show_entries format_tags=hd_video file.mp4` |
| TMDB doesn't find a series | Search and choose it for one episode. All other episodes of that series in the queue use it too, except those with a name typed by hand |
| No title suggestions | Check the TMDB key in the settings. They show whether no key is saved on this Mac or macOS denied access to it, which can happen after a rebuild: press Try Again and choose Always Allow. Conversion works without a key |
| Mac's disk is full after a crash | See below |

**Where the app keeps its data** (`~/Library/Application Support/Remuse/`)

- `Subtitles/`: checked subtitles of each file. Deleted when they haven't changed for 90 days. After the text recognition was improved, readings without corrections are no longer used. Readings with corrections are kept; use More > Read Again to get the better text, which removes the corrections.
- `corrections.json`: remembered corrections of each series. Kept until you forget them.

The TMDB key is in iCloud Keychain under `Remuse` and shared between your Macs. In an app that is only signed for one Mac, it is in the login keychain there.

**Leftovers after a crash or power cut.** Normally temporary files are removed automatically. If not, quit the app and list them:

```sh
find "$TMPDIR" -maxdepth 1 -name "Remuse-*" -exec du -sh {} +
find /path/to/output -maxdepth 1 -name ".*.partial" -exec du -sh {} +                       # unfinished MP4s from the app
```

Check what is listed before deleting it.

**Programs**

- The settings show the version and location of ffmpeg and MakeMKV. They are checked at the start and whenever the app comes to the front.
- When ffmpeg, MakeMKV or MKVToolNix is missing or doesn't start, a message at the start shows how to install it, with the command to copy. A switch in the message turns this off. Remuse > **Install Missing Programs…** shows it again at any time. It also has the command for the optional `dovi_tool` from Homebrew, until that is installed. Nothing is reported as missing without it, because Remuse includes one. While ffmpeg is missing, a notice also stays at the bottom of the window.
- *"ffmpeg does not start":* usually after a Homebrew update. Run `brew reinstall ffmpeg`.

**Discs**

- *"MakeMKV could not read the disc":* the text below comes from MakeMKV. If it mentions the key or an old version, open MakeMKV and enter the current key or update it.
- *The disc isn't noticed:* check whether it appears in Finder, and whether "Read discs automatically in the Rip view" is on in the settings.
- *The series isn't recognized:* the name on the disc may be shortened or not unique. Type the name or use the magnifying glass. The episodes are then looked up again.
- *No episode titles or no message about the lengths:* check the TMDB key in the settings, then the series and the season.
- *An "(unfinished rip)" folder is left:* the Mac was switched off during a rip. Ripping the same title again removes it, or delete it.
- *Two English tracks in a rip:* they have the same format and number of channels, so MakeMKV can't separate them. The converter picks the one that isn't marked as commentary.

## Decisions

### Audio

| Decision | Why |
|---|---|
| Lossless comes first, so ALAC is the default | It is bit-exact for sources up to 5.1 and plays on Apple devices |
| E-AC-3 at 768 kbit/s stays as the smaller option | For when size matters more. It is lossy |
| The best English track, otherwise the default track | Lossless first, then more channels, then Atmos. Commentary is avoided. Japanese is only used when there is no English track |
| Rips contain the best English track, other languages only if chosen | Saves space |
| 7.1 is mixed down to 5.1 | ffmpeg's ALAC can't store standard 7.1. It silently turned it into 6.1 with an empty back channel |
| No FLAC for now (December 2026) | It would only help with 7.1. The series are mostly 5.1, and the 7.1 movies stay in MKV |
| No AAC or Opus | Both are lossy |
| More audio tracks are optional, and English stays the default | Players show a language menu. Extra tracks in AC-3 or E-AC-3 are copied: in a test, ALAC made AC-3 more than 7 times bigger without being better. All tracks are part of the bit comparison |
| The audio track is named after the new format, such as "ALAC 5.1" | The old name ("DTS-HD MA 5.1") is wrong after converting |
| Atmos is only kept as the untouched TrueHD track: after the converted one, or instead of it (Format). ALAC stays the default | ffmpeg can't create Atmos, and Apple's players can't play TrueHD. The converted track stays the first one. Tested on the Mac: Apple's player uses it and skips the TrueHD track. With only the TrueHD track, there is no sound on Apple devices. Which TVs and players accept TrueHD in an MP4 has to be tried out. Only for the main track |

**When to look at audio again**

- *7.1 series or movies should become MP4:* add FLAC. A 5-second 24-bit 7.1 test was bit-identical, and macOS decoded all 8 channels in the right order. Still to test: the QuickTime app, iPhone and Apple TV.
- *Sources with AC-3, E-AC-3 or AAC audio:* not needed for now (December 2026). Otherwise add "Keep original", which copies the track. ALAC only makes these files bigger. Copying should also keep E-AC-3 Atmos, but that is untested.

### Video, subtitles and files

| Decision | Why |
|---|---|
| Video is always copied | No quality loss, and HDR10 is kept |
| HEVC is tagged `hvc1` | Apple's player doesn't play `hev1`. H.264 is not affected |
| Files with VC-1 are skipped, not compressed again | macOS, iPhone and Apple TV have no VC-1 decoder, so a copy can't play. Converting to H.264 worked in a test, but took about 3 hours for a 2-hour film on the Intel MacBook (estimated from 17 frames per second) and isn't lossless |
| Without "Keep Dolby Vision", Dolby Vision is saved as its normal picture, usually HDR10. Profile 5 is always skipped | On a disc (profile 7), Dolby Vision lies on top of a full HDR10 picture. Apple devices don't support profile 7. ffmpeg writes no Dolby Vision mark into the MP4, so players use the HDR10 picture. Profile 5 has no such picture |
| Sizes of the audio formats are shown before converting | The size of ALAC depends on the sound, so 30 pieces of 2 seconds are encoded when a file is shown. With a 64-minute episode the estimate was 0.5 % off after 1.4 seconds. ALAC 5.1 (1.7 GB) was bigger than the original Atmos 7.1 track (1.5 GB) |
| "Keep Dolby Vision" turns profile 7 into 8.1, on by default | Uses the bundled `dovi_tool` (MIT license, about 6 MB). ffmpeg writes the MP4 without the second picture layer, then the Dolby data of each frame is replaced in place. Converting the raw video as a whole lost the frame order and the Dolby Vision mark. The HDR10 picture stays bit-identical. The second layer is lost, so the original is never removed automatically |
| A new `dovi_tool` is never included automatically, `make-installer.sh` only tells about it | It may write Dolby Vision data differently, so it has to be tried first |
| A newer `dovi_tool` from Homebrew is used instead of the included one | Fixes arrive without a new Remuse. When the newer one fails or answers in an unknown way, the included one does the work, and the newer one is left out until it changes or Remuse is started again. Settings > Programs shows which one is used |
| FEL or MEL is read from one second in five places | Takes less than a second. If any place has FEL, the whole disc counts as FEL. Without the second layer, an MP4 can be as small as the MKV although it has an extra ALAC track: in one episode the FEL layer took 1,330 MB and ALAC 1,332 MB |
| Files with frames that lack Dolby data are refused | Apple's decoder stops there. Happens in cut videos, not on complete discs |
| Image subtitles become text | MP4 can't store Blu-ray image subtitles (PGS). macOS does the recognition on the Mac |
| Subtitles made by the text recognition say so, such as "Remuse 2026.12, text recognition" | They can contain reading errors, unlike the text of a release. The program is in the field `©swr` of the track, which ffmpeg calls "encoder", and every track has its date anyway. The Info view shows both under "Created at" and "Created by". Text that was already in the MKV is not marked, because only its format changes. Older MP4s can't be marked later, because nothing in them says where the text came from |
| All English subtitles are included | With English audio, the signs track comes first |
| Files on another drive are worked on locally when it is slower than 500 MB/s | The app reads up to 150 MB from three places of the original, which takes about 1 to 2 seconds. Measured on the Intel MacBook with a 5 GB file: reading subtitles 1,600 MB/s, converting 170 MB/s, comparing 560 MB/s. Slow drives hold these steps up; around 500 MB/s, working locally or in place takes about the same time. If the MP4 goes to another drive than the original, its speed is not known and the MP4 is created locally first |
| An original on a slow drive is only copied to the Mac when its subtitles have to be read | Reading subtitles needs the whole file, and converting reads it again, so one copy saves a second read. Without subtitles, or with subtitles already checked in the editor, it is read only once anyway. The copy is deleted after converting |
| Every MP4 is compared with the original | Checksums of the video data and the decoded audio. The original is hashed while converting, so it is only read once. For a slow drive, the MP4 is compared on the Mac before it is copied, because reading it back takes long. After copying, the size and 16 parts of 8 MB are checked, for originals copied to the Mac too. Damage between these parts is only noticed with the full check |
| The full check of copies is optional and runs after the queue | It reads everything again over the network. The checksum is made while copying, which takes no extra time. The Mac's memory is emptied of the file first, otherwise macOS would compare its own memory instead of the drive. A NAS may still answer from its own memory |
| Files whose MP4 exists are left out, not reported as errors | Whole folders can be added again to convert only what is new. Their originals are never removed, because the MP4 was not compared |
| A differing MP4 never replaces an existing one | The old file may be the good one |
| Episodes go into `Show (2015)/Season 01/` | Existing folders such as `Season 1` are used, and nothing is nested twice |
| Remembered corrections are suggestions, per series | Words in the dictionary are not remembered, because such a correction only fits in one place |
| Time units are set by hand (`-movie_timescale`, `-time_base:s`) | With subtitles, ffmpeg's own choice is so fine that chapters after about 6 minutes and subtitles after a 35-minute gap got wrong times |
| The final file name only appears once the file is complete | A cancelled run leaves no broken MP4 and doesn't damage an existing one |

### Discs

| Decision | Why |
|---|---|
| MakeMKV gets its own profile for every rip | It can't be told a track number, so the app leaves out the other formats. MakeMKV's own settings are not changed |
| MakeMKV reads the title list with a buffer of 128 MB | Measured with a 4K disc: 149 to 239 seconds with 1 MB, 63 with 128 MB, 62 with 1024 MB. For ripping, MakeMKV chooses the buffer itself: 1024 MB was not faster, because the drive is the limit (17.5 MB/s) |
| Titles are sorted by playlist number, or by the number of the video file when there are episodes without a playlist | MakeMKV listed the episodes of some series backwards, so they got the wrong numbers. DVDs have no such numbers and keep MakeMKV's order |
| Of copies with the same video, the one with the best English sound, then the most languages and subtitles, is preselected | Some discs have every episode twice as a playlist, once with English sound only |
| MakeMKV is stopped after 3 minutes without a sign of life | It once hung for an hour while listing the drives |
| Nothing is ripped without pressing Rip | Opening the Rip view only reads the titles |

### Episodes and details from TMDB

| Decision | Why |
|---|---|
| Episode numbers from the lengths are only suggested | TMDB has whole minutes entered by volunteers, and a wrong number would end up in the file name. Titles that all fit to the minute decide. Otherwise the app compares the differences between episodes, so entries that are all off by the same amount still work. It says so when episodes are too similar |
| A file with the number of another episode is only marked, also when it is a finished MP4 | A wrong number in a file name is rarer than on a disc, so the check is stricter: the length has to be more than 3 minutes off, and another episode has to fit within 1.5. With three or more files, it takes into account that TMDB can be off by the same amount for the whole season. Nothing is shown when more than three episodes would fit |
| TMDB is always asked for the whole season, also for a single episode | It is one request either way, and the lengths of the other episodes show whether the number is right. The answer is kept until the queue is cleared or the app quits, not on disk, because titles and descriptions are often added later |
| Title suggestions from TMDB, not IMDb | TMDB offers a free API key |
| The ID on TMDB is stored in the file, as `TMDB_ID` in MP4s and Matroska's own `TMDB` in MKVs, such as `tv/1399` or `movie/8` | The next search by name is skipped, and a series chosen by hand stays chosen. It is written when converting, updating, ripping or reloading details, never only by opening a file. It is dropped when another title is typed or the year in the file name was corrected |
| HD/4K flag. Date, genre and network from TMDB | Useful for sorting and browsing. Only the first genre is used, so files are grouped cleanly |
| The title of an episode is only the episode title. Without one, it is `Show - S01E02` | Apple's TV app shows the series and number above it, so they were there twice. The file name keeps everything |
| The version of a film is a part of the title, without a tag of its own | MP4 has no standard tag for it, and every player shows the title. The form `Film (Year) - Version` is also common for several versions in Plex and Jellyfin |
| Posters from TMDB are optional and off at first | They were tried and not wanted at first. Episodes get the poster of the series. A picture that is already in an MP4 is never replaced. When the poster can't be loaded, the file is converted without it |
| No cast, director or age rating | Apple stores them in a special format that needs an extra tool |

### Updating finished MP4s

| Decision | Why |
|---|---|
| Track names are written to three fields | ffmpeg only fills `name`, which many players ignore, so both English tracks were called "eng". Apple's players use `titl`, players based on ffmpeg use `©nam`. ffmpeg first writes a long comment as a placeholder, so the index has room for the names and stays at the start of the file |
| Audio names in existing MP4s are changed in place | Rewriting a 5 GB file on a network drive for one name is slow and riskier. If the new name doesn't fit, the wrong one is removed |
| Details and chapters of finished MP4s are changed by adding a new index at the end | Nothing has to be rewritten, and the file works at any moment. The index is then no longer at the start, which only matters for simple web streaming |
| The space of old indexes is used again after an update | Otherwise each update of a 4K episode with TrueHD would add about 23 MB. The new index is first added at the end and checked, then copied into the place of an old one, read back and switched on. Only then is the end cut off, so an interruption at any step leaves a working file. Only the space of old indexes is used, never other free room, and picture and sound are not moved |

### Info view and library

| Decision | Why |
|---|---|
| The Info view matches tracks by language and content, not by their number | The MP4 can have them in another order. Full subtitles are never put next to signs. A missing track counts as one difference |
| Playing on Apple devices gives no points | Otherwise a worse file could win only because it plays everywhere |
| Bits per pixel count up to 0.2 in HEVC | More hardly helps, and the MP4 should not lose points for the missing second layer. H.264 needs about 1.7 times as much |
| macOS converts the colors of frames, not ffmpeg | ffmpeg from Homebrew has no filter that shows HDR correctly |
| The layers are only measured on request | The size of the second layer is stored nowhere, so all of the file has to be read |
| Missing episodes are only listed for seasons that are in the folder, and for seasons between them | Someone may only want to keep some of the seasons. Specials (season 0) and episodes that were not broadcast yet are never missing |
| Copies are files with the same series and episode, or the same film and year | Up to 3 points apart they count as equal, like in the comparison. The app never deletes a copy |
| An episode only "differs" when two thirds of its season are better | Seasons are often half and half, for example when a part was bought later. Better episodes are not marked, and neither are MP4s next to MKVs or worse copies. English subtitles and sound are already checked for each file, so they are not named twice |
| Actions follow the search and filters | What is hidden should not be changed by accident. The menu names the files, and every list still shows them before anything is written |
| Covers are not stored on the Mac | Three at a time are loaded, only for what is on the screen, and in a small size. A cache would need its own rules for changed covers |
| "What Could Be Better" has no prices and no release dates | TMDB doesn't know which films were released on 4K disc, and there is no free and reliable source for it |
| The damage check has a quick and a full version | No checksum can say anything about bytes that were not read. Samples are enough for files that were cut off, only reading everything finds single wrong bits |
| Checksums of picture and sound are stored in the MP4 (tag `REMUSE_HASH`) | They stay right when details or the name change, and are known on every Mac. Only written when the comparison with the original found no difference, or later by an update, then with the date. The data is hashed as it is stored, not decoded. Remuse finds the tracks itself, so one read is enough for the checksums of the file and of its tracks. Check by hand: `ffmpeg -v error -ignore_editlist 1 -i file.mp4 -map 0:v:0 -c copy -f data - \| xxhsum -H2` for the video, with `-map 0:a:0` for the first audio track |
| Format and size of each track are stored with its checksum: `v3 xxh3-128 converted video=hvc1/<bytes>/<checksum> audio=alac/<bytes>/<checksum>,…` | Another program may move, remove or add audio tracks. Tracks are matched by checksum first, then by format and size, which stay the same when data is damaged, and only then by their place. Moved or removed tracks are therefore not reported as damage. Format and size are stored as text, not as a hash of them: a hash would be longer and tell nothing more. They are not unique either, because two AC-3 tracks often have the same size. Versions 1 and 2 (without format and size) are still read and are completed by an update, without reading picture and sound |
| A unique ID is stored too (tag `REMUSE_ID`) | SHA-256 of the checksums, as one short value for picture and sound. MP4s with the same ID have the same content, whatever their name, details, date and order of audio tracks are. Only the checksums themselves are hashed, with the audio sorted. Check by hand: `printf 'xxh3-128 video=<checksum> audio=<checksum>,<checksum>' \| shasum -a 256`. When the ID doesn't fit, the tag is damaged. Then a checksum that doesn't match says nothing about the track, and an update leaves both as they are, so that the damage is not hidden |
| MKVs get the same tags, also while converting | At first only a button and an option for rips did this, because the MKVs are the originals. Now a switch that is on at first adds them when converting, so that every MP4 has the ID of its MKV's checksums and a damaged MKV is noticed later. It reads the MKV once more, or its copy on this Mac if there is one. This happens after the MP4 was compared with the MKV and before it goes to its folder. A problem with it never stops a conversion. `mkvpropedit` changes only the tags in place, all others are kept, and the file is compared before and after. Remuse reads the tracks itself, in one pass: 22 GB took 14 seconds on the internal disk. Copied tracks have the same checksum in the MKV and the MP4, but the IDs differ when a track was converted, for example Dolby Vision 7 to 8.1 or TrueHD to ALAC. That is why the MP4 stores the ID of its original separately (tag `REMUSE_SOURCE_ID`) |
| MP4s store the ID of their MKV even when it has no checksums | Every MKV has a random ID from the program that made it (`SegmentUID`), which `mkvpropedit` keeps. It takes a few milliseconds to read, also on a NAS. It has 32 characters, the ID of the checksums 64, so one tag is enough for both. Making the MKV again with another program gives it a new ID |
| A repair never trusts its source | A copy of a damaged picture would pass the comparison with the original. So a backup is checked after copying with the checksums in the damaged file, and an MKV with its own or with those of the MP4 |
| Scenes are found by sound first, then by picture | Sound is quick to read, and works with other sizes, colors and mostly other languages. The movement in small gray pictures of 8 seconds then decides about the exact frame. Tried with a 4K HDR episode and a cropped 640 × 256 SDR version of it that started 23 minutes earlier: the right frame in 7 seconds from the internal disk, or in a minute the other way around. Versions with another speed (25 instead of 24 frames per second) are not supported |
| Details in MKVs use the standard names of Matroska | Series: `TITLE` at level 70 (collection). Season: `PART_NUMBER` at level 60. Episode: `PART_NUMBER`, `DATE_RELEASED`, `GENRE` and `SUMMARY` at level 50. The title is the one of the file, the cover is the attachment `cover.jpg` or `cover.png`. There is no common name for the network, so it is `NETWORK` at level 70. Type, episode ID, HD/4K flag and short description are not stored, because they follow from the rest. Which players show them was not tested |
| Adding details replaces the title, details and cover of an MKV, nothing else | All other tags, the checksums and other attachments stay. Tracks, length, tags and cover are read back afterwards. Rips always get details and checksums, because a new MKV has nothing to lose. They had switches until January 2027. MKVs that already exist only change with the button |
| "Reload Details" never replaces or removes anything unasked | The file can contain corrections. Different values are listed next to those of TMDB, but not ticked |
| Finder entries and links instead of real Shortcuts actions | Actions need a tool that only comes with the full Xcode, and Remuse is built with the command line tools. The links do the same with one more step |
| "Earlier Version" only shows the old information and can't bring it back | An update writes the new information at the end of the MP4 and only marks the old one as unused, so it can still be read. It isn't a backup: later updates reuse the space |
| "Remove Earlier Version" erases, but doesn't shrink the file | The old information is usually in front of the picture and sound, so the whole file would have to be rewritten to save about 0.1%. The next update uses the space if it fits |
| Details in an MKV count more than TMDB | They can contain corrections. Episodes are still looked up, because their length shows whether the number is right |
| They use XXH3 with 128 bits, like all checks of whole files | Measured on the Intel Mac with an MP4 of 34 GB on the internal disk: checksums of the file and its tracks in one read took 31 seconds, SHA-256 of the file alone 130, MD5 of the tracks 93, and reading without any checksum 18. On a NAS with 110 MB/s the network is the limit, so there the gain is that everything is read only once. It finds accidental damage as reliably as MD5 or SHA-256. Nothing protects against forgery here, because the checksum in the file could be changed too. ffmpeg does not know XXH3, so the comparison with the original still uses MD5. Checksums from older versions (MD5 in files, SHA-256 on this Mac) are still checked |
| A file with another date is "edited", not damaged | Updating the details of an MP4 also changes its content. Damage on a drive does not change the date |

### App and releases

| Decision | Why |
|---|---|
| Convert, Rip and Info are separate views, Convert comes first | The disc is only read when the Rip view is open. A read or rip that was started goes on when you switch back |
| ffmpeg and MakeMKV are not included in the app | MakeMKV is proprietary and needs its own updates and key. ffmpeg stays current with Homebrew. Including ffmpeg only makes sense if others should use the app without Homebrew |
| Only the app from the installer has Finder's menu entries and links | macOS picks one copy when several have them, and it picked the one in `App/build`. All copies keep the same ID, because settings and the TMDB key belong to it |
| The message about missing programs also lists the optional ones | Otherwise people only find out in the middle of a rip that MakeMKV or MKVToolNix is needed. It gives the command but doesn't run it, because Homebrew may ask for a password |
| Touch Bar only while the app is in front | macOS has no official way to show it over other apps |
| The queue is not kept after quitting | Not needed |
| The window has no title | Like most Mac apps. The name is still in the menu bar and the Window menu |
| Each part of `CoreCheck` is a function | As one large block with `await`, it took the compiler 9 minutes instead of 1 |
| `CoreCheck` instead of XCTest | XCTest needs the full Xcode |
| One release for Apple silicon and Intel | Each Mac runs its own version. Two releases would only save about half of an 8 MB download, and people could pick the wrong one |
| Releases are compared by the date of their commit | Versions contain a commit and can't be sorted. `build.sh` writes the date into the app |
| The view icons (Convert, Rip, Info) are in the middle | They were at the left for a day (commit `0340212`), but moved when switching views, because only the Convert view has a sidebar. The "…" menu of the Info view saves space instead |
| The app downloads and opens new versions, but doesn't install them | Replacing itself would need more code or an extra framework. The disk image is marked as a download, so macOS checks its signature as usual |
| The app is signed with Developer ID when `build.sh` finds the profile and certificate, otherwise for this Mac only | iCloud Keychain needs the profile. Without a developer account the app still works, but each Mac has its own TMDB key |

## Open points

- **Not tested yet:** saving to a real NAS and checking copies on it, DVDs, discs with several English formats, Dolby Vision on a TV, and TrueHD from an MP4 on a receiver. A complete 4K episode with Dolby Vision (64 minutes) was ripped and converted without problems.

## Ideas for later

- **German subtitles:** the text recognition is set to English (`recognitionLanguages` in `PgsToSrt`), so German picture subtitles can't be chosen, even when German audio is included. macOS also supports German (`de-DE`), so no extra software is needed. To do: pass the language of the track, allow German tracks in `isConvertible`, and check the corrections in `clean()`, which are made for English (such as "l" to "I"). Not tested yet how well it reads them.
- **Keep the original when subtitles are doubtful:** "Remove the original after converting" only looks at video and audio. When the text recognition marks many uncertain lines, the MKV should be kept, because it is the only source for reading them again.
- **Eject the disc after ripping:** an optional switch.
- **Watch a folder:** new MKVs in a chosen folder are added to the queue by themselves, once they are completely copied.
- **Remember the library:** keep the list of a folder after quitting, read only new and changed files, and show what changed since the last time. Only worth it when reading the folders on the NAS takes too long.
- **Free up space:** list the originals whose MP4 is practically equal and how much space they need, to choose what goes to the Trash. Originals with a FEL layer are marked as worth keeping.
- **Scheduled damage check:** once a month, or a part of the library each night, with a message only when something is wrong. The full check already leaves out what was read in the last 14 days, so it could go on where it stopped.
- **Find duplicates by ID:** files with identical picture and sound, even with other names or on other drives. Only reads the tags, so it is fast. Files without checksums are not found.
- **Protect the subtitles too:** a checksum for the subtitle tracks, which may contain corrections made by hand. They are not covered now.
- **Cast, rating and studio tags:** only those that the TV app or Infuse really show. Waits for the result of the test file.
- **Check the backup:** compare the library with a backup drive and show which files are missing there, damaged or older. Files are matched by their Unique ID, so renamed ones are found too. A quick look only reads the tags, finding damage means reading the files completely.
- **Repair MKVs too:** repairing only works for MP4s now. A damaged MKV with checksums could be restored from a backup in the same way.
- **History of conversions:** what was converted and when, the size before and after, and the result of the comparison. Kept after quitting.
- **Estimate before starting:** how long the queue will take and how much space the MP4s need, with a warning when the drive will be too full. Could learn from the speed of earlier conversions.
- **Rip several discs in a row:** eject a finished disc, wait for the next one and go on with the right episodes. Includes the idea to eject the disc after ripping.
- **Rename to match Plex or Infuse:** a choice of naming styles for the names of a whole folder, with a preview and undo. Remuse can rename files already.
- **Picture fingerprint:** find the same film or episode in different versions, such as a rip and a web version with unclear file names. Calculated from a few dozen frames at fixed places, so the file isn't read completely. To do: allow for a different intro, black bars and HDR, and measure the time on the NAS. It identifies the film, not the copy: everyone with the same disc gets almost the same one. For your own files, the Unique ID stays the better choice.
- **Foreign dialogue only:** a second subtitle track with just the lines for foreign speech, such as Valyrian or Dothraki, so that players can show it while the full subtitles are off. To do first: check how the discs mark these lines, as a track of their own or with a flag on single lines of the full one.
- **Better version available:** when a file is added that is already in the library, say which one is better and why, before converting it. Uses the score and the verdict of the Info view. Needs to know the library, so it fits together with "Remember the library".
- **New season available:** show which series in the library have a newer season on TMDB that was already broadcast and isn't in the folder. Now only gaps between existing seasons are shown. TMDB knows when a season was broadcast, but not whether it is out on disc. Needs a way to hide series that are not continued on purpose.
- **Export the list:** save the list of a folder as a table for Numbers or Excel, for example for insurance or to look things up on the go. "Copy List" already puts the same table on the clipboard.
- **Quality over time:** a graph of the bit rate over the whole film, with two files on top of each other. Shows where a web version saves data. The whole file has to be read.
- **Names for chapters:** real names instead of "Chapter 1", typed in or pasted as a list. TMDB doesn't have them.
