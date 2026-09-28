#!/bin/sh
# Clones FluidAudio at the pinned commit into FluidAudio/ and applies our patch.
set -e
cd "$(dirname "$0")"
git clone https://github.com/FluidInference/FluidAudio.git FluidAudio
git -C FluidAudio checkout -b bench 1f2ad03cfe2bc63fe48d99a6216799c85d6c2f63
git -C FluidAudio apply ../fluidaudio.patch
