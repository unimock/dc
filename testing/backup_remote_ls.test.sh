#!/bin/bash
#
# tests for "dc backup remote <name> ls" (bin/dc-backup, _remote_ls) without a cluster and without dc installed:
#   bash testing/backup_remote_ls.test.sh      # exit 0 = all ok
#
# bin/dc-backup and funcs/ are copied to a temp dir (/opt/dc replaced). The remote node is the local machine:
# ssh runs the command locally, cryptsetup/mount/umount/mountpoint are fakes with state files below $W/state.
# The "disk" is $W/disk: mount moves it to <dir>, umount moves it back, so an unmounted <dir> is empty.
# dc-yq answers from T_* variables instead of the generated model.
#
D=$( cd "$(dirname "$0")/.." && pwd )
W=$( mktemp -d "${TMPDIR:-/tmp}/dc-backup-ls-test.XXXXXX" )
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/opt/funcs" "$W/opt/bin" "$W/state" "$W/target" "$W/home"
for f in "$D"/funcs/* ; do sed "s#/opt/dc#$W/opt#g" "$f" > "$W/opt/funcs/${f##*/}" ; done
sed "s#/opt/dc#$W/opt#g" "$D/bin/dc-backup" > "$W/opt/bin/dc-backup"
chmod +x "$W/opt/bin/dc-backup"

export HOME="$W/home" dc_recursive_call=1 DC_USAGE_LOG=0 MDE_DC_YAML="$W/dc.yml" MDE_DC_CONFIG_DIR="$W/config"
export T_DIR="$W/cust/wowo" T_KEY="$W/wowo.key" T_CRYPT=true T_SLEEP=0 T_MOUNT_SLEEP=0 W
S="$W/state"

cat > "$W/bin/dc-yq" <<'EOF'
#!/bin/bash
for a in "$@" ; do case "$a" in -*) ;; *) e="$a" ; break ;; esac ; done
case "$e" in
  *'has("backup")'*)        echo true ;;
  *'$known'*)               printf '%s\n' true "$T_CRYPT" n1 "$T_DIR" "0,1,7" /dev/backup/wowo wowo "$T_KEY" ;;
  *'.nodes | has('*)        echo true ;;
  *'has("nodes")'*)         echo false ;;
  *'.config.backup.target'*) echo "$W/target" ;;
  *) ;;
esac
EOF
cat > "$W/bin/dc-node" <<'EOF'
#!/bin/bash
echo ssh
EOF
cat > "$W/bin/dc-ssh-control-reset" <<'EOF'
#!/bin/bash
true
EOF
cat > "$W/bin/ssh" <<'EOF'
#!/bin/bash
shift
[[ "$*" == "ls -la "* ]] && sleep "$T_SLEEP"
exec bash -c "$*"
EOF
cat > "$W/bin/cryptsetup" <<'EOF'
#!/bin/bash
case "$1" in
  status) [ -e "$W/state/open" ] ;;
  open)   read -r p ; [ "$p" = "secret" ] || { echo "No key available with this passphrase." >&2 ; exit 2 ; }
          touch "$W/state/open" ;;
  close)  rm -f "$W/state/open" ;;
esac
EOF
cat > "$W/bin/mountpoint" <<'EOF'
#!/bin/bash
[ -e "$W/state/mounted" ]
EOF
cat > "$W/bin/mount" <<'EOF'
#!/bin/bash
[ -e "$W/state/open" ] || { echo "mount: $1: no such device" >&2 ; exit 32 ; }
rmdir "$2" && mv "$W/disk" "$2" && touch "$W/state/mounted" && sleep "$T_MOUNT_SLEEP"
EOF
cat > "$W/bin/umount" <<'EOF'
#!/bin/bash
mv "$1" "$W/disk" && mkdir "$1" && rm -f "$W/state/mounted"
EOF
chmod +x "$W"/bin/*
export PATH="$W/bin:$PATH"

fail=0
ok()  { echo "ok    $1" ; }
bad() { echo "FAIL  $1" ; fail=1 ; echo "--- out:" ; echo "$OUT" ; }
reset() {
  rm -rf "$W/cust" "$W/disk" "$S"/* ; mkdir -p "$T_DIR" "$W/disk/latest" "$W/disk/2026-12-08"
  echo secret > "$T_KEY" ; T_CRYPT=true ; T_SLEEP=0 ; T_MOUNT_SLEEP=0
}
run_ls() { OUT=$( "$W/opt/bin/dc-backup" remote wowo ls 2>&1 ) ; RC=$? ; }
listed()  { [[ "$OUT" == *latest* && "$OUT" == *2026-12-08* ]] ; }
closed()  { [ ! -e "$S/mounted" -a ! -e "$S/open" -a -d "$W/disk/latest" ] ; }
mounted() { [ -e "$S/mounted" -a -e "$S/open" -a -d "$T_DIR/latest" ] ; }
dev_open() { echo secret | cryptsetup open --type luks x wowo && mount /dev/mapper/wowo "$T_DIR" ; }

# 1. device closed: opened, listed, closed again
reset ; run_ls
[ "$RC" = 0 ] && listed && closed && [[ "$OUT" == *"opened for ls, closed afterwards"* ]] \
  && ok "closed device: listed, closed afterwards" || bad "closed device (rc $RC)"

# 2. device mounted by hand: listed, stays mounted
reset ; dev_open ; run_ls
[ "$RC" = 0 ] && listed && mounted && [[ "$OUT" == *"already mounted"* ]] \
  && ok "mounted device: listed, stays mounted" || bad "mounted device (rc $RC)"

# 3. lock held (run active), device mounted: only listed, stays mounted
reset ; dev_open
exec 7>"$W/target/.dc-backup-remote-wowo.lock" ; flock -n 7
run_ls
[ "$RC" = 0 ] && listed && mounted && [[ "$OUT" == *"is running, crypt device is mounted"* ]] \
  && ok "lock held, mounted: listed, stays mounted" || bad "lock held, mounted (rc $RC)"

# 3b. lock held, device not mounted: nothing opened, rc 1
reset ; run_ls
[ "$RC" = 1 ] && closed && ! listed && [[ "$OUT" == *"is running"*"nothing listed"* ]] \
  && ok "lock held, not mounted: nothing opened, rc 1" || bad "lock held, not mounted (rc $RC)"
exec 7>&-

# 3c. ls holds the lock: a run started meanwhile is refused
reset ; T_SLEEP=2
"$W/opt/bin/dc-backup" remote wowo ls >/dev/null 2>&1 &
for i in $(seq 50) ; do [ -e "$S/mounted" ] && break ; sleep 0.1 ; done
OUT=$( "$W/opt/bin/dc-backup" remote wowo run 2>&1 ) ; RC=$?
wait
[ "$RC" = 1 ] && [[ "$OUT" == *"another remote copy <wowo> is running"* ]] && closed \
  && ok "run during ls: refused, closed afterwards" || bad "run during ls (rc $RC)"

# 4. wrong or missing keyfile: ❌, rc 1, nothing mounted
reset ; echo wrong > "$T_KEY" ; run_ls
[ "$RC" = 1 ] && closed && ! listed && [[ "$OUT" == *"❌ open/mount"* ]] \
  && ok "wrong keyfile: ❌ rc 1, closed" || bad "wrong keyfile (rc $RC)"
reset ; rm -f "$T_KEY" ; run_ls
[ "$RC" = 1 ] && closed && [[ "$OUT" == *"❌"*"not readable"* ]] \
  && ok "missing keyfile: ❌ rc 1, closed" || bad "missing keyfile (rc $RC)"

# 5. abort during ls (TERM; Ctrl-C uses the same trap): closed afterwards
reset ; T_SLEEP=2
"$W/opt/bin/dc-backup" remote wowo ls > "$W/out5" 2>&1 &
pid=$!
for i in $(seq 50) ; do [ -e "$S/mounted" ] && break ; sleep 0.1 ; done
kill -TERM $pid ; wait $pid ; RC=$? ; OUT=$( cat "$W/out5" )
[ "$RC" = 130 ] && closed && [[ "$OUT" == *"(aborted)"* ]] \
  && ok "abort during ls: closed afterwards" || bad "abort during ls (rc $RC)"

# 5b. abort while the device is being opened (mounted, but _crypt_open not yet returned): closed afterwards
for cmd in ls run ; do
  reset ; T_MOUNT_SLEEP=2
  "$W/opt/bin/dc-backup" remote wowo $cmd > "$W/out5" 2>&1 &
  pid=$!
  for i in $(seq 50) ; do [ -e "$S/mounted" ] && break ; sleep 0.1 ; done
  kill -TERM $pid ; wait $pid ; RC=$? ; OUT=$( cat "$W/out5" )
  [ "$RC" = 130 ] && closed && ok "abort while opening ($cmd): closed afterwards" || bad "abort while opening ($cmd) (rc $RC)"
done

# 6. remote without crypt: plain ls -la, nothing opened
reset ; T_CRYPT=false ; touch "$T_DIR/plain" ; run_ls
[ "$RC" = 0 ] && [[ "$OUT" == *plain* ]] && [[ "$OUT" != *crypt* ]] && closed \
  && ok "without crypt: unchanged" || bad "without crypt (rc $RC)"

exit $fail
