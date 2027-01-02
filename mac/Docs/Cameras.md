# Cameras on a cable

Reviewing photos on a camera without copying them. Read this before changing
`Sources/Louppe/Cameras/`, or any code that reads the content of a media file.

| Subject | Type |
| --- | --- |
| Finding cameras, listing, reading, deleting | `CameraFinder` and the other ImageCaptureCore code in `ConnectedCameras` |
| The open camera's files | `CameraFolder` |
| The list as a folder | `CameraStandIns` |
| Parts of a RAW | `CameraFileLayout` |
| Clips | `CameraMovies` |
| Clean Up | `CameraCleanUp` |

## Reading

- All ImageCaptureCore code is in `ConnectedCameras`.
- An open camera is a folder of empty stand-ins with mode 000. **Every reader of file
  content must go through `CameraFolder.readable` or `CameraFolder.asset`**, off the
  main thread. One that forgets fails to open the file, so nobody sees an empty photo.
- `readable` loads only the parts a reader names. A picture from parts must equal the
  one from the whole file, so a preview that is too small asks for the whole file.
- Read 4 MB at a time. On USB 2 that reaches the cable's 34 MB/s; 1 MB gives 19, and
  more or parallel reads gain nothing.
- A stand-in is rewritten only for a different photo. PTP dates carry no time zone, so a
  shift by whole hours is the same photo.
- Parts go when the folder closes, or at the next launch after a crash.

## Connection

- Only `LouppeApp` passes a real `CameraFinder`. Tests and captures bring a fake or
  none, because a real one makes macOS ask Alex for access each time.
- ImageCaptureCore names a camera once per process, to the first browser. Keep that
  browser until Louppe quits.
- Always close the session. Some cameras stay hidden after one was left open.
- macOS asks for Removable Volumes and reports the camera only after Allow. No API shows
  a refusal. The sandbox needs `com.apple.security.device.usb`.
- Cancel a whole-file download with `Progress.cancel()`. `cancelDownload()` alone
  doesn't stop it.
- Check every date and size: an X-T50 sends a modification date of `UInt64.max`, and a
  size of `UInt32.max` means unknown. Some cameras repeat the start of a file beyond 4
  GB. A Sony in MTP can list for minutes without a sign.

## What is off

- Rename, Organize, Move and XMP, because a camera takes no files. Open With, Share,
  drag, Show in Finder and pins, because no file exists on the Mac. Duplicate checks by
  content, because they read every file.

## Clean Up

This is the only place where Louppe deletes for good, because a camera has no Trash.

- Only with `ICCameraDeviceCanDeleteOneFile` and after a confirmation. Copy every file
  of a photo to the Mac's Trash before deleting its first one. Right before that,
  compare the start of each file with the camera.
- Skip a photo that is protected, or tied to a file Louppe can't show or doesn't have,
  and go on. Go on too after the first two photos that the camera refuses to delete, if
  all their files are still there. Any other problem ends the run.
- Some cameras may delete the RAW with its JPEG; an X-T50 keeps it. Until a camera has
  shown that for a combination such as JPG and RAF on one card, copy the file that stays
  to the Mac first and read it back from the camera afterwards (`CameraFolder.partners`).
  If it can't be read back unchanged, its copy goes to the Trash and the run ends. Files
  on two cards, or a protected file, show nothing about the next photo.
- A file Louppe can't show blocks the deletion of files with its name.
- Copies wait in `.leaving`. The next launch moves what a crash left there to the
  Trash.

## Check

`Scripts/test.sh --filter CameraFolderTests`. With `LOUPPE_REAL_CAMERA=1` it also
reads a connected camera and deletes nothing. Only a Fujifilm X-T50 was tested.
Everything about other brands comes from manuals and other projects' reports.
