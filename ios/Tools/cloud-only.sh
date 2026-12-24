#!/bin/zsh
# cloud-only.sh <simulator udid> <original file name…>
# Makes pictures in a simulator's own Photos library look as they do on a phone that keeps its
# originals in iCloud: the small copies stay, the original is marked as being elsewhere and its
# file is made unreadable. The simulator must be shut down. Nothing is deleted; chmod 644 undoes it.
set -e
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
udid=$1; shift
[[ $udid =~ '^[0-9A-F-]{36}$' && $# -gt 0 ]] || { echo "usage: Tools/cloud-only.sh <udid> <file name…>"; exit 1; }
xcrun simctl list devices | grep $udid | grep -q Shutdown || { echo "Shut the simulator down first"; exit 1; }
media=~/Library/Developer/CoreSimulator/Devices/$udid/data/Media
database=$media/PhotoData/Photos.sqlite
for name in $@; do
  asset=$(sqlite3 $database "select ZASSET from ZADDITIONALASSETATTRIBUTES where ZORIGINALFILENAME = '$name' limit 1")
  [[ -n $asset ]] || { echo "no $name"; exit 1; }
  sqlite3 $database "update ZINTERNALRESOURCE set ZLOCALAVAILABILITY = -1, ZREMOTEAVAILABILITY = 1 where ZASSET = $asset and ZRESOURCETYPE = 0 and ZDATASTORESUBTYPE = 1"
  file=$(sqlite3 $database "select ZDIRECTORY || '/' || ZFILENAME from ZASSET where Z_PK = $asset")
  [[ -f $media/$file ]] || { echo "no file for $name"; exit 1; }
  chmod 000 $media/$file
  echo "$name is only in iCloud now"
done
