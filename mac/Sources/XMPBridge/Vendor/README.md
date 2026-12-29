# Vendored XMPCore source subset

Static XMPCore subset. XMPFiles/media-embedding handlers are excluded.

Pinned inputs:

- Adobe XMP Toolkit SDK revision
  `7093513bd3caaad29da01db0f275d88a39d6bcc2` (BSD 3-Clause)
- libexpat revision
  `bbdb35e85b68284cb20ad8876c56e9b80175babb` (MIT, Expat 2.11.0)
  from upstream tag `R_2_11_0`; release archive SHA-256
  `61e7614b602201c28a189dafee78f5bceaee192bbde46a930752ff09cf5542fa`.
  Upstream signs release archives (`.asc`) with subkey
  `CB8DE70A90CFBF6C3BF5CC5696262ACFFBD3AEC6` of Sebastian Pipping's key
  `3176EF7DB2367F1FCA4F306B1F9B0E909AF37285`, published by the `hartwork`
  GitHub account.

The `XMPToolkit` tree contains only the exact `.cpp` source manifest in
`Package.swift` and its headers: the legacy XMPCore implementation, its common
interfaces, the macOS configuration header, Unicode/XML helpers, and MD5
helper. The `Expat` tree supplies the three parser `.c` files, the shared `xcs.c` string helpers, the macOS `random_arc4random_buf.c` source, and their private
headers. `XMPToolkit/third-party/expat/lib` is the include path Adobe's source
expects; it holds copies of `expat.h` and `expat_external.h` from the same pinned
Expat revision. Leave out what no `#include` reaches from those sources:
other platforms' sources, export lists and build-system files. Clang's dependency
files are not enough to tell: they omit `source/SafeStringAPIs.cpp`, which
`SafeStringAPIs.h` includes. Check with a clean build.

`Package.swift` defines `BanAllEntityUsage=1` and the bridge installs a strict
XMPCore parse-error callback for every packet. Do not replace this target with
handwritten XML merging or broaden it to XMPFiles. When updating either input,
repeat the isolation proof, review the source manifest, update both revision
records and licenses, and rerun the packet and hostile-filesystem suites.

Every app includes `Packaging/ThirdPartyLicenses/` texts; release verification checks them
in the loose bundle and extracted archive.

Louppe's only XMPCore source changes are the `ExpatAdapter` resource counters:
128 nested elements, 250,000 allocated nodes (including attributes and text
nodes), 1,024 attributes per element, 1,024 namespace declarations per packet,
and 64 MiB of decoded names/text. XMPCore also keeps every parsed namespace URI
and prefix in its process-wide table for the app's lifetime. Louppe therefore
limits URIs to 1,024 bytes and prefixes to 64 (common published prefixes are
under 16), and parsing may add at most 4,096 new namespaces or 1 MiB of their
names per launch. Without that budget, six 16 MiB packets retained 293 MiB and
36,000 short namespaces slowed each later 45 KB packet to 24 s. Once the launch
budget is spent, packets with unfamiliar namespaces fail with a distinct message
asking the user to quit and reopen Louppe; `XMPBridge.mm` reports it as
`LouppeXMPStatusNamespaceCapacityExhausted`, which the app shows as localized text.
Built-in Adobe namespaces and those already read keep working. The callback stops Expat before
allocating beyond a budget, then reports an ordinary parse error. Limits cover
all bridge entry points and stream chunks. The macOS config keeps `XML_DTD` undefined,
sets `XML_GE=0`, and uses the platform's `arc4random_buf`. `Package.swift`
compiles the target with `-fno-strict-aliasing`, as Expat asks embedders to. Do not discard these
local changes when updating Adobe's unchanged upstream revision.
