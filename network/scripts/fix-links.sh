#!/bin/sh
. /lib/functions.sh
for p in coreutils findutils diffutils gawk grep gzip ip-full psmisc sed tar; do
  for f in /lib/apk/packages/$p*.alternatives; do
    [ -e "$f" ] || continue
    n=${f##*/}
    update_alternatives install "${n%.alternatives}"
  done
done
