#!/bin/bash
#
# tests for funcs/change_hook (dc_change) without a cluster and without dc installed:
#   bash testing/change_hook.test.sh      # exit 0 = all ok
#
D=$( cd "$(dirname "$0")/.." && pwd )
W=$( mktemp -d "${TMPDIR:-/tmp}/dc-change-hook-test.XXXXXX" )
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/dc"
. "$D/funcs/change_hook"

fail=0
ok()  { echo "ok    $1" ; }
bad() { echo "FAIL  $1" ; fail=1 ; }

cat > "$W/hook" <<EOF
#!/bin/bash
{ echo "pwd=\$PWD" ; printf 'arg=%s\n' "\$@" ; } > "$W/called"
exit \${HOOK_RC:-0}
EOF
chmod +x "$W/hook"
export MDE_DC_DIR="$W/dc"

# 1. no hook set: nothing happens
MDE_DC_CHANGE_HOOK= dc_change "x" /a ; rc=$?
[ "$rc" = "0" -a ! -e "$W/called" ] && ok "no hook: rc 0, nothing called" || bad "no hook"

# 2. hook gets description and paths, runs in MDE_DC_DIR, no output on stdout
out=$( MDE_DC_CHANGE_HOOK="$W/hook" dc_change "dc image update app1 img:1.2" "/x/a b.yml" /x/c 2>/dev/null ) ; rc=$?
exp=$( printf '%s\n' "pwd=$W/dc" "arg=dc image update app1 img:1.2" "arg=/x/a b.yml" "arg=/x/c" )
[ "$rc" = "0" -a -z "$out" -a "$(cat "$W/called" 2>/dev/null)" = "$exp" ] && ok "hook called with description and paths" || bad "hook args: $(cat "$W/called" 2>/dev/null)"

# 3. failing hook: dc_change still returns 0, hint on stderr
err=$( HOOK_RC=3 MDE_DC_CHANGE_HOOK="$W/hook" dc_change "desc" /x 2>&1 >/dev/null ) ; rc=$?
[ "$rc" = "0" ] && [[ "$err" == *"failed (rc=3)"* ]] && ok "failing hook: rc 0 and hint" || bad "failing hook: rc=$rc err=$err"

# 4. hook not executable: hint, not called
rm -f "$W/called"
err=$( MDE_DC_CHANGE_HOOK="$W/missing" dc_change "desc" /x 2>&1 ) ; rc=$?
[ "$rc" = "0" -a ! -e "$W/called" ] && [[ "$err" == *"not executable"* ]] && ok "missing hook: hint, not called" || bad "missing hook: rc=$rc err=$err"

exit $fail
