# Mizzle Librarian

Looks after a music collection while [Mizzle Audio](https://github.com/RWiwNwvQPSSHclWoCVXwueZzrrgskU/MizzleAudio) plays it. A free, open-source Mac app. It grew out of Name Fixer, which is now one of its pages.

Choose your music folder, and it shows you, in plain lists:

- **One-long-file albums:** discs saved as one file with a .cue sheet, with a button to split them into songs if you ever want to.
- **Doubles:** the very same recording twice, even if the names or tags differ. Different releases of an album, box sets, and FLAC and MP3 versions of one, are left alone. If two differently named songs hold the same music, it says so instead, because one of them is probably wrong.
- **Damaged songs:** songs that can't be opened or stop early, before you find out by pressing play.
- **Missing tracks:** albums that go 1, 2, 4.
- **Missing details:** covers, track numbers, albums, artists, titles and genres.
- **Genres:** the same genre spelt in different ways, such as Hip Hop and Hip-Hop.
- **What's changed:** which songs went, arrived, moved or were edited since last time.
- **Shopping list:** every damaged, wrong or missing song in one list, to save or print. It says so if you already have a good copy on another album.
- **Name Fixer:** names that would cause trouble on an exFAT drive, USB stick or Windows PC, each with a suggested new one.

Play a song right there to hear what it really is. Any list can be saved as a text file. No accounts, no cloud, no tracking, and it never uses the internet.

## It only looks, unless you press a button

Looking never changes a music file. Three buttons do change something, one item at a time:

- **Move Double to Trash** compares the two once more, right then, and moves the extra one to the Trash. Nothing is ever deleted outright.
- **Split** makes new FLAC songs in a new folder beside the long file. Each is read back and compared with the original, sample by sample. If anything differs, nothing is kept. The long file and its .cue stay as they are. It's offered for FLAC, ALAC, WAV and AIFF. An MP3 or AAC would lose quality, so those are left whole.
- **Approve Rename**, in Name Fixer, renames one item. It never renames over anything, and can be undone while the app is open.

These are recorded in `~/Library/Logs`, in `MizzleLibrarian.log` and `NameFixer.log`.

## Good to know

- The first look reads part of every song, so a big collection on an external drive takes a while. After that only new and changed songs are read.
- "Damaged songs" checks that a file opens and isn't cut short. It doesn't listen all the way through, so damage in the middle doesn't show.
- Moving or renaming files can break links in apps that remember where they are, such as Rekordbox, and in playlists.
- Librarian keeps its own list of what it saw in `~/Library/Application Support/Mizzle Librarian`.

## Install

Needs macOS 13 or later. Download **Mizzle.Librarian.zip** from [the latest release](https://github.com/RWiwNwvQPSSHclWoCVXwueZzrrgskU/MizzleLibrarian/releases/latest), unzip it and move the app to Applications. It's a separate app from Name Fixer, which you can delete.

The app isn't notarized by Apple, so the first time you open it, go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**.

## Building

Needs Apple's command line tools (`xcode-select --install`).

```
bash build.sh
```

`bash check.sh` runs the tests.

| File | What it does |
| --- | --- |
| `Songs.swift` | Reads tags and fingerprints from song files |
| `Checks.swift` | Finds doubles, missing details and changes |
| `Cue.swift`, `Split.swift` | Reads .cue sheets and splits long files |
| `Lists.swift` | Missing tracks, genre spellings and the shopping list |
| `Playing.swift` | Asks macOS to open, decode and play songs |
| `Names.swift`, `NameFixer.swift` | Name rules, renaming and the Name Fixer page |
| `Model.swift`, `App.swift` | The window |

## Licence

GNU General Public License v3.0. See [LICENSE](LICENSE). This software comes with no warranty.
