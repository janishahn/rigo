#!/bin/sh
# Clones FluidAudio at the pinned release into FluidAudio/ and applies our patch.
set -e
cd "$(dirname "$0")"
git clone --depth 1 --branch v0.17.2 https://github.com/FluidInference/FluidAudio.git FluidAudio
git -C FluidAudio apply ../fluidaudio.patch
