#!/bin/zsh
# cloud-only.sh <simulator udid> <original file name…>
# Makes pictures in a simulator's own Photos library look as they do on a phone that keeps its
# originals in iCloud: the small copies stay, the original is marked as being elsewhere.
# The simulator must be shut down. It works on simulators only and deletes nothing.
set -e
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
udid=$1; shift
[[ $udid =~ '^[0-9A-F-]{36}$' && $# -gt 0 ]] || { echo "usage: Tools/cloud-only.sh <udid> <file name…>"; exit 1; }
xcrun simctl list devices | grep $udid | grep -q Shutdown || { echo "Shut the simulator down first"; exit 1; }
database=~/Library/Developer/CoreSimulator/Devices/$udid/data/Media/PhotoData/Photos.sqlite
for name in $@; do
  asset=$(sqlite3 $database "select ZASSET from ZADDITIONALASSETATTRIBUTES where ZORIGINALFILENAME = '$name' limit 1")
  [[ -n $asset ]] || { echo "no $name"; exit 1; }
  sqlite3 $database "update ZINTERNALRESOURCE set ZLOCALAVAILABILITY = -1, ZREMOTEAVAILABILITY = 1 where ZASSET = $asset and ZRESOURCETYPE = 0 and ZDATASTORESUBTYPE = 1"
  echo "$name is only in iCloud now"
done
