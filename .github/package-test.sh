#!/usr/bin/env bash
# Called by projection-tools' ci/build.sh: svc/fw.sh against a fake iptables, in the unit's shell (mksh).
set -euo pipefail
EWF_SH=mksh bash native/tests/ewf_fw_test.sh
