# Cards and cameras

Connect a card reader, a drive or a camera to the iPhone or iPad. It appears at the top of Home by its name. iOS asks once for access to cameras and card readers.

Nothing on a card is ever written, renamed or deleted.

- **A card or camera** opens in the same [grid](Grid.md) and [viewer](Viewer.md). Photos appear while the card is still being read, the newest first.
- **A drive that iOS shows only in Files** opens through Choose Folder, with its subfolders. The app remembers the folder and opens it by itself next time, if iOS still lets it. After a drive was unplugged, [iOS often does not](https://developer.apple.com/forums/thread/797469), and then the name leads to the choice again. This was not tried on a real drive yet.
- **A RAW with a JPEG or HEIF** of the same name in the same folder is a pair, shown as two tiles unless you choose RAW + JPEG as One Photo.
- **Marks stay** when the card is gone, and the app knows the card again in another reader.

## Importing

Import copies the photos marked Yes into Photos, in the order they were taken, with their files unchanged. A pair with both files marked Yes becomes one photo with both inside. With one marked, only that file comes. The other can follow later as a photo of its own, because Photos can’t add a file to a photo it has.

Afterwards you can add the photos to an album and clear their marks.

Rules that protect photos (`Importer.swift`, `ImportJournal.swift`):

- A photo counts as imported only when the app has found it in the library, and its mark is safely on disk.
- Pull the cable, lock the phone, fill it up or close the app at any moment. The app says how many arrived, and the next import goes on with the rest.
- If the library no longer shows an imported photo, because it was deleted or hidden or the app may see only some photos, the app asks before it imports it again.
- Clear Marks takes only the marks of files that are in the library. A file that did not arrive keeps its mark.
- Files that Photos can’t hold are counted and named, so that nobody clears a card believing they are safe: CRM, R3D, NEV, BRAW, MXF, MTS, M2TS, AVI, INSV, INSP, 360, OSV and ARQ.
- The app keeps 200 MB of the device free.

Two known limits:

- A camera that writes a backup to its second card shows each photo twice, and both can be imported.
- When a pair is in Photos as two photos and one is deleted there, its tile still says In Photos. The import sheet offers the missing file again.

## Guess Location

Most cameras know no place, so their photos would be missing from the map and from their trip. Where your own photos and videos from around the same time say clearly where you were, the import sheet has a switch that gives the camera’s photos and videos that place. It says for how many, and in which towns.

- It is off at first and stays as you leave it.
- A photo with a place of its own keeps it, and the copied files stay unchanged.
- Everything happens on the device, without the network and without asking for your location.
- The journal notes each guess, so that the other file of a pair gets the same place and no guess leads to the next one.

`Model/PlaceGuess.swift` has the rules, and `Cards/PlaceSearch.swift` uses them.

## Reading files

Tiles and previews come from the JPEG inside a RAW, read in parts of at most 2 MB, so the app never loads a whole RAW to show it. It finds that JPEG in RAF, NEF, ARW, CR2, CR3, DNG, PEF, SRW and RW2. Other RAW types show the small picture that the camera hands out, and can be imported.

Zoom shows the JPEG beside the RAW or the largest one inside it, up to 4,096 pixels. That can be less than the photo has: in an X-T50 RAF the JPEG inside is 4,416 pixels wide, and the photo 7,728.

With grouping off, the app reads a photo only when its tile comes into view or you open it. So a file that can’t be read shows its sign only then.

## Cameras on a cable

The app reads every camera that iOS lists over USB. The question mark beside “Card or Camera” has the USB setting for each maker, taken from their manuals in December 2026 (`CameraGuide.swift`). Only a Fujifilm X-T50 was tried on a real cable so far. It needs CONNECTION MODE on USB CARD READER, and USB POWER SUPPLY/COMM SETTING on POWER SUPPLY OFF/COMM ON.

- The screen stays on while a list is read, because iOS stops talking to cameras 30 seconds after the app leaves the screen.
- A Sony in MTP mode gives out its list in one piece, after about a sixth of a second per photo: 65 seconds for 391 files, [measured by others](https://github.com/UbiquitousBear/shutter-bridge). So the app waits up to 20 minutes for the first file. Once part of a list has come, a minute of silence ends it.
- When a camera says that it holds nothing, the app waits two seconds and asks once more before it believes that.
- A few cameras can’t read from the middle of a file. Then the app copies the whole file to show it, and keeps the last ones.
- PTP can’t say how large a file of more than 4 GB is. Such a copy counts as whole only when it is larger than the number the camera gave.
- The small copies in Sony’s `M4ROOT/SUB` are left out.

## The log

The app notes what it met: device names, permission and connection results, times, numbers of files by type, and the first errors with their codes. It holds no pictures and no places. It is `Documents/card-log.txt` in the app, up to 512 KB. To copy it to a Mac over Wi-Fi while the reader uses the port:

```sh
xcrun devicectl device copy from --device <name> --domain-type appDataContainer \
  --domain-identifier <bundle identifier> --source Documents/card-log.txt --destination .
```
