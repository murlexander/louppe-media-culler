# Export and XMP

Which files leave, where they may go, and the metadata that goes along. Read this before
changing `Sources/Louppe/Export/` or `Sources/Louppe/XMP/`. How files are copied and
recovered is in [FileOperations.md](FileOperations.md), the XMP parser in
[XMP_TOOLKIT_INTEGRATION.md](XMP_TOOLKIT_INTEGRATION.md).

| Subject | Type |
| --- | --- |
| One Export from sheet to result | `ExportFlowOwner`, `ExportManager` |
| What the result says | `ExportOutcomeText` |
| The folder check | `ExportDestinationValidator` |
| Names, copy, move | `ExportWorker` |
| Several destinations | `MultiDestinationExportPlanner` |
| Whose XMP, and what goes in it | `XMPSidecarResolver`, `XMPExportPlanner`, `XMPFieldMapping` |
| Read, merge, write | `XMPMetadataStore` |

## Destination

- Export copies unless the person chose **Move to…**.
- Follow links and then refuse the source folder and anything inside it. Check write
  permission, and free space for Copy. macOS can report zero free space for File
  Provider folders, so ask `statfs` before refusing.
- Ask the opened destination folder whether it supports exclusive renames. A known “no”
  stops Export before any file or journal exists. If the answer is unknown, the rename
  itself decides. Copying from exFAT to APFS works.
- Workers get the resolved path and the folder's identity, so a changed alias can't
  redirect writes.
- The check runs off the main actor, can be cancelled, writes nothing and doesn't claim
  `activeFileOperation`. Only the newest one counts; an older or cancelled one drops
  its result and releases its access.
- Access to a chosen folder lasts through Back, an error and a retry. Checks and workers
  hold their own. Releasing the sheet's access must not end a worker's.

## Names and routes

- A photo, its pair and their XMP get one common suffix when a name is taken. Names that
  differ only in Unicode form count as taken.
- Several destinations work for Copy only. Each item belongs to exactly one route.
  Overlaps block, and unmatched files are never sent somewhere by default. Photos that
  share an XMP go through one route, or two different sidecars would appear.
- Combine all routes into one journaled plan, and add up space per volume.

## XMP

- `XMPMetadataStore` alone uses XMPCore. Jobs run on three long-lived tasks. Never
  create one per photo or hold all packets at once.
- Right before writing, compare bytes and identity with what was read, and read the
  result back. A change in between is a conflict for the person, not something to
  overwrite.
- Before publishing or retiring a packet, list the folder again through its open
  descriptor to see who owns it. An unknown owner, an unreadable entry or unknown case
  rules mean no. This makes XMP jobs in large flat folders slow.
- A new packet never replaces an existing file. Refuse links and anything above 64 MiB.
- Application packets with the full file name (`IMG.RAF.xmp`) are copied unchanged.
  Only the one named after the stem is merged.
- On Move, retire the source packet only when the whole family moved and its new packet
  is durable. If a member stays, copy it.
- Metadata (XMP) writing has its own cancel flag. Ratings go on, other file jobs wait,
  and folder changes and Quit cancel it between files. A late result must belong to the
  same scan.

## Result

- A clean result shows in the status panel. Anything else opens the sheet with what
  happened, after recovery has finished.

## Check

- `Scripts/test.sh --filter 'Export|XMP|Transfer|SecurityScopedAccess'`, and the
  checks for copied files in [FileOperations.md](FileOperations.md#check).
- Time of a whole XMP job: `LOUPPE_XMP_SIZES=1000 Tests/run_xmp_job_cost.sh`.
