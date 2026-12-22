# Regler för alla som kodar i Stämma (Claude, ChatGPT/Codex, Gemini)

Det här repot är **publikt på GitHub**. Allt som committas kan läsas av vem som helst, för alltid, även om det tas bort senare.

## Aldrig i repot

Skriv aldrig in något av detta i kod, tester, kommentarer, loggar, skärmdumpar, commit-meddelanden eller andra filer:

- API-nycklar, tokens, lösenord, privata nycklar eller certifikat.
- Den riktiga parkopplingslänken, serverns riktiga adress (en riktig `*.ts.net`-adress) eller dess IP.
- Personliga uppgifter: riktiga mejladresser, telefonnummer, personnummer, adresser, eller innehåll från Maxs riktiga chattar, mejl och filer.
- Filer som `.env`, `*.p8` (App Store Connect-nyckel), `*.p12`, `*.mobileprovision`, `*.pem` och `*.key`.

Använd påhittade värden i stället: `https://exempel.ts.net:10000/?kod=123456`, `kim@example.com`, `Vera`, `Fråga nummer 17`.

Hemligheter som appen eller byggena behöver kommer in när appen körs (parkopplingslänken) eller ligger som hemligheter i GitHub Actions, aldrig i repot.

## Servern

Serverkoden ligger i ett eget, privat repo och ska inte läggas här. Det gäller även adressen till servern.

## Tester och skärmdumpar

UI-tester och skärmdumpar körs bara med påhittade data i simulatorn, aldrig mot den riktiga servern. Skärmdumpar från byggena hamnar publikt på grenen `bygglogg`.

## Hemlighetskollen

`verktyg/hooks/hemlighetskoll.sh` körs automatiskt före varje commit och push.

- Den får aldrig stängas av eller kringgås: ingen `--no-verify`, ingen ändring av `core.hooksPath`, inga ändringar i kontrollen för att få igenom något.
- Stoppar den: ta bort det känsliga och försök igen.
- Är det ett falsklarm i påhittad testdata: lägg `hemlighetskoll:ok` på samma rad, och säg det i ditt svar till Max.
- I en ny klon slås den på med `git config core.hooksPath verktyg/hooks`.
- Hela repot kan kollas med `bash verktyg/hooks/hemlighetskoll.sh allt`.

## Om de här filerna

`AGENTS.md` (Codex), `CLAUDE.md` (Claude) och `GEMINI.md` (Gemini) ska vara exakt likadana. Ändra alla tre samtidigt; hemlighetskollen stoppar en commit där de skiljer sig.
