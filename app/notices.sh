#!/bin/sh
# Writes the app's THIRD-PARTY-NOTICES.md: the repository's, followed by the licence texts that notices.xcfilelist
# lists, from FluidAudio, the package checkouts and CohereTranscribe. The app's "Notices" build phase runs it.
set -eu
{
    first=1
    while IFS= read -r file || [ -n "$file" ]; do
        if [ $first = 1 ]; then
            cat "$file"
            first=0
            continue
        fi
        printf '\n### %s\n\n~~~~\n' "$(echo "$file" | sed -E 's#.*/(checkouts|vendor|Sources)/##')"
        cat "$file"
        printf '\n~~~~\n'
    done <"$SCRIPT_INPUT_FILE_LIST_0"
} >"$SCRIPT_OUTPUT_FILE_0"
