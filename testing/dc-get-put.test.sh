#!/bin/bash
#
# tests for dc exec / dc get / dc put (funcs/node_select) without a cluster and without dc installed:
#   bash testing/dc-get-put.test.sh      # exit 0 = all ok
#
# ssh and dc-yq are replaced by fakes: every node is a local directory (its HOME), "down" is not
# reachable, "off" is an intermittent node. Needs bash, jq, tar, coreutils, diff.
#
D=$( cd "$(dirname "$0")/.." && pwd )
W=$( mktemp -d "${TMPDIR:-/tmp}/dc-get-put-test.XXXXXX" )
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/scripts" "$W/nodes/"{n1,n2,n3,down,off}

cat > "$W/bin/ssh" <<'EOF'
#!/bin/bash
while [ $# -gt 0 ] ; do case "$1" in -o) shift 2 ;; -*) shift ;; *) break ;; esac ; done
node="$1" ; shift
case "$node" in down|off) echo "ssh: connect to host $node port 22: No route to host" >&2 ; exit 255 ;; esac
cd "$W/nodes/$node" && HOME="$W/nodes/$node" exec bash -c "$*"
EOF
cat > "$W/bin/dc-yq" <<'EOF'
#!/bin/bash
case "$*" in
  *".nodes | to_entries"*) printf '%s\n' "n1|dcc|active||home" "n2|dock|active||home" "n3|sshd|active||" \
                                         "down|dc|active||" "off|dc|active|intermittently|" "p1|ping|active||" ;;
  *".config.cluster.name"*) echo test ;;
  *) echo null ;;
esac
EOF
sed -i "s#\$W#$W#g" "$W/bin/ssh"
chmod +x "$W/bin/"*
for s in dc-exec dc-get dc-put ; do
  sed -e 's#^\. /opt/dc/funcs/global#:#' -e "s#/opt/dc/funcs/#$D/funcs/#g" "$D/bin/$s" > "$W/scripts/$s"
done
run() { local s="$1" ; shift ; ( cd "$W" && PATH="$W/bin:$PATH" DC_EXEC_TIMEOUT=10 bash "$W/scripts/$s" "$@" ) ; }

fail=0
ok()  { echo "ok    $1" ; }
bad() { echo "FAIL  $1" ; fail=1 ; }
# t <name> <expected rc> <command..>: run, check the exit code, keep the output in $OUT
t() { local name="$1" exp="$2" ; shift 2 ; OUT=$( "$@" 2>&1 ) ; local rc=$?
      [ "$rc" = "$exp" ] && ok "$name (rc $rc)" || { bad "$name: rc $rc, expected $exp" ; echo "$OUT" | sed 's/^/      /' ; } ; }
has() { grep -qF -- "$2" <<< "$OUT" && ok "$1" || { bad "$1: '$2' not in output" ; echo "$OUT" | sed 's/^/      /' ; } ; }
jqt() { jq -e "$2" <<< "$OUT" >/dev/null && ok "$1" || { bad "$1: $2" ; echo "$OUT" | sed 's/^/      /' ; } ; }

# --- dc exec (regression of the shared code)
t   "exec all nodes"            1 run dc-exec 'echo hi'
has "exec: offline is shown"    "🌙 off"
has "exec: unreachable"         "❓ down"
t   "exec json"                 0 run dc-exec --json -n n1,n2 'echo j'
jqt "exec json fields"          '.kind=="exec" and .count==2 and .items[0].cmd=="echo j" and .items[1].output=="j\n" and (.items[0]|keys==["cmd","duration_s","node","output","rc","status","type"])'
t   "exec raw"                  0 run dc-exec --raw -T dock 'echo r'
has "exec raw header"           "# n2@test: echo r"
t   "exec -qq failed"           1 run dc-exec -qq -n n1 false
t   "exec ping node refused"    1 run dc-exec -n p1 echo
# exit code 255 of the command (e.g. "dc ls nodes" with a warning) is not "not reached" (1.44.2)
t   "exec rc 255 of the command" 1 run dc-exec --raw -n n1,down 'echo warn-json ; exit 255'
has "exec rc 255: output kept"  "warn-json"
has "exec rc 255: down skipped" "💡 down: not reached, skipped"
t   "exec rc 255 json"          1 run dc-exec --json -n n1,down 'exit 255'
jqt "exec rc 255 json status"   '.items[0].status=="failed" and .items[0].rc==255 and .items[1].status=="unreachable"'

# --- dc get
mkdir -p "$W/nodes/n1/conf/sub" "$W/nodes/n2/conf"
echo "a1" > "$W/nodes/n1/conf/a.yml" ; echo "b1" > "$W/nodes/n1/conf/sub/b" ; echo "a2" > "$W/nodes/n2/conf/a.yml"
t   "get file, one node without" 1 run dc-get -n n1,n2,n3 '~/conf/a.yml'
[ "$(cat "$W/dc-get/n1/a.yml")" = "a1" -a "$(cat "$W/dc-get/n2/a.yml")" = "a2" ] && ok "get: files per node" || bad "get: files per node"
has "get: not found"            "not found:"
t   "get dir to own dir"        0 run dc-get -n n1 conf out
[ -f "$W/out/n1/conf/sub/b" ] && ok "get: dir" || bad "get: dir"
rm "$W/nodes/n1/conf/sub/b"
t   "get dir again"             0 run dc-get -n n1 conf out
[ ! -e "$W/out/n1/conf/sub/b" ] && ok "get: older copy replaced" || bad "get: older copy replaced"
t   "get --full-path"           0 run dc-get --full-path -n n1 conf/a.yml out
[ -f "$W/out/n1$W/nodes/n1/conf/a.yml" ] && ok "get: full path" || bad "get: full path"
t   "get --stdout --raw"        0 run dc-get --stdout --raw -n n1,n2 conf/a.yml
has "get: stdout content"       "# n2@test: conf/a.yml"
t   "get --stdout dir"          1 run dc-get --stdout -n n1 conf
t   "get json"                  1 run dc-get --json -n n1,n3 conf/a.yml out
jqt "get json fields"           '.kind=="get" and .items[0].bytes==3 and (.items[0].target|endswith("/out/n1/a.yml")) and .items[1].status=="failed" and .items[1].target==null'
t   "get --raw without --stdout" 1 run dc-get --raw -n n1 x

# --- dc put
mkdir -p "$W/src/tpl/sub" "$W/nodes/n1/etc" "$W/nodes/n1/dst" "$W/nodes/n2/dst/tpl"
echo "new motd" > "$W/src/motd" ; echo "old motd" > "$W/nodes/n1/etc/motd"
echo "t" > "$W/src/tpl/a" ; echo "s" > "$W/src/tpl/sub/b" ; echo "stale" > "$W/nodes/n2/dst/tpl/stale"
t   "put dry-run diff"          1 run dc-put --dry-run --diff -n n1,n2 src/motd etc/motd
has "put: dry-run changed"      "ok, changed (dry-run)"
has "put: diff"                 "+new motd"
has "put: no dir without -p"    "directory not found"
[ "$(cat "$W/nodes/n1/etc/motd")" = "old motd" ] && ok "put: dry-run wrote nothing" || bad "put: dry-run wrote nothing"
t   "put -p --backup --mode"    0 run dc-put -p --backup --mode=640 -n n1,n2 src/motd etc/motd
[ "$(cat "$W/nodes/n1/etc/motd.dc-bak")" = "old motd" ] && ok "put: backup" || bad "put: backup"
[ "$(stat -c %a "$W/nodes/n2/etc/motd")" = "640" ] && ok "put: mode" || bad "put: mode"
t   "put again"                 0 run dc-put --mode=640 -n n1,n2 src/motd etc/motd
has "put: unchanged"            "ok, unchanged"
t   "put other mode"            0 run dc-put --mode=600 -n n1 src/motd etc/motd
has "put: mode change = changed" "ok, changed"
t   "put dir into dir (cp rule)" 0 run dc-put -n n1,n2 src/tpl '~/dst/'
[ -f "$W/nodes/n2/dst/tpl/sub/b" -a ! -e "$W/nodes/n2/dst/tpl/stale" ] && ok "put: dir replaced as a whole" || bad "put: dir replaced as a whole"
t   "put dir rename"            0 run dc-put -n n1 src/tpl dst/neu
[ -f "$W/nodes/n1/dst/neu/a" ] && ok "put: renamed dir" || bad "put: renamed dir"
t   "put special names"         0 run dc-put -n n1 src/motd 'dst/x|y [1]&.txt'
[ -f "$W/nodes/n1/dst/x|y [1]&.txt" ] && ok "put: special name" || bad "put: special name"
t   "put dir onto file"         1 run dc-put -n n1 src/tpl etc/motd
has "put: type mismatch"        "type mismatch"
t   "put --force json"          0 run dc-put --json --force -n n1 src/tpl dst/
jqt "put json fields"           '.kind=="put" and .items[0].change=="unchanged" and .items[0].forced==true and .items[0].dry_run==false and .items[0].target=="dst/tpl"'
t   "put --mode for dir"        1 run dc-put --mode=644 -n n1 src/tpl x
t   "put missing source"        1 run dc-put -n n1 src/nope x
ls -a "$W/nodes/n1/etc" "$W/nodes/n1/dst" | grep -q '\.dc-put\.' && bad "put: temp dir left" || ok "put: no temp dir left"

[ "$fail" = "0" ] && echo "all ok" || echo "FAILED"
exit $fail
