#!/bin/bash
#
# tests for _dc_app_ensure_dirs (funcs/app_funcs, used by dc app up|rmup|data mount|push) without a cluster
# and without dc installed:
#   bash testing/app_ensure_dirs.test.sh      # exit 0 = all ok
#
# The node is the local machine: ssh is a function that runs the command like a remote shell would,
# the volume roots are below a temp dir, chown is a fake that only logs its arguments,
# _dc_app_yq answers from T_* variables instead of the generated model.
#
D=$( cd "$(dirname "$0")/.." && pwd )
W=$( mktemp -d "${TMPDIR:-/tmp}/dc-ensure-dirs-test.XXXXXX" )
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin"
. "$D/funcs/app_funcs"

cat > "$W/bin/chown" <<EOF
#!/bin/bash
echo "\$*" >> "$W/chown.log"
EOF
chmod +x "$W/bin/chown"
export PATH="$W/bin:$PATH"

ssh() { shift ; eval "$*" ; }      # ssh <node> <cmd..>: joined and parsed again like on the remote side

# model of the test app: T_SOURCES (bind sources, one per line), T_LOGIN, T_IGNORE, T_ORIG
_dc_app_yq() {
  case "$2" in
    *ignore_volume_check*) echo "${T_IGNORE:-null}" ;;
    *login_user*)          echo "${T_LOGIN}" ;;
    *orig_compose_name*)   echo "${T_ORIG}" ;;
    *volumes*)             [ -n "$T_SOURCES" ] && printf '%s\n' $T_SOURCES ;;
    *)                     echo null ;;
  esac
}

V="$W/Volumes"
export MDE_DC_VOL_Apps=$V/Apps MDE_DC_VOL_Data=$V/Data MDE_DC_VOL_Cache=$V/Cache MDE_DC_VOL_Logs=$V/Logs
export MDE_DC_VOL_N_CFG=cfg MDE_DC_VOL_N_VAR=var

fail=0
ok()  { echo "ok    $1" ; }
bad() { echo "FAIL  $1" ; fail=1 ; }
reset() { rm -rf "$V" "$W/chown.log" ; mkdir -p "$V"/{Apps,Data,Cache,Logs} ; touch "$W/chown.log" ; T_LOGIN= T_IGNORE= T_ORIG= T_SOURCES= ; }
# t <name> <expected chown.log> <expected rc>
t() {
  local log ; log=$( cat "$W/chown.log" )
  if [ "$RC" = "$3" -a "$log" = "$2" ] ; then ok "$1" ; else
    bad "$1 (rc $RC, want $3)" ; echo "--- chown.log:" ; echo "$log" ; echo "--- want:" ; echo "$2" ; echo "--- out:" ; echo "$OUT"
  fi
}
exists() { local d ; for d in "$@" ; do [ -d "$d" ] || { bad "missing dir <$d>" ; return 1 ; } ; done ; }
absent() { local d ; for d in "$@" ; do [ ! -e "$d" ] || { bad "unexpected <$d>" ; return 1 ; } ; done ; }

# 1. login_user: Data/<app>, Data/<app>/sub, Cache/<app> created, each new dir chowned (first missing one below <root>/<app>)
reset
T_LOGIN="65534:65534"
T_SOURCES="$V/Apps/t1/var $V/Data/t1 $V/Data/t1/sub $V/Cache/t1"
OUT=$( _dc_app_ensure_dirs t1 n1 ) ; RC=$?
t "login_user: Apps/Data/Cache created and chowned" "$( printf '%s\n' \
  "-R 65534:65534 $V/Apps/t1/cfg" "-R 65534:65534 $V/Apps/t1/var" \
  "-R 65534:65534 $V/Cache/t1" "-R 65534:65534 $V/Data/t1" "-R 65534:65534 $V/Data/t1/sub" )" 0
exists "$V/Data/t1/sub" "$V/Cache/t1" "$V/Apps/t1/cfg" "$V/Apps/t1/var"
[[ "$OUT" == *"📁 [t1@n1] created <$V/Data/t1/sub> owner <65534:65534>"* ]] && ok "output per dir" || bad "output per dir: $OUT"

# 2. existing dirs are never touched (second run, and an existing Data/<app> with a new sub dir)
: > "$W/chown.log"
OUT=$( _dc_app_ensure_dirs t1 n1 ) ; RC=$?
t "second run: nothing created, no chown" "" 0
[ -z "$OUT" ] && ok "second run: no output" || bad "second run output: $OUT"
reset
T_LOGIN="65534"
mkdir -p "$V/Data/t2" "$V/Apps/t2/cfg" "$V/Apps/t2/var"
T_SOURCES="$V/Data/t2/a/b"
OUT=$( _dc_app_ensure_dirs t2 n1 ) ; RC=$?
t "existing Data/<app>: chown only the new sub tree" "-R 65534 $V/Data/t2/a" 0
exists "$V/Data/t2/a/b"

# 3. only Data/<app>/sub, Data/<app> missing: <root>/<app> itself is created without chown (like Apps before)
reset
T_LOGIN="65534:65534"
mkdir -p "$V/Apps/t3/cfg" "$V/Apps/t3/var"
T_SOURCES="$V/Data/t3/sub"
OUT=$( _dc_app_ensure_dirs t3 n1 ) ; RC=$?
t "Data/<app>/sub only: chown of sub" "-R 65534:65534 $V/Data/t3/sub" 0

# 4. without login_user: created, no chown; non numeric: hint, no chown
reset
T_SOURCES="$V/Data/t4 $V/Logs/t4/x"
OUT=$( _dc_app_ensure_dirs t4 n1 ) ; RC=$?
t "no login_user: created, no chown" "" 0
exists "$V/Data/t4" "$V/Logs/t4/x" "$V/Apps/t4/cfg"
reset
T_LOGIN="nobody" T_SOURCES="$V/Data/t4"
OUT=$( _dc_app_ensure_dirs t4 n1 ) ; RC=$?
t "non numeric login_user: no chown" "" 0
[[ "$OUT" == *"💡 [t4@n1] login_user <nobody> not numeric"* ]] && ok "non numeric: hint" || bad "non numeric hint: $OUT"
exists "$V/Data/t4"

# 5. ignore_volume_check: nothing created
reset
T_IGNORE=true T_LOGIN="65534" T_SOURCES="$V/Data/t5"
OUT=$( _dc_app_ensure_dirs t5 n1 ) ; RC=$?
t "ignore_volume_check: nothing" "" 0
absent "$V/Data/t5" "$V/Apps/t5"

# 6. sources outside the roots / of other apps are not created
reset
T_LOGIN="65534" T_SOURCES="$W/srv/x $V/Data/other $V/Data/t6x $V/Data"
OUT=$( _dc_app_ensure_dirs t6 n1 ) ; RC=$?
t "outside sources: only Apps cfg/var" "$( printf '%s\n' "-R 65534 $V/Apps/t6/cfg" "-R 65534 $V/Apps/t6/var" )" 0
absent "$W/srv" "$V/Data/other" "$V/Data/t6x"

# 7. original compose project name (${DC_VOL_*} from COMPOSE_PROJECT_NAME) counts as well
reset
T_LOGIN="65534" T_ORIG="orig7"
mkdir -p "$V/Apps/t7/cfg" "$V/Apps/t7/var"
T_SOURCES="$V/Data/orig7 $V/Apps/orig7/var"
OUT=$( _dc_app_ensure_dirs t7 n1 ) ; RC=$?
t "orig compose name: created and chowned" "$( printf '%s\n' "-R 65534 $V/Apps/orig7/var" "-R 65534 $V/Data/orig7" )" 0

# 8. unset volume root (e.g. MDE_DC_VOL_Cache empty): /<app> is not created
reset
T_LOGIN="65534" T_SOURCES="/t8"
OUT=$( MDE_DC_VOL_Cache= _dc_app_ensure_dirs t8 n1 ) ; RC=$?
t "empty volume root: /<app> not created" "$( printf '%s\n' "-R 65534 $V/Apps/t8/cfg" "-R 65534 $V/Apps/t8/var" )" 0
absent "/t8"

# 9. error on the node (mkdir fails): rc 1 and message
reset
T_SOURCES="$V/Data/t9"
chmod 555 "$V/Data"
OUT=$( _dc_app_ensure_dirs t9 n1 2>/dev/null ) ; RC=$?
chmod 755 "$V/Data"
if [ "$(id -u)" = "0" ] ; then ok "mkdir error: skipped as root" ; else
  [ "$RC" = "1" ] && [[ "$OUT" == *"❌ [t9@n1] creating volume dirs below"* ]] && ok "mkdir error: rc 1, message" || bad "mkdir error: rc $RC $OUT"
fi

[ "$fail" = "0" ] && echo "all ok" || echo "FAILED"
exit $fail
