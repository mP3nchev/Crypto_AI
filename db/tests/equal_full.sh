#!/usr/bin/env bash
# The same comparison over the whole period: 240 scans, 720 monitor slots and the drain. Takes about 6 minutes.
FULL=yes exec bash "$(dirname "$0")/equal.sh"
