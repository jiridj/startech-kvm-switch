#!/bin/bash
# Double-click / Stream Deck "Open" entrypoint.
# Opens briefly in Terminal, runs the switch, then exits.
cd "$(dirname "$0")"
./kvm-switch.sh --wait
exit 0
