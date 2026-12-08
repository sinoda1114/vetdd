# vetdd_private_ancestors <dir>: return 0 when <dir> and every directory above it (physical path) is
# owned by the user or root, writable by neither group nor others, and holds no Devin project setting
# (.devin, .cognition, .windsurf, .agents); else print why and return 1. judge.sh asks the same of the
# directories above devin's copy, so a test that expects the Devin judge needs such a TMPDIR. The
# access control list check is judge.sh's own (d_acl_ok).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../skills/vetdd/scripts/lib/devin-judge.sh"
vetdd_private_ancestors() {
  local dir uid n
  dir="$(cd "$1" && pwd -P)" || { printf '%s cannot be entered' "$1"; return 1; }
  uid="$(id -u)"
  while :; do
    if [ -n "$(find "$dir" -maxdepth 0 \( -perm -g+w -o -perm -o+w -o \( ! -user "$uid" ! -user 0 \) \) -print 2>/dev/null)" ]; then
      printf '%s can be written by others or is owned by another user' "$dir"; return 1
    fi
    d_acl_ok "$dir" || { printf '%s has an access control list entry that lets others add entries' "$dir"; return 1; }
    n="$(ls -A "$dir" 2>/dev/null | LC_ALL=C tr 'A-Z' 'a-z' | grep -xE '[.](devin|cognition|windsurf|agents)' | head -n 1)"
    [ -z "$n" ] || { printf '%s holds %s' "$dir" "$n"; return 1; }
    [ "$dir" != / ] || return 0
    dir="$(dirname "$dir")"
  done
}
