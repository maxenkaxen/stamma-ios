#!/bin/bash
# Det som byggjobben har gemensamt.
set -euo pipefail

# Har en annan Mac redan lagt upp resultatet för den här commiten på grenen $1?
redan() { gh api "repos/$GITHUB_REPOSITORY/commits/$1" --jq .commit.message 2>/dev/null | grep -q "$GITHUB_SHA"; }

case "$1" in
  plan)
    if redan app && redan bygglogg; then echo "Allt är redan klart."; echo "kor=nej" >> "$GITHUB_OUTPUT"; exit 0; fi
    echo "kor=ja" >> "$GITHUB_OUTPUT"
    # Är en annan Mac redan igång, eller är appen klar? Då är testerna det som saknas.
    N=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/jobs?per_page=50" --jq '[.jobs[] | select(.status == "in_progress")] | length' || echo 1)
    if [ "$N" -gt 1 ] || redan app; then B=test; else B=app; fi
    echo "borja=$B" >> "$GITHUB_OUTPUT"; echo "Börjar med $B" ;;
  app)
    if redan app; then echo "Appen är redan klar."; exit 0; fi
    rm -rf Payload ut; mkdir -p Payload ut
    # shellcheck disable=SC2086
    if xcodebuild build -project Stamma.xcodeproj -scheme Stamma -configuration Release -destination 'generic/platform=iOS' -derivedDataPath build CURRENT_PROJECT_VERSION="$GITHUB_RUN_NUMBER" $SNABBT | tee bygg.log | tail -40; then
      cp -R build/Build/Products/Release-iphoneos/Stamma.app Payload/
      zip -qry ut/Stamma.ipa Payload
      bash "$0" lagg app
    else
      bash "$0" logg bygg
      bash "$0" lagg appfel
      exit 1
    fi ;;
  forst)
    if redan "$2"; then echo "Redan klart på en annan Mac."; echo "kor=nej" >> "$GITHUB_OUTPUT"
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
    if redan "$2"; then echo "En annan Mac hann före."; exit 0; fi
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
