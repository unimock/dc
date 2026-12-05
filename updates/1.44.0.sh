#!/bin/bash
#
# update 1.44.0: batch logs move from ~/dc/logs/<batch>/ to ~/dc/logs/batch/<batch>/,
#                the trace from ~/dc/logs/<batch>/trace.jsonl to ~/dc/logs/batch/<batch>-trace.jsonl
#
#   a directory below ~/dc/logs counts as batch log directory if ~/dc/batch/<name>.list exists or if it
#   contains trace.jsonl or report. other directories are left alone. if the target already exists
#   (a batch ran with 1.44.0 already), the old directory is only reported, not moved.
#
# usage: 1.44.0.sh [-n]    -n ... dry run, only show what would change
#

dry_run=""
if [ "$1" = "-n" ] ; then
  dry_run="1"
fi

if [ "$MDE_DC_LOG_DIR" = "" -a -f $HOME/.dc/etc/config ] ; then
  . $HOME/.dc/etc/config
fi
if [ ! -d "$MDE_DC_LOG_DIR" ] ; then
  echo "no log dir <$MDE_DC_LOG_DIR>, nothing to do"
  exit 0
fi

base=$MDE_DC_LOG_DIR/batch
ret=0
for d in "$MDE_DC_LOG_DIR"/*/ ; do
  [ -d "$d" ] || continue
  d=${d%/}
  name=${d##*/}
  [ "$name" = "batch" ] && continue
  if [ ! -f "${MDE_DC_BATCH_DIR:-$HOME/dc/batch}/$name.list" -a ! -f "$d/trace.jsonl" -a ! -f "$d/report" ] ; then
    echo "unchanged (no batch log dir): $d"
    continue
  fi
  if [ -e "$base/$name" ] ; then
    echo "skipped (target exists): $d -> $base/$name"
    continue
  fi
  if [ "$dry_run" = "1" ] ; then
    echo "would move: $d -> $base/$name"
    [ -f "$d/trace.jsonl" ] && echo "would move: $d/trace.jsonl -> $base/$name-trace.jsonl"
    continue
  fi
  mkdir -p "$base" || { ret=1 ; continue ; }
  if [ -f "$d/trace.jsonl" ] ; then
    mv "$d/trace.jsonl" "$base/$name-trace.jsonl" || { ret=1 ; continue ; }
  fi
  mv "$d" "$base/$name" && echo "moved: $d -> $base/$name" || ret=1
done
exit $ret
