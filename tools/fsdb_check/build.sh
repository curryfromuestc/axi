#!/usr/bin/env bash
# Build the offline AXI FSDB checker against the Verdi FsdbReader library.
# Run `source /home/public/eda.rc` first so VERDI_HOME is set.
set -euo pipefail

: "${VERDI_HOME:?source /home/public/eda.rc first so VERDI_HOME is set}"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# NOTE: this Verdi O-2018.09-SP2 install ships a broken FsdbReader_pure: its
# ffrOpen*/ffrOpen3 fail at runtime with "Failed to open the FSDB-gate file." on
# a perfectly valid, freshly-finalized verilog FSDB (the bundled read_verilog
# example fails identically). The non-pure $VERDI_HOME/share/FsdbReader opens the
# same file with every open API, so we link that one. It pulls in zlib, hence -lz.
FR="$VERDI_HOME/share/FsdbReader"

g++ -O2 -fpermissive -o "$HERE/fsdb_axi_check" "$HERE/fsdb_axi_check.cpp" \
    -I"$FR" \
    -L"$FR/linux64" -lnffr -lnsys -lz \
    -Wl,-rpath,"$FR/linux64"

echo "built: $HERE/fsdb_axi_check"

# Runtime note:
#   The binary runs on the host directly (host glibc is newer than the proot
#   compat env, so the snps-centos7 wrapper is NOT usable for a host-compiled
#   binary -- it would fail with GLIBC/GLIBCXX version errors):
#       ./tools/fsdb_check/fsdb_axi_check fsdb/RTL.fsdb
