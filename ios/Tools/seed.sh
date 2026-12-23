#!/bin/zsh
# seed.sh <folder of pictures> <simulator udid>
# Makes the test library from the pictures and adds it to a booted simulator.
set -e
[[ $# == 2 ]] || { echo "usage: Tools/seed.sh <pictures> <udid>"; exit 1; }
here=${0:A:h}; build=${POCKET_BUILD:-$here/../local.nosync}; mkdir -p $build
xcrun swiftc -O -swift-version 5 $here/make-seed.swift -o $build/make-seed
$build/make-seed $1 $build/seed
cd $build/seed
print -l *.jpg *.png | xargs -n 60 xcrun simctl addmedia $2
