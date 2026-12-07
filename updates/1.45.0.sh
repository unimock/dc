#!/bin/bash
#
# update 1.45.0: logs move from ~/dc/logs to ~/.dc/logs, so that ~/dc only holds configuration
#                (e.g. for versioning ~/dc with git). the relic ~/dc/logs/dc-history.log is deleted.
#
#   - deletes ~/dc/logs/dc-history.log (no longer written since 1.45.0, dc-usage.log has the calls)
#   - sets MDE_DC_LOG_DIR=${HOME}/.dc/logs in ~/.dc/etc/config
#   - moves the content of ~/dc/logs to ~/.dc/logs and removes ~/dc/logs
#
# usage: 1.45.0.sh [-n]    -n ... dry run, only show what would change
#

dry_run=""
if [ "$1" = "-n" ] ; then
  dry_run="1"
fi

CONFIG=$HOME/.dc/etc/config
OLD=$HOME/dc/logs
NEW=$HOME/.dc/logs

run() {
  if [ "$dry_run" = "1" ] ; then
    echo "would run: $*"
  else
    "$@"
  fi
}

ret=0
if [ -f "$OLD/dc-history.log" ] ; then
  run rm -f "$OLD/dc-history.log" || ret=1
fi

if [ -f "$CONFIG" ] && grep -q '^export MDE_DC_LOG_DIR=' "$CONFIG" ; then
  if ! grep -qx 'export MDE_DC_LOG_DIR=${HOME}/.dc/logs' "$CONFIG" ; then
    run sed -i 's|^export MDE_DC_LOG_DIR=.*|export MDE_DC_LOG_DIR=${HOME}/.dc/logs|' "$CONFIG" || ret=1
  fi
fi

if [ -d "$OLD" ] ; then
  run mkdir -p "$NEW" || ret=1
  # cp -a + rm instead of mv: also works if ~/.dc/logs exists already (e.g. dc-usage.log written meanwhile)
  if [ -n "$( ls -A "$OLD" )" ] ; then
    run cp -a "$OLD/." "$NEW/" || ret=1
  fi
  [ "$ret" = "0" ] && { run rm -rf -- "$OLD" || ret=1 ; }
fi
[ "$dry_run" = "1" ] || echo "logs in <$NEW>"
exit $ret
