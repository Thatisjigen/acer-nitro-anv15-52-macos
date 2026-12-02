#!/bin/bash
# Empties the Metal shader caches of WindowServer and of the user at the console. Run it when icons in the Dock, the menu
# bar or Finder disappear or turn transparent, or windows draw corrupted, after the graphics drivers changed (an install,
# an update or a rollback). Those caches hold programs compiled for the drivers that were there before. macOS rebuilds
# them at the next start, so restart right after.
#
#   sudo bash postinstall/clear_metal_cache.sh         empties them; then restart
#   sudo bash postinstall/clear_metal_cache.sh show    lists them, changes nothing
set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
case "${1:-clear}" in
  clear|show) mode=${1:-clear} ;;
  *) echo "usage: sudo bash $0 [show]" >&2; exit 2 ;;
esac
[ "$(id -u)" = 0 ] || { echo "Run it with sudo: WindowServer's cache belongs to _windowserver." >&2; exit 2; }

NAMES="com.apple.gpuarchiver com.apple.metal com.apple.metalfe nvmtl nvmtl-mesa nvmtl-pcache"   # as postinstall.py's metal-cache step
console=$(stat -f '%Su' /dev/console 2>/dev/null || true)
users=_windowserver
[ -n "$console" ] && [ "$console" != root ] && users="$users $console"

found=0
for u in $users; do
  dir=$(sudo -u "$u" getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)
  case "$dir" in */var/folders/*/C|*/var/folders/*/C/) dir="${dir%/}/" ;; *) echo "  $u: no cache folder"; continue ;; esac
  for n in $NAMES; do
    # at any depth: the top-level caches and the ones of each program, such as WindowServer's
    while IFS= read -r t; do
      [ -n "$t" ] || continue
      found=1
      if [ "$mode" = show ]; then stat -f "  $u: %Sm  %N" "$t"; else rm -rf "$t" && echo "  emptied ($u): $t"; fi
    done < <(find "$dir" -type d -name "$n" -prune -print 2>/dev/null)
  done
done
[ "$found" = 1 ] || echo "  no Metal shader cache on disk"
[ "$mode" = show ] || echo "Done. Restart now, so the caches are rebuilt for the drivers that are installed."
