# Stämma på Galaxy Watch Active

För SM-R500 med Tizen 5.5 och rund skärm på 360 × 360. Öppna Stämma på klockan och i den parkopplade mobilen. Tillåt Bluetooth och mikrofon när du får frågan.

- Håll in skärmen eller övre knappen. Prata efter vibrationen och släpp när du är klar, senast efter 60 sekunder. Håll in igen för en följdfråga.
- Tryck eller svep i sidled för att bläddra i svaret. Bakåt stoppar ett pågående svar. Svep nedåt från start eller ett svar för att börja om.
- Svep uppåt och tryck på en tråd. En rörlig linje betyder att Stämma arbetar. Orange prick betyder att du behövs, vit prick att det finns något oläst.
- Svep åt vänster från start för att läsa förslag. Skriv eventuell sexsiffrig kod i mobilen. Tryck på **Välj svar** på sista sidan, håll in **Ja** eller **Nej** tills ringen är full och släpp. Svep åt vänster för nästa förslag. Efter två minuter behöver du hämta förslaget igen.
- Tryck på en notis för att läsa den och be mobilen öppna den.

## Bluetooth

Stämma har eget paket och egna UUID:er. Vid appbyte släpper Stämma annonseringen och en oanvänd GATT-server. En etablerad länk hålls öppen för notiser. I förgrunden försöker Stämma igen om servern är upptagen.

Om klockan inte hittas kan mobilen vara server. Välj **Anslut från klockan** i mobilen och **Sök iPhone** på klockan. Bekräfta först på mobilen och sedan på klockan om de fyra siffrorna stämmer. På den vägen används `P` för jämförelsekoden före parkoppling och för delsvar efteråt.

## Bygge och prov

Kör `pwsh -File klocka/bygg.ps1 -Profil PROFILNAMN` från repots rot med Tizen Studio, IoT Headed 5.5 ARM och en befintlig signeringsprofil. Paketet hamnar i `klocka/build/`. Publicera inte signerade paket.

Kör datorproven från den här mappen i PowerShell med Zig för Python. Bildprovet använder Segoe UI i Windows. Klockan mäter texten med sitt eget typsnitt.

```powershell
New-Item -ItemType Directory -Force build/vyer | Out-Null
python -m ziglang cc -std=c99 -O2 -Iinc src/voice.c src/protocol.c src/figure.c src/view.c test/prov.c -o build/prov.exe
./build/prov.exe
python -m ziglang cc -std=c99 -O2 -Iinc src/voice.c src/figure.c src/view.c test/bild.c -lgdi32 -lgdiplus -o build/bild.exe
Push-Location build/vyer
../bild.exe
Pop-Location
```

Se `build/vyer/oversikt.png`. Bildprovet ritar också `build/vyer/ikon.png` i 117 × 117. Bygget läser `ikon.png` bredvid byggskriptet.
