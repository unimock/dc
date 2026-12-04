#!/bin/bash
#
# unit tests for funcs/image_funcs (no dc installation needed):
#   bash testing/image_funcs.test.sh     # exit 0 = all ok
#
. "$(dirname "$0")/../funcs/image_funcs"

fail=0
t_split() {   # <ref> <expected name> <expected tag>
  dc_image_split "$1"
  if [ "$DC_IMG_NAME" = "$2" -a "$DC_IMG_TAG" = "$3" ] ; then
    echo "ok    $1"
  else
    echo "FAIL  $1 -> <$DC_IMG_NAME> <$DC_IMG_TAG>, expected <$2> <$3>" ; fail=1
  fi
}
t_local() {   # <name> <0|1 expected rc>
  dc_image_local_registry "$1" ; rc=$?
  if [ "$rc" = "$2" ] ; then echo "ok    local_registry $1 = $rc"
  else echo "FAIL  local_registry $1 = $rc, expected $2" ; fail=1 ; fi
}

t_split 127.0.0.1:5000/sites/x:1.0.7            127.0.0.1:5000/sites/x  1.0.7
t_split 127.0.0.1:5000/sites/x                  127.0.0.1:5000/sites/x  latest
t_split traefik:v3.7.20                         traefik                 v3.7.20
t_split traefik                                 traefik                 latest
t_split job-robot:1.0.0                         job-robot               1.0.0
t_split ghcr.io/a/b:v2                          ghcr.io/a/b             v2
t_split ghcr.io/gethomepage/homepage:v2.9.1     ghcr.io/gethomepage/homepage v2.9.1
t_split eclipse-mosquitto:2.1.4-alpine          eclipse-mosquitto       2.1.4-alpine
t_split x@sha256:abc                            x                       sha256:abc
t_split x:1.0@sha256:abc                        x                       sha256:abc
t_split reg:5000/x@sha256:abc                   reg:5000/x              sha256:abc
t_split reg:5000/x:1.0@sha256:abc               reg:5000/x              sha256:abc

t_local 127.0.0.1:5000/sites/x 0
t_local localhost:5000/x       0
t_local 127.0.0.1/x            0
t_local traefik                1
t_local ghcr.io/a/b            1
t_local 127.0.0.10:5000/x      1

[ "$fail" = "0" ] && echo "all ok" || echo "FAILED"
exit $fail
