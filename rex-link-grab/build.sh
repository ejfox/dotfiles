#!/bin/bash
# Builds linkgrab and installs it to ~/.local/bin. Blood has no compiler for Intel Macs, so the
# PC's Linux (computah, WSL) turns main.blood into LLVM IR and clang here makes the program.
# The compiler (v0.0.26) lives in the lab folder below; tests that touch files need clang there.
set -euo pipefail
cd "$(dirname "$0")"
lab=lab/2026-12-28-rex-link-grab-blood
ir=linkgrab-$(date +%s)
tmp=$(mktemp -d)

COPYFILE_DISABLE=1 tar --no-xattrs -czf - main.blood package.blood |
  ssh computah "wsl -- tar xzf - -C /home/ejfox/$lab/app"
ssh computah 'wsl -- bash -s' <<EOF
set -e
cd ~/$lab/app
export PATH=~/$lab/toolchain:\$PATH
blood check
blood build --emit ir --target macos-x64 -o /tmp/$ir
EOF
ssh computah "wsl -- tar czf - -C /tmp $ir" | tar xzf - -C "$tmp"
(cd "$tmp/$ir" && CC=clang JOBS=8 nice sh bootstrap.sh)
strip "$tmp/$ir/blood0"
mkdir -p ~/.local/bin
mv "$tmp/$ir/blood0" ~/.local/bin/linkgrab
echo "installed ~/.local/bin/linkgrab"
