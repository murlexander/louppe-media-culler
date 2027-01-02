# XMPCore integration

The XMP parser Louppe ships: its pins, what must stay as it is, and its tests.

## Reviewed dependencies

| Component | Repository | Pinned revision | License |
|---|---|---|---|
| Adobe XMP Toolkit SDK / XMPCore | `https://github.com/adobe/XMP-Toolkit-SDK` | `7093513bd3caaad29da01db0f275d88a39d6bcc2` | BSD 3-Clause |
| Expat 2.11.0 | `https://github.com/libexpat/libexpat` | `bbdb35e85b68284cb20ad8876c56e9b80175babb` | MIT |

Adobe’s reviewed `main` pin (2026-08-05) was last committed 2025-11-03.
It declares Expat 2.5.0; Louppe uses `R_2_11_0`. Checksums and bounded-tree
adapter changes are in the vendor README.

Every source/binary distribution must include complete
`Packaging/ThirdPartyLicenses/XMPCore-BSD-3-Clause.txt` and `Packaging/ThirdPartyLicenses/Expat-MIT.txt`.

## What ships

`Sources/XMPBridge/Vendor/` contains the reviewed XMPCore/Expat subset.
Only `Package.swift`’s listed files compile. XMPFiles/media-embedding handlers
are excluded. The bridge uses Louppe’s architecture/current SDK and needs no
separate runtime download.

`Sources/XMPBridge/Vendor/README.md` records the subset layout and update
procedure. `build_app.sh` copies both complete license texts into the app, and
`Scripts/verify_release.sh` compares them independently in the loose and
archived bundles.

## Tests

The shipping bridge and Swift field mappings are exercised by `XMPPacketWriteTests`,
`XMPPublicationTests`, `XMPExportTests`, and `XMPSecurityTests`. Synthetic packets in
`Tests/Fixtures/XMP/` cover foreign namespaces, keywords, qualifiers, Camera Raw
edits, darktable history, writable packet padding, and malformed XML. Security
tests also cover DOCTYPE/entity rejection and bounded hostile packets.

```sh
Scripts/test.sh --filter 'XMP(PacketWrite|Publication|Export|Security)Tests'
```

Trying the packets in real editors remains in the [backlog](../../BACKLOG.md#needs-alex-or-hardware).

## Rules

- `XML_GE=0` and the ban on DOCTYPE keep entities from expanding, and input stops at 64
  MiB.
- XMPCore's namespace table lasts as long as the process. The bridge limits how much one
  launch may add ([vendor README](../Sources/XMPBridge/Vendor/README.md)).
- Production builds must keep `BanAllEntityUsage=1` and retain the malicious
  DOCTYPE fixture. The reviewed Adobe source otherwise defaults the guard off.
  Every parse must also install the strict callback: without it, recoverable
  XML failures can return a partial packet instead of throwing.
- XMPCore serialization is semantically stable, not byte-identical. Foreign
  fields survive, while formatting, prefix placement, and padding layout can
  change. File-level CAS must therefore continue to compare original raw
  bytes, while post-write verification must compare intended XMP semantics.
- The production bridge exposes only typed profile mappings, semantic
  verification, and property inspection. Swift owns planning, exact paths,
  conflict reporting, bounded reads, CAS, and durable publication.
- An existing custom `xmp:Label` without Louppe provenance cannot be removed
  unless a future confirmation explicitly authorizes it.
- Extension-qualified application packets are resolver outputs for unchanged
  transfer only. The merge bridge is used solely for the canonical stem XMP.
