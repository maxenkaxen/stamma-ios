#!/usr/bin/env bash
# Hemlighetskoll: stoppar nycklar, tokens och personliga uppgifter innan de hamnar i det publika repot.
#
#   bash verktyg/hooks/hemlighetskoll.sh            det som är stagat (körs av pre-commit)
#   bash verktyg/hooks/hemlighetskoll.sh push       commits som inte finns på GitHub än (körs av pre-push)
#   bash verktyg/hooks/hemlighetskoll.sh allt       alla filer i repot just nu
#
# Falsklarm i påhittad testdata: skriv hemlighetskoll:ok någonstans på samma rad.
# Fynden visas bara som fil, rad och sort, aldrig själva värdet.
set -u
cd "$(git rev-parse --show-toplevel)" || exit 2
LAGE=${1:-stagat}

REGLER=(
  "nyckel från Anthropic|sk-ant-[A-Za-z0-9_-]{10,}"
  "nyckel från OpenAI eller liknande|(^|[^A-Za-z0-9])sk-(proj-)?[A-Za-z0-9_-]{20,}"
  "nyckel från Google|AIza[0-9A-Za-z_-]{30,}"
  "token från GitHub|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}"
  "token från Slack|xox[abposr]-[A-Za-z0-9-]{10,}"
  "nyckel från AWS|AKIA[0-9A-Z]{16}"
  "privat nyckel|-----BEGIN [A-Z ]*PRIVATE KEY"
  "inloggningstoken (JWT)|eyJ[A-Za-z0-9_-]{15,}\.eyJ[A-Za-z0-9_-]{10,}"
  "token i en länk|[?&](token|key|secret|pass|password|auth)=[A-Za-z0-9%_.~+/=-]{16,}"
  "hemligt värde i koden|(api[_-]?key|secret|token|passw(or)?d|lösenord)[\"' ]*[:=][ ]*[\"'][A-Za-z0-9+/=_.-]{16,}[\"']"
  "riktig Tailscale-adress|[a-z0-9-]+\.[a-z0-9-]+\.ts\.net"
  "Tailscale-IP|(^|[^0-9.])100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}([^0-9]|$)"
  "personnummer|(^|[^0-9])((19|20)?[0-9]{2}(0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01])[-+]|(19|20)[0-9]{2}(0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01]))[0-9]{4}([^0-9]|$)"
  "telefonnummer|(\+46|0046)[ -]?7[0-9]([ -]?[0-9]){7}|(^|[^0-9])07[02369]([ -]?[0-9]){7}([^0-9]|$)"
)
# Mejladresser som får finnas: påhittade och tekniska.
OK_MEJL='@(example\.(com|se|org|net)|exempel\.se|localhost|users\.noreply\.(local|github\.com)|github\.com)$'
FILER='(^|/)(\.env(\..*)?|[^/]*\.(p8|p12|pfx|pem|key|mobileprovision|keystore|jks|cer)|credentials[^/]*\.json|GoogleService-Info\.plist)$'

# Gör om en diff till rader "fil:radnummer:text" för det som läggs till.
tillagt() {
  awk '
    /^\+\+\+ / { f = substr($0, 7); next }
    /^@@ / { split($3, a, ","); n = substr(a[1], 2) + 0; next }
    /^\+/ { print f ":" n ":" substr($0, 2); n++ }
  '
}

case "$LAGE" in
  stagat)
    FILNAMN=$(git diff --cached --name-only --diff-filter=ACR)
    RADER=$(git diff --cached -U0 --no-color --no-ext-diff --diff-filter=ACMR | tillagt) ;;
  push)
    # git skickar "lokal-ref lokal-sha fjärr-ref fjärr-sha" per gren som pushas.
    TOPPAR=""
    if [ ! -t 0 ]; then
      while read -r _ lokal _ _; do
        [ -n "${lokal:-}" ] && [ "$lokal" != 0000000000000000000000000000000000000000 ] && TOPPAR+="$lokal "
      done
    fi
    [ -z "$TOPPAR" ] && TOPPAR=HEAD
    COMMITS=$(git rev-list $TOPPAR --not --remotes 2>/dev/null)
    FILNAMN=""; RADER=""
    for c in $COMMITS; do
      FILNAMN+=$(git diff-tree --root --no-commit-id --name-only -r --diff-filter=ACR "$c")$'\n'
      RADER+=$(git diff-tree --root -p -U0 --no-color --no-ext-diff --no-commit-id --diff-filter=ACMR "$c" | tillagt)$'\n'
    done ;;
  allt)
    FILNAMN=$(git ls-files)
    RADER=$(git grep -nI -e '' | sed -E 's/^([^:]*):([0-9]+):/\1:\2:/') ;;
  *) echo "okänt läge: $LAGE"; exit 2 ;;
esac

FYND=""
RADER=$(printf '%s\n' "$RADER" | grep -v 'hemlighetskoll:ok')
for regel in "${REGLER[@]}"; do
  sort=${regel%%|*}; monster=${regel#*|}
  while IFS= read -r rad; do
    [ -n "$rad" ] && FYND+="  ${rad%%:*}:$(echo "$rad" | cut -d: -f2)  $sort"$'\n'
  done < <(printf '%s\n' "$RADER" | grep -iE -- "$monster" | grep -vE '^verktyg/hooks/hemlighetskoll\.sh:')
done
while IFS= read -r rad; do
  [ -z "$rad" ] && continue
  fil=$(echo "$rad" | cut -d: -f1); nr=$(echo "$rad" | cut -d: -f2)
  for mejl in $(echo "$rad" | cut -d: -f3- | grep -oiE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'); do
    echo "$mejl" | grep -qiE "$OK_MEJL" || FYND+="  $fil:$nr  mejladress"$'\n'
  done
done < <(printf '%s\n' "$RADER" | grep -E '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}')
while IFS= read -r fil; do
  [ -n "$fil" ] && echo "$fil" | grep -qiE "$FILER" && FYND+="  $fil  fil som aldrig ska in i repot"$'\n'
done <<< "$FILNAMN"

# Reglerna för agenterna ska vara likadana i alla tre filerna.
if [ "$LAGE" = stagat ]; then
  for f in CLAUDE.md GEMINI.md; do
    if git cat-file -e ":$f" 2>/dev/null && git cat-file -e ":AGENTS.md" 2>/dev/null; then
      [ "$(git show ":$f")" = "$(git show ":AGENTS.md")" ] || FYND+="  $f  ska vara en exakt kopia av AGENTS.md"$'\n'
    fi
  done
fi

if [ -n "$FYND" ]; then
  echo "Hemlighetskoll stoppade det här, eftersom repot är publikt:"
  printf '%s' "$FYND" | sort -u
  echo "Ta bort det känsliga och försök igen. Är det påhittad testdata: skriv hemlighetskoll:ok på raden."
  exit 1
fi
exit 0
