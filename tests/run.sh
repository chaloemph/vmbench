#!/usr/bin/env bash
# Runs every test: the Python tests for report.py (tables, metric ids, languages) hw.py (hardware.json) and xlsx.py (the Excel review sheet), and the command line tests for
# run-benchmark.sh, the vmbench entry script, the stage files, the pinned STREAM source, the get.sh installer, the release tarball build, the rounds options, the net stage, --detach / status, the setup postgres profiles, setup tools, and vmbench notify.
#   bash tests/run.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
status=0
echo "== report.py"
python3 -I -B -W error::ResourceWarning -m unittest discover -s tests || status=1
echo
echo "== run-benchmark.sh"
bash tests/test_cli.sh || status=1
echo
echo "== vmbench"
bash tests/test_vmbench.sh || status=1
echo
echo "== stages"
bash tests/test_stages.sh || status=1
echo
echo "== rounds"
bash tests/test_rounds.sh || status=1
echo
echo "== net (stub iperf3, sockperf and getent)"
bash tests/test_net.sh || status=1
echo
echo "== detach and status"
bash tests/test_detach.sh || status=1
echo
echo "== stream"
bash tests/test_stream.sh || status=1
echo
echo "== bare metal (nvme, sustain, burnin counters, hardware.txt, hardware.json)"
bash tests/test_hw.sh || status=1
echo
echo "== setup postgres profiles (stub sudo and pg_createcluster)"
bash tests/test_pgsetup.sh || status=1
echo
echo "== setup tools (stub sudo and apt-get)"
bash tests/test_setup_tools.sh || status=1
echo
echo "== notify (Telegram, stub curl)"
bash tests/test_notify.sh || status=1
echo
echo "== get.sh"
bash tests/test_get.sh || status=1
echo
echo "== release build"
bash tests/test_release.sh || status=1
echo
[ "$status" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$status"
