# Security

## Supported versions

Only the latest release of each app receives security fixes. Update through the Mac App
Store, the direct download's built-in updater (**Louppe → Check for Updates…**),
or Homebrew.

## Report a vulnerability

Email [alex@louppe.eu](mailto:alex@louppe.eu) with the affected version,
where you installed it, steps to reproduce, and the impact. Please don't open a
public issue for security problems. One person maintains Louppe, and there is no
bug bounty.

## Scope

Louppe has no accounts. Its only server takes a few anonymous usage counts, which
an app sends only after the person chooses Share. The most relevant areas are:

- **Mac.** File changes (Copy, Move, Rename, Organize, Trash, and their recovery),
  Apple Photos album changes and deletions, media and XMP parsing, and the signed Sparkle
  update feed used by direct downloads.
- **iPhone and iPad.** Imports from cards and cameras, deleting from Apple Photos,
  and media parsing.
