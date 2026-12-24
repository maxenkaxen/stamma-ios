#!/bin/bash
set -euo pipefail
SNABBT="CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf ONLY_ACTIVE_ARCH=YES"
mkdir -p ut logg vyer
fel() { { grep "FELSÖK" "$1" | cut -c1-900 | head -80; grep -E -A40 "FELSÖK" "$1" | head -120; grep -E "error:|warning:|failed|passed|\*\* " "$1" | sort -u | head -150; tail -60 "$1"; } > "$2" || true; }
# Tester och bilder tar det mesta av gratistiden, så de körs bara när commiten säger [bilder].
bilder() { git log -1 --format=%B | grep -qE '\[(bilder|prov|bara [A-Za-z ]+)\]'; }
# [bara testCamera testX] kör bara de vyproven och filmar dem.
utvalda() { git log -1 --format=%B | grep -oE '\[bara [A-Za-z ]+\]' | head -1 | tr -d '[]' | cut -c6- || true; }
# [prov] kör testerna men hoppar över bilderna av varje vy och filmen.
# [spana] sparar vad systemet och appens huvudtråd gör medan den startar, och hoppar över enhetstesterna.
spana() { git log -1 --format=%B | grep -q '\[spana\]'; }
bara_prov() { git log -1 --format=%B | grep -q '\[prov\]'; }

# [ikon] byter ikonens bilder i den färdiga appen med samma program som datorn använder, och tittar på hemskärmen.
ikonprov() {
  git log -1 --format=%B | grep -q '\[ikon\]' || return 0
  local id="$1" app=build/Build/Products/Debug-iphonesimulator/Stamma.app
  python3 -m pip install -q --user --break-system-packages pillow numpy 2>&1 | tail -1 || python3 -m pip install -q --user pillow numpy | tail -1
  python3 verktyg/ikonbyte.py visa $app/Assets.car
  python3 - <<'P'
from PIL import Image, ImageDraw
for name, back, line in (('ljus', (255, 105, 180), (0, 0, 255)), ('mork', (0, 90, 40), (255, 255, 0))):
    im = Image.new('RGB', (1024, 1024), back); d = ImageDraw.Draw(im); d.line((0, 0, 1023, 700), fill=line, width=120); d.ellipse((560, 60, 960, 460), outline=line, width=40); im.save(f'/tmp/{name}.png')
P
  python3 - <<'P'
import sys; sys.path.insert(0, 'verktyg'); import ikonbyte as b
from PIL import Image
raw = Image.open('/tmp/ljus.png').convert('RGBA').tobytes('raw', 'BGRA')[:341 * 4096]
open('/tmp/ra', 'wb').write(raw)
for most in (1 << 22, 1 << 20, 1 << 19, 1 << 18, 1 << 16, 1 << 14): open(f'/tmp/pack-{most}', 'wb').write(b.pack(raw, 4096, most))
P
  xcrun --sdk macosx swiftc -o /tmp/packning .circleci/packning.swift && /tmp/packning /tmp/ra /tmp/pack-*
  python3 verktyg/ikonbyte.py byt $app/Assets.car /tmp/ljus.png /tmp/mork.png
  xcrun assetutil --info $app/Assets.car | grep -E '"(Name|Appearance|Encoding|Compression|PixelWidth|SizeOnDisk)"' | paste -sd' ' - || true
  xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios26.0-simulator -o /tmp/ikon .circleci/ikon.swift && xcrun simctl spawn "$id" /tmp/ikon "$PWD/$app" "$PWD/vyer"
  xcrun simctl uninstall "$id" se.stamma.app || true
  xcrun simctl install "$id" $app
  for mode in light dark; do
    xcrun simctl ui "$id" appearance $mode; sleep 5
    xcrun simctl io "$id" screenshot "vyer/ikon-$mode.png"
  done
  xcrun simctl ui "$id" appearance light
}

case "$1" in
  forbered)
    xcodebuild -version
    curl -fsSL --retry 3 -o /tmp/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
    echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  /tmp/xcodegen.zip" | shasum -a 256 -c -
    unzip -q /tmp/xcodegen.zip -d /tmp
    /tmp/xcodegen/bin/xcodegen generate ;;
  app)
    mkdir -p Payload
    # shellcheck disable=SC2086
    if xcodebuild build -project Stamma.xcodeproj -scheme Stamma -configuration Release -destination 'generic/platform=iOS' -derivedDataPath build CURRENT_PROJECT_VERSION="15.$CIRCLE_BUILD_NUM" $SNABBT > bygg.log 2>&1; then
      tail -5 bygg.log
      cp -R build/Build/Products/Release-iphoneos/Stamma.app Payload/
      # Appen, widgetarna och dela-knappen delar en mapp. Signera inifrån och ut, så att Sideloadly ser vad de behöver.
      for del in Payload/Stamma.app/PlugIns/*.appex Payload/Stamma.app; do
        codesign --force --sign - --entitlements verktyg/rattigheter/delad-mapp.plist --generate-entitlement-der "$del"
        codesign -d --entitlements - "$del" 2>/dev/null | grep -aq group.se.stamma.app || { echo "Rättigheten saknas i $del"; exit 1; }
      done
      zip -qry ut/Stamma.ipa Payload
      git rev-parse HEAD > ut/version.txt
    else
      grep -E "error:" bygg.log | sort -u | head -60 || tail -60 bygg.log
      exit 1
    fi ;;
  ikon)
    # Maxs egen ikon, ljus och mörk. Bilderna och resultatet är krypterade, och utan nyckeln hoppas det över.
    if [ -z "${IKON_NYCKEL:-}" ]; then echo "Ingen nyckel, hoppar över."; exit 0; fi
    rm -rf /tmp/ikon; mkdir -p /tmp/ikon/ut; cp -R App/Assets.xcassets /tmp/ikon/
    openssl enc -d -aes-256-cbc -pbkdf2 -iter 300000 -pass env:IKON_NYCKEL -in .circleci/ikon.enc | tar -xf - -C /tmp/ikon/Assets.xcassets/AppIcon.appiconset
    rm -f /tmp/ikon/Assets.xcassets/AppIcon.appiconset/ikon.png
    cat > /tmp/ikon/Assets.xcassets/AppIcon.appiconset/Contents.json <<'J'
{"images": [{"filename": "ljus.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"},
{"appearances": [{"appearance": "luminosity", "value": "dark"}], "filename": "mork.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
"info": {"author": "xcode", "version": 1}}
J
    xcrun actool /tmp/ikon/Assets.xcassets --compile /tmp/ikon/ut --app-icon AppIcon --output-partial-info-plist /tmp/ikon/ut/del.plist \
      --platform iphoneos --minimum-deployment-target 26.0 --target-device iphone --compress-pngs > /tmp/ikon/logg.txt || { tail -20 /tmp/ikon/logg.txt; exit 0; }
    ls -l /tmp/ikon/ut
    tar -C /tmp/ikon/ut -cf - . | openssl enc -aes-256-cbc -pbkdf2 -iter 300000 -salt -pass env:IKON_NYCKEL -out ut/ikon.enc ;;
  test)
    bilder || exit 0
    ID=$(xcrun simctl list devices available -j | jq -er '[.devices | to_entries[] | select(.key | contains(".iOS-26-")) | .value[] | select(.name | startswith("iPhone"))] | ((map(select(.name == "iPhone 17 Pro")) | last) // last) | .udid')
    echo "$ID" > simulator
    defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
    # Bara provbygget får prata http med den egna datorn, så att nätkoden kan provas. Appen för telefonen är redan byggd.
    /usr/libexec/PlistBuddy -c 'Add :NSAppTransportSecurity dict' -c 'Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true' Info.plist
    xcrun simctl boot "$ID" || true
    VILKA=StammaTests; if spana; then VILKA=StammaTests/QuickSumTests; fi
    # shellcheck disable=SC2086
    xcodebuild test -project Stamma.xcodeproj -scheme Stamma -destination "id=$ID" -only-testing:$VILKA -parallel-testing-enabled NO -derivedDataPath build $SNABBT > test.log 2>&1 || touch testfel
    grep -E "error:|\*\* |Executed" test.log | sort -u | tail -40 || true
    # Utan app i simulatorn finns det inget att ta bilder av.
    [ -d build/Build/Products/Debug-iphonesimulator/Stamma.app ] ;;
  bilder)
    bilder || exit 0
    ID=$(cat simulator)
    xcrun simctl install "$ID" build/Build/Products/Debug-iphonesimulator/Stamma.app
    xcrun simctl status_bar "$ID" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 || true
    ta() {
      xcrun simctl terminate "$ID" se.stamma.app 2>/dev/null || true
      xcrun simctl launch "$ID" se.stamma.app -demo -vy "$2" "${@:3}"
      sleep 7
      xcrun simctl io "$ID" screenshot "vyer/$1.png" || true
    }
    URVAL="$(utvalda)"
    if [ -n "$URVAL" ]; then
      BARA=""; for prov in $URVAL; do BARA="$BARA -only-testing:StammaUITests/ScreenTests/$prov"; done
      xcrun simctl privacy "$ID" grant camera se.stamma.app || true
      xcrun simctl io "$ID" recordVideo --codec h264 --force hemma.mp4 & FILM=$!
      if spana; then
        mkdir -p /tmp/spaning
        ( while sleep 0.5; do
            P=$(pgrep -x Stamma | tail -1); [ -n "$P" ] || continue
            [ "$(ls /tmp/spaning/*-"$P".txt 2>/dev/null | wc -l)" -lt 14 ] || continue
            T=$(date +%H%M%S); sudo sample "$P" 1 10 -mayDie -file /tmp/ett.txt >/dev/null 2>&1 || true
            { echo "=== $T pid $P alder $(ps -o etime= -p "$P")"; grep -m1 -A45 "com.apple.main-thread" /tmp/ett.txt | cut -c1-200; } > "/tmp/spaning/$T-$P.txt" 2>/dev/null || true
          done ) & SPANAR=$!
      fi
      # shellcheck disable=SC2086
      xcodebuild test -project Stamma.xcodeproj -scheme Stamma -destination "id=$ID" $BARA -parallel-testing-enabled NO -derivedDataPath build -resultBundlePath build/Bilder.xcresult $SNABBT > bild.log 2>&1 || touch bildfel
      kill -INT $FILM; wait $FILM || true
      if spana; then
        kill "$SPANAR" 2>/dev/null || true
        grep -E "Test Case|t = +[0-9.]+s +(Start|Set Up|Open|Launch| +Launch| +Terminate| +Setting|Wait|Waiting|Press)" bild.log | cut -c1-150 | head -300 > logg/steg.txt || true
        xcrun simctl spawn "$ID" log show --last 5m --style compact --info --predicate '(process == "SpringBoard" OR process == "Stamma" OR process == "runningboardd" OR process == "liveactivitiesd") AND (eventMessage CONTAINS "se.stamma.app" OR process == "Stamma")' 2>/dev/null | grep -iE "launch|unlock|bootstrap|terminat|exit|foreground|scene.*(create|activ)|didFinish|activit|hang|passcode|authenticat" | cut -c1-330 > /tmp/start-allt.txt || true
        head -c 900000 /tmp/start-allt.txt > logg/start.txt
        cat /tmp/spaning/*.txt 2>/dev/null | head -c 1500000 > logg/spaning.txt || true
      fi
      grep -E "error:|\*\* |Executed" bild.log | sort -u | tail -40 || true
      ikonprov "$ID" > logg/ikon.txt 2>&1 || true
      exit 0
    fi
    if ! bara_prov; then
    N=1
    for vy in allt meny sok rutiner rom bord cykel tal plan dator prata installningar widgetar enheter dela koll konto tolken samtal samtalssidan; do ta "$(printf %02d $N)-$vy" $vy; N=$((N+1)); done
    for vy in allt meny rutiner rom cykel tal plan dator installningar widgetar dela enheter koll konto tolken samtal samtalssidan; do ta "morkt-$vy" $vy -utseende morkt; done
    # Figurens entré, från första bilden.
    xcrun simctl terminate "$ID" se.stamma.app 2>/dev/null || true
    xcrun simctl io "$ID" recordVideo --codec h264 --force entre.mp4 & FILM=$!
    sleep 3
    xcrun simctl launch "$ID" se.stamma.app -demo -vy entre
    sleep 9
    kill -INT $FILM; wait $FILM || true
    fi
    # Ön: allt spelas upp av sig självt.
    xcrun simctl terminate "$ID" se.stamma.app 2>/dev/null || true
    xcrun simctl io "$ID" recordVideo --codec h264 --force hemma.mp4 & FILM=$!
    sleep 3
    xcrun simctl launch "$ID" se.stamma.app -demo -vy hemma film
    sleep 17
    kill -INT $FILM; wait $FILM || true
    # Testerna börjar från noll, utan aktiviteter och behörigheter som ligger kvar.
    xcrun simctl terminate "$ID" com.apple.Preferences 2>/dev/null || true
    xcrun simctl uninstall "$ID" se.stamma.app || true
    # shellcheck disable=SC2086
    xcodebuild test -project Stamma.xcodeproj -scheme Stamma -destination "id=$ID" -only-testing:StammaUITests -parallel-testing-enabled NO -derivedDataPath build -resultBundlePath build/Bilder.xcresult $SNABBT > bild.log 2>&1 || touch bildfel
    xcrun simctl spawn "$ID" log show --last 6m --style compact --predicate '(process == "linkd" OR process == "siriactionsd" OR process == "Shortcuts" OR process == "BackgroundShortcutRunner" OR process == "Stamma" OR process == "Duet") AND (messageType == error OR messageType == fault OR eventMessage CONTAINS "RightNow")' 2>/dev/null | grep -iE "rightnow|stamma|intent|snippet" | cut -c1-600 | tail -80 > logg/genvagar.txt || true
    grep -E "error:|\*\* |Executed" bild.log | sort -u | tail -40 || true ;;
  samla)
    for f in bygg test bild; do [ -f $f.log ] && fel $f.log logg/$f.txt; done
    if [ -d build/Bilder.xcresult ] && xcrun xcresulttool export attachments --path build/Bilder.xcresult --output-path build/bilder; then
      jq -r '.[] | .attachments[] | (.suggestedHumanReadableName // "" | match("^[0-9]{2,3}-[a-z]+").string) as $name | [.exportedFileName, $name] | @tsv' build/bilder/manifest.json |
      while read -r file name; do cp "build/bilder/$file" "logg/$name.png"; done
    fi
    cp vyer/*.png logg/ 2>/dev/null || true
    cp /tmp/nu-*.png logg/ 2>/dev/null || true
    cp entre.mp4 hemma.mp4 logg/ 2>/dev/null || true
    if [ -f testfel ] || [ -f bildfel ]; then echo "Tester föll, se logg."; fi ;;
esac
