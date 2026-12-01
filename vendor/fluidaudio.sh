#!/bin/sh
# Clones FluidAudio at the pinned commit into FluidAudio/ and applies our patch.
set -e
cd "$(dirname "$0")"
git clone https://github.com/FluidInference/FluidAudio.git FluidAudio
# The pinned commit is on pull request 952, whose branch was deleted after its merge; GitHub keeps the request's ref.
git -C FluidAudio fetch origin refs/pull/952/head
git -C FluidAudio checkout -b bench 1f2ad03cfe2bc63fe48d99a6216799c85d6c2f63
git -C FluidAudio apply ../fluidaudio.patch
