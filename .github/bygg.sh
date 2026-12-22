#!/bin/bash
# Det som byggjobben har gemensamt.
set -euo pipefail

# Har den andra datorn redan lagt upp resultatet för den här commiten på grenen $1?
redan() { gh api "repos/$GITHUB_REPOSITORY/commits/$1" --jq .commit.message 2>/dev/null | grep -q "$GITHUB_SHA"; }

case "$1" in
  forst)
    if redan "$2"; then echo "Redan klart på den andra datorn."; echo "kor=nej" >> "$GITHUB_OUTPUT"
    else echo "kor=ja" >> "$GITHUB_OUTPUT"; fi ;;
  forbered)
    X=$(ls -d /Applications/Xcode_26*.app 2>/dev/null | sort -V | tail -1)
    if [ -z "$X" ]; then ls -d /Applications/Xcode*; exit 1; fi
    sudo xcode-select -s "$X"
    xcodebuild -version
    # Färdigt program i stället för brew, som tog sex minuter. Kontrollsumman låser versionen.
    curl -fsSL --retry 3 -o /tmp/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
    echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  /tmp/xcodegen.zip" | shasum -a 256 -c -
    unzip -q /tmp/xcodegen.zip -d /tmp
    /tmp/xcodegen/bin/xcodegen generate ;;
  logg)
    shift
    for f in "$@"; do
      if [ -f "$f.log" ]; then
        { grep -E "error:|warning:|failed|passed|\*\* " "$f.log" | sort -u | head -120; tail -60 "$f.log"; } > "ut/$f.txt" || true
      fi
    done ;;
  lagg)
    if redan "$2"; then echo "Den andra datorn hann före."; exit 0; fi
    cd ut
    git init -q -b "$2"
    git add -Af
    git -c user.name=bygge -c user.email=bygge@localhost commit -qm "v$GITHUB_RUN_NUMBER $GITHUB_SHA"
    git push -qf "https://x-access-token:$GH_TOKEN@github.com/$GITHUB_REPOSITORY.git" "$2"
    # Allt klart: släpp de delar som fortfarande väntar på en Mac, annars räknas bygget som misslyckat.
    if redan app && redan bygglogg; then
      gh api -X POST "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/cancel" >/dev/null || true
    fi ;;
esac
