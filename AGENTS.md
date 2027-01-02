# Louppe: rules for AI assistants

Louppe is a photo and video culling app. This repository holds two apps that
share a name and no code. Before you work on one, read its own rules.

| Folder | App | Rules |
| --- | --- | --- |
| `mac/` | Mac, SwiftPM and AppKit | [mac/AGENTS.md](mac/AGENTS.md) |
| `ios/` | iPhone and iPad, Xcode project | [ios/AGENTS.md](ios/AGENTS.md) |

The owner, Alex Markin, is a photographer, not a programmer. Do the technical
work for him, explain results in plain language, and show visible changes as
pictures. There is no support team: apps say “Contact Alex”
(`alex@louppe.eu`), never “Contact support”.

## What never moves or changes

- `appcast.xml` stays at the root of `main`. Installed Mac apps look for updates there.
- `Casks/louppe.rb` stays at the root. Homebrew reads casks from there.
- `Docs/USER_GUIDE.md` stays as a pointer. Help in Louppe for Mac 1.13.0 to 1.15.0 opens it.
  `Docs/HOMEBREW.md` and `CHANGELOG.md` stay as pointers for old links.
- Both apps have the bundle identifier `com.alexandermarkin.louppe`. Another one
  would cost people their ratings or marks and their permissions.
- An app never changes, moves or deletes someone's photo or file without an
  explicit command. Each app's `AGENTS.md` lists the commands that may.

## Releases and tags

- `v<version>` tags are the Mac's, for example `v1.15.0`. `ios-v<version>` tags
  are the iPhone and iPad app's, for example `ios-v1.0`.
- Only the Mac app gets GitHub releases. The website, the cask and the Homebrew
  workflow download from “latest release”, so a release of the other app would
  break them. The iPhone and iPad app ships through the App Store only.
- Release, Store and marketing files come from a committed SHA, never from
  uncommitted work.
- Publishing, tagging and submitting need the owner's yes each time.

## Working alongside other agents

The owner and several agents often work on this checkout at the same time.

- Run `git status --short` before editing. Changes you didn't make belong to
  someone else: never reset, restore, stash, reformat or commit them.
- Parallel writers each use an isolated checkout outside iCloud (not in
  `/private/tmp`, which is wiped at restart), for example
  `git worktree add --detach ~/.louppe-worktrees/<name> HEAD`, and hand back
  a patch. One integrator applies it and tests the integrated tree once; remove
  the worktree after its patch lands. A branch started from `HEAD` lacks other
  sessions' uncommitted work: say so before relying on it.
- Never copy a checkout together with `.git`, and never run git inside such a copy.
- One build owner per build directory. Don't edit files that a build is reading.

## Code, tests and text

- Add abstractions only for concrete needs. Use native controls. Show actionable
  errors, and never hide a failure behind a fallback.
- Write the minimum number of tests; the default for a change is none: run it and
  look. Add one only when a break would be silent and costly (lost or damaged
  files, privacy, access, money, something sent or published) or for a real bug
  that could come back. Extend an existing test first, cover a behavior once, and
  never test copy, constants, styling, types, mocks, source text or the framework.
  Delete a test your change makes redundant.
- Keep UI and documentation text short and direct. Remove filler; keep safety
  conditions, limits and remedies. Docs describe current behavior and procedures.
  Test results, SHAs, install steps and backups belong in the chat report or
  commit message.

## Public text

READMEs, release notes, Store text and the apps' letters answer one question: how
does this help someone with too many photos and videos choose the right ones
quickly? Say that first, name the feature second, and leave out what doesn't help.

- Write as Alex, in the first person, never “we”. Greet once (“Hey, Alex here”).
- Ask for support only after naming the help: “If it saves you time, you can
  support my work”. Louppe stays free. On iPhone and iPad a tip of any
  size unlocks colors, for fun, and nothing else. On the Mac it unlocks nothing.
- Never claim a speed or a saving that wasn't measured, and invent nothing about Alex.
- Requirements, limits, file safety and privacy stay plain, complete and exact.
- Store names, subtitles and keywords keep the words people search for.

## Commits

- The repository, `murlexander/louppe-media-culler`, is public. Never commit
  credentials, signing files or personal data.
- **Use `main` only in the owner's managed checkout.** Make no branch unless the
  owner asks, and delete it locally and on GitHub after it merges.
- Commit each finished task locally on `main` once its affected tests pass: only
  your own files, one commit per task. Push only when the owner asks; he reviews
  and merges through GitHub or asks here.
- Outside contributors follow [CONTRIBUTING.md](CONTRIBUTING.md).
- Alex's checkout sits in a local workspace. If a parent `AGENTS.md` exists, read
  it. Personal notes and CAS logs stay in Obsidian.
