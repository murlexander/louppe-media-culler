# Louppe app icon ("In Review")

Files here:
- `AppIcon.icon` — native Icon Composer source for macOS 26 appearances
- `AppIcon.iconset/` — three small pictures the tests use as sample photos; the build doesn't read them

## Build the app icon

`build_app.sh` compiles `AppIcon.icon` with Xcode's asset compiler. The build
ships both `Assets.car` for native Default/Dark/Clear/Tinted rendering and an
automatically generated `AppIcon.icns` fallback.

Rebuild with:

    ./build_app.sh

(If the Dock/Finder still shows the old icon, it's icon caching — a logout/login
or `killall Dock Finder` clears it.)
