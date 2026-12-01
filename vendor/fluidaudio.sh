#!/bin/sh
# Clones FluidAudio at the pinned release into FluidAudio/ and applies our patch.
set -e
cd "$(dirname "$0")"
git clone https://github.com/FluidInference/FluidAudio.git FluidAudio
git -C FluidAudio checkout -b bench v0.17.2
git -C FluidAudio apply ../fluidaudio.patch
