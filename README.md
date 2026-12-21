# macOS deletion forensics

Velociraptor artifacts that collect the evidence of a file deletion on macOS, and the lab that shows what each way of deleting a file leaves behind.

This repository goes with the post [How do you prove a file was deleted on macOS?](https://y0sh1mitsu.github.io) on my blog.

## Contents

```
artifacts/    three Velociraptor artifacts (VQL)
lab/          the lab script and the Velociraptor collection wrapper
tools/        small Python tools used to read and cross-check the results
validation/   checks of the VQL parsing logic against reference libraries
```

## The artifacts

| Artifact | Sources | What it returns |
| --- | --- | --- |
| `MacOS.Forensics.Trash` | `TrashItems`, `PutBack`, `FinderSettings` | The items in each Trash folder with inode, timestamps and extended attributes. The Finder's put-back records (`ptbL`, `ptbN`) carved from the Trash `.DS_Store`: the folder each item came from and the name it had. The Finder's 30-day removal preference. |
| `MacOS.Forensics.Biome` | one | The entries of a Biome stream stored as SEGB version 2. By default the `App.MenuItem` stream (macOS 26 and later): entry time, application and menu path of each menu item a user selected. |
| `MacOS.System.LocalSnapshots` | `TimeMachineLocal`, `DiskUtil` | The APFS local snapshots that still exist, and when each was taken. |

They work together with the built-in `MacOS.Forensics.FSEvents`.

The Velociraptor client needs **Full Disk Access**. Without it, macOS keeps the Trash and the Biome folders out of reach, even for root.

To try them from the command line:

```bash
sudo ./velociraptor --definitions artifacts artifacts collect MacOS.Forensics.Trash --output trash.zip
```

On a server, add the three YAML files as custom artifacts and collect them from the client.

Each artifact documents its own limits in its description. The main ones:

- Put-back records carry no timestamp, and the Trash `.DS_Store` is deleted when the Trash is emptied.
- `App.MenuItem` recorded menu items chosen with the mouse. The same commands given with a keyboard shortcut left no entry.
- Menu titles are stored as displayed, so they follow the language of the system (`Move to Bin` on a British-English system).
- On macOS the `Sys` field of a file is empty in VQL, so the Trash artifact asks `/usr/bin/stat` for the inode.

## The lab

The lab does three things on a test Mac:

1. it produces twelve controlled deletions, one method per canary file;
2. it records the ground truth (which process made which system call, and when) with `eslogger` and `log stream`;
3. it collects the traces twice: with the lab script, and with Velociraptor.

**Use a fresh user account.** Scenario 12 empties the whole Trash of the account. The script only deletes its own canary files and never empties the Trash itself.

### Requirements

- macOS 13 or later (`eslogger`), an admin account.
- System Settings > Privacy & Security > **Full Disk Access** for Terminal, then quit and reopen Terminal.
- The Velociraptor macOS binary, downloaded from the Velociraptor releases page, renamed `velociraptor` and placed in `lab/`.

```bash
cd lab
chmod +x velociraptor
./velociraptor version
```

If macOS refuses to start the binary: `xattr -d com.apple.quarantine velociraptor`, then try again.

### Running it

```bash
# 1. Check the accesses. Nothing is modified.
bash dfir_delete_lab.sh check

# 2. Reference collection, before any deletion.
sudo bash velo_collect.sh 0_reference

# 3. Create the canary files and the reference snapshot, then start the monitors.
bash dfir_delete_lab.sh init
bash dfir_delete_lab.sh watch-start

# 4. Play the scenarios. The script says which gesture to make on which file.
bash dfir_delete_lab.sh run
```

At scenario 12 the script asks which method you will use to empty the Trash. **Do not empty it yet.** The Trash is full at that point: open a second Terminal tab and collect it.

```bash
cd lab && sudo bash velo_collect.sh 1_trash_full
```

Then go back to the first tab, pick the method, empty the Trash and confirm.

```bash
# 5. Stop the monitors and collect again.
bash dfir_delete_lab.sh watch-stop
sudo bash velo_collect.sh 2_trash_emptied

# 6. Heavy collection: raw .fseventsd, snapshot check, keyword sweep.
bash dfir_delete_lab.sh final

# 7. Restart the Mac, log in again, then:
bash dfir_delete_lab.sh final after_reboot
sudo bash velo_collect.sh 3_after_reboot
bash dfir_delete_lab.sh report
bash dfir_delete_lab.sh pack
```

Notes:

- Do not close the Terminal window between `watch-start` and `watch-stop`.
- `watch-start` prints `[OK]` or `[KO]` for each monitor. Fix a `[KO]` before `run`, or the ground truth will be missing.
- FSEvents are written to disk late. A collection made right after a gesture can miss it: collect again ten minutes later.
- To start over: `rm -rf ~/.dfir_delete_lab`.
- For an extra scenario made by hand (external volume, iCloud Drive, an edited document): make the gesture, then `bash dfir_delete_lab.sh capture <name>`.

### The twelve scenarios

| No. | Gesture | Who acts | Question |
| --- | --- | --- | --- |
| 01 | Command-Delete | User | Does a keyboard shortcut leave a trace of intent? |
| 02 | Contextual menu > Move to Trash | User | Is the contextual menu recorded? |
| 03 | File menu > Move to Trash | User | Reference case for a menu |
| 04 | Drag to the Trash in the Dock | User | Can a drag be told apart? |
| 05 | AppleScript telling the Finder to delete | Script | Does a scripted deletion look like a human gesture? |
| 06 | `NSFileManager` trash call, without the Finder | Script | Does an application that trashes a file write put-back records? |
| 07 | `rm` | Script | What is left when the Trash is skipped? |
| 08 | Option-Command-Delete | User | Delete Immediately from the folder |
| 09 | Move to Trash, then Put Back | User | Trace of a round trip |
| 10 | Rename, then `rm` | Script | Can the old name be tied to the deletion (inode)? |
| 11 | Move to Trash, then Delete Immediately on that item | User | Targeted deletion inside the Trash |
| 12 | Empty Trash (menu, Dock, shortcut or button) | User | What survives the emptying |

At scenario 05, macOS may ask to allow Terminal to control the Finder: accept.

### What the results contain

The lab script writes to `~/dfir_lab_results_<run>.noindex`, and `velo_collect.sh` to `lab/velo_results.noindex`. The `.noindex` suffix keeps Spotlight from indexing the results.

| Item | Content |
| --- | --- |
| `environment.txt`, `canaries.tsv` | macOS version, languages, SHA-256 and inode of each canary file |
| `timeline.tsv` | Time of each gesture, to the second |
| `live/eslogger.jsonl` | `rename`, `unlink` and extended-attribute calls, with the process that made them |
| `live/logstream.ndjson` | Unified log, live |
| `captures/NN_<scenario>/` | State after each gesture: Trash, `.DS_Store`, extended attributes, `mdls`, Spotlight, Biome, recent files |
| `captures/NN_final/` | Raw copy of `.fseventsd`, DocumentRevisions, QuickLook cache, snapshot check, `sweep_hits.tsv`, `sweep_names.tsv` |
| `captures/NN_final/unifiedlog_menu_full.ndjson` | The Finder menu commands over the whole lab, read again at the end |
| `REPORT.txt` | Summary: where each canary is still named |
| `velo_results.noindex/<label>_<artifact>.zip` | Result of each Velociraptor collection |
| `velo_results.noindex/<label>_<artifact>.log` | Log of the collection, with any VQL error |

Check the content of the archive made by `pack` before sharing it: it holds Finder preferences and logs of the session.

## What the lab showed

Two passes on a Mac mini (2024, Apple M4) running macOS 27.2.1, with Velociraptor 0.77.4, on 6 and 7 December 2026. The table below is the second pass, the one where `eslogger` recorded the system calls.

| Deletion | Put-back record | FSEvents | Biome | Unified log | Process |
| --- | --- | --- | --- | --- | --- |
| 01 Command-Delete | Yes | Rename pair | No | Shortcut | `Finder` |
| 02 Contextual menu | Yes | Rename pair | Yes | Mouse | `Finder` |
| 03 File menu | Yes | Rename pair | Yes | Mouse | `Finder` |
| 04 Drag to the Dock | Yes | Rename pair | No | Drag | `Finder` |
| 05 AppleScript | Yes | Rename pair | No | No | `DesktopServicesScriptingHelper` |
| 06 `NSFileManager` API | Yes | Rename pair | No | No | The caller, `osascript` |
| 07 `rm` | No | Delete | No | No | `rm` |
| 08 Delete Immediately | No | Delete | No | Shortcut | `DesktopServicesHelper` |
| 09 Put Back | Moved with the file | Return pair only | Yes | Both steps | `Finder` |
| 10 Rename, then `rm` | No | Rename, then delete | No | No | `mv`, `rm` |
| 11 Delete Immediately in the Trash | Yes | Rename, then delete | Yes | Both steps | `Finder`, then `DesktopServicesHelper` |
| 12 Empty Trash | Gone with the `.DS_Store` | Delete per item | Yes | Yes | `DesktopServicesHelper` |

Notes:

- The Finder writes a put-back location that starts with `System/Volumes/Data/Users/`. The `NSFileManager` call wrote one that starts with `Users/`.
- In this pass the Trash was emptied from the Finder menu. Emptied with the Empty button of its window, in the first pass, it left no Biome entry: a button is not a menu item.
- The unified log lines about menu commands are Info-level. They were gone within minutes, and none was left after a reboot.
- FSEvents records reached the disk up to seven minutes after the event.

This is one Mac and one macOS version. An external volume, iCloud Drive and a session in another language were not tested.

## Tools

| Tool | Use |
| --- | --- |
| `tools/merge_timeline.py` | Merges JSON exports of the artifacts into one timeline sorted by time. Each source goes in on its own clock. |
| `tools/fsevents_raw.py` | Reference reader for raw `.fseventsd` files, to cross-check `MacOS.Forensics.FSEvents`. |
| `tools/dsstore_putback.py` | Reads the put-back records of a `.DS_Store` through its B-tree (`ds_store` library) and by carving. |
| `tools/eslogger_rows.py` | One line per `eslogger` event: time, event type, process, paths. |

```bash
python3 tools/merge_timeline.py --biome biome.json --trash trashitems.json \
    --fsevents fsevents.json --snapshots snapshots.json --utc-offset 1 \
    --bundle finder --markdown
```

## Validation

The two scripts in `validation/` rebuild the parsing logic of the VQL in Python and compare it with a reference library on synthetic files.

```bash
pip install ds_store
python3 validation/check_dsstore.py
CCL_SEGB=/path/to/ccl-segb python3 validation/check_segb.py
```

- `check_dsstore.py` writes a Trash `.DS_Store` with 126 items, including accented, CJK and emoji names, and checks that carving returns every record.
- `check_segb.py` writes a SEGB version 2 stream and checks offsets, states, times and payloads against [ccl-segb](https://github.com/cclgroupltd/ccl-segb).

On real data from the lab, the put-back records matched what the `ds_store` library reads, and the Biome entries matched ccl-segb, row for row.

## Author

Julien Houry ([@y0sh1mitsu](https://y0sh1mitsu.github.io))
