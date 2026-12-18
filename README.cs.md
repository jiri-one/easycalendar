# EasyCalendar

[English](README.md) · **Čeština**

EasyCalendar je desktopový kalendář pro Linux se synchronizací přes CalDAV, v češtině a angličtině. Celý se dá ovládat jen z klávesnice, bez myši. Kontrastní vzhled s obrysy a malými barevnými značkami je stavěný pro e-ink monitory, ale stejně dobře poslouží na jakékoli jiné obrazovce. Kalendáře sdílí s telefonem i dalšími aplikacemi, aniž by přepisoval jejich změny, a prohlížet je můžete i offline.

Umí také plánovat léky. Z pokynů lékaře udělá připomínky dávek balení po balení, a než lék dojde, připomene, že je čas zavolat o další balení. Vzatou dávku zapíšete jednou klávesou a záznam uvidíte i v telefonu. AI agenti jako Claude Code a Codex mohou kalendář číst a upravovat přes jeho místní server MCP a každou jejich změnu lze vrátit.

## Funkce

### Zobrazení

- Měsíc, týden a agenda s minikalendářem, přepínáním viditelnosti kalendářů a písmennou značkou každého kalendáře. Barva je jen malý doplněk a při zavřeném postranním panelu vypíše kalendáře legenda.
- Buňky měsíce řadí události podle důležitosti a zalamují jejich názvy do volných řádků, „+N“ otevře zbytek. Týden má pruh celodenních událostí, hodinovou mřížku s překrývajícími se událostmi vedle sebe a čáru aktuálního času. Agenda seskupuje události po dnech pod připnutou lištou týdne, kterou lze sbalit.
- Řádky měsíce a hodiny týdne zvětšíte a zmenšíte pomocí Ctrl+kolečka nebo Ctrl++ a Ctrl+−. Zobrazení, přiblížení, postranní panel i lišta agendy se pamatují.
- Záhlaví slouží zároveň jako titulek okna: tažením okno přesunete, dvojklikem maximalizujete a má vlastní tlačítka okna.
- Hledání v offline cache nerozlišuje velikost písmen ani diakritiku a otevře vybranou událost. Ctrl+G skočí na zadané datum.

### Události

- Událost vytvoříte klávesami Ctrl+N, Enterem na vybraných dnech nebo půlhodinách, kliknutím na prázdný den či políčko nebo tažením přes dny či půlhodiny. Rychlé přidání chce jen název, plný editor všechno ostatní.
- Upravit lze název, místo, poznámky, kalendář, celodenní příznak, data a časy, opakování (denně, v pracovní dny, týdně, měsíčně nebo ročně, s počtem nebo koncovým datem) a připomenutí. Změna opakované série platí pro jeden výskyt, pro tento a následující, nebo pro všechny.
- Událost přesunete přetažením. Smazání a přesuny šest sekund čekají a dají se vrátit, i klávesami Ctrl+Z.
- Připomenutí nabízejí předvolby i vlastní předstih. Celodenní události mohou připomínat v nastavený čas v den události nebo zadaný počet dní předem. Výchozí připomenutí nových událostí jsou v Nastavení.
- Když připomíná opakovaná událost, volba Hotovo, už nepřipomínat (Shift+Enter) na kartě připomínky ukončí sérii po tomto výskytu, takže se přestane ptát. Tento výskyt a dřívější zůstanou, pozdější se na serveru smažou a zavřou se všechna připomenutí tohoto výskytu; u posledního výskytu se jen zavřou. Zpět nebo Ctrl+Z na kartě do šesti sekund vše vrátí, pokud se událost mezitím nezměnila jinde. Volba je jen u vlastních událostí v zapisovatelném kalendáři, ne u schůzek, narozenin a léků.
- Narozeniny: nastavte události Typ na Narozeniny a zadejte věk nebo rok narození. Událost se stane celodenní a každoroční a každý výskyt ukáže, kolikáté narozeniny slaví. Typ se ukládá jako kategorie `Birthday`, kterou zobrazí Thunderbird i Evolution, a rok narození jako `X-EASYCALENDAR-BIRTH-YEAR`.
- Pozvánky na schůzky lze přijmout, přijmout předběžně nebo odmítnout. V Nastavení přidáte aliasy účastníka a zvolíte, jak se odpověď doručí: přes SMTP, jako koncept v systémovém poštovním programu, nebo uložením souboru iTIP. Přihlašovací údaje k SMTP ukládá desktopová služba Secret Service. Pro SMTP servery na loopbacku lze připnout certifikát.
- Soubory `.ics` otevřete z plochy, importujete z menu nebo přetáhnete do okna. Import zachovává původní UID, a když událost už existuje, nabídne volbu. Událost nebo sérii exportujete z jejích detailů, celý kalendář z menu. F8 vytváří, přejmenovává, přebarvuje a skrývá či zobrazuje kalendáře.

### Plány léků

- Typ Lék udělá z předpisu plán pro vás nebo pro někoho dalšího. Každé balení má vlastní počet jednotek na dávku, časy i dny. Jedním plánem je „z prvního balení 2 tablety třikrát denně, z druhého 1 tableta“ stejně jako „jedna lahvička v pondělí a ve čtvrtek“.
- Dávka se může změnit i uprostřed jednoho balení. Zvolte Přidat balení, zaškrtněte Pokračovat ze stejného balení a rozdělte jednotky balení mezi obě dávkování. Krabička 100 tablet, ze které se prvních 50 bere po dvou a zbytek po jedné, je pak jedno balení. Dávky před změnou uvádějí, kdy a na kolik se dávka mění, a zbývající jednotky se počítají za celou krabičku.
- Jednotku vyberete z nabídky (tablety, kapsle, lahvičky, ampule, sáčky, kapky, mililitry), nebo napíšete vlastní.
- Editor před uložením ukáže rozpis: termíny a počet dávek každého balení, dávku, kterou je potřeba dobrat z dalšího balení, a zavolání.
- Připomenutí, že je čas zavolat o další balení, přijde zvolený počet českých pracovních dní před poslední dávkou, ve výchozím nastavení pět, mimo víkendy a svátky. Každý plán má vlastní zavolání, se jménem a telefonem lékaře, pokud je zadáte.
- Každá dávka je běžná událost s připomenutím v čase dávky, takže ji připomene i telefon nebo jiný kalendář.
- Volitelná večerní připomínka upozorní předem na první dávku dne v každém balení, třeba ve 21:30 před dávkou v 6:30. Zapnete ji v plánu a zvolíte její čas. Je to druhé připomenutí u dávky, takže ho ukáže i telefon a další kalendáře. Jeho karta řekne, kdy dávka přijde, a nemá tlačítko pro zapsání dávky; Hotovo ji zavře a zmizí i sama, jakmile přijde připomenutí samotné dávky. Připomínka se nastavuje v hodinách před dávkou, takže se v noci změny času posune o hodinu a dávka, kterou ručně přesunete, si ji vezme s sebou. Kalendářová aplikace, která připomenutí dávky přepíše, může zahodit značku, podle které EasyCalendar pozná večerní připomínku, a ten ji pak ukáže jako připomenutí v čase dávky, takže dávky upravujte v EasyCalendaru.
- Po vzetí dávku otevřete a stiskněte Alt+V. Dávka dostane před název ✓ a přestane připomínat, což po synchronizaci převezme i telefon a další kalendáře. Zapsat lze dnešní nebo dřívější dávku. Alt+V u zapsané dávky záznam zruší a připomenutí vrátí. Krátká lišta ukáže, o kterou dávku jde, a Ctrl+Z obojí vrátí.
- Přehled dávek v editoru plánu ukazuje u každého balení, kolik z dosavadních dávek je vzato, a vypíše poslední dřívější dávky bez záznamu.
- Změna plánu zapsanou dávku neodstraní: zvolte pozdější začátek změny, nebo nejdřív zrušte záznam. Před přesunem zapsané dávky na pozdější den záznam nejdřív zrušte. Se smazáním celého plánu zmizí i jeho záznamy a potvrzení řekne kolik.
- Otevřením kterékoli dávky nebo zavolání plán od zvoleného času upravíte: vynecháte dny, opravíte počet zbývajících jednotek, změníte dávkování nebo léčbu ukončíte. Dřívější dávky zůstanou beze změny.
- Když CalDAV uloží plán jen částečně, kalendář nabídne uložení dokončit.

### Agenti AI

- EasyCalendar obsahuje místní server MCP. AI agenti jako Claude Code a Codex přes něj mohou hledat, vytvářet a upravovat události včetně jednotlivých výskytů a připomenutí. Umí také odpovídat na pozvánky, spravovat kalendáře, importovat a exportovat soubory `.ics`, plánovat léky a synchronizovat.
- Agenti používají váš účet v EasyCalendaru a stejné podmíněné zápisy CalDAV jako aplikace, takže nepřepíšou změnu provedenou jinde.
- Každá změna se zapíše do deníku a jde vrátit jedním voláním.
- Otevřené okno ukáže změny hned. Server funguje i při zavřeném okně a sám ho neotevře.
- Nastavení a pravidla pro agenty najdete v části [Server MCP](#server-mcp).

### Synchronizace a data

- Jeden účet CalDAV, nastavený adresou serveru nebo URL kalendáře. Heslo je uložené v desktopové službě Secret Service.
- Synchronizace při spuštění, každých pět minut a klávesou F5 nebo Ctrl+R. Cache SQLite uchovává každý zdroj iCalendar i s jeho ETagem, takže kalendář jde číst i offline.
- Úpravy vycházejí z aktuální kopie na serveru a zapisují se podmíněně. Změna provedená mezitím jinde se ohlásí, ale nepřepíše, a vlastnosti, kterým aplikace nerozumí, zůstanou beze změny.
- Opakování, výjimky a celodenní data počítá aplikace sama, události s časem ukazuje v systémovém časovém pásmu.

### Nastavení

Nastavení (Ctrl+,) nabízí nezávisle na sobě jazyk rozhraní, formát data a času, první den týdne, čísla týdnů a písmo. Systémové výchozí hodnoty berou písmo z nastavení linuxové plochy a jazyk z kategorií LC_MESSAGES a LC_TIME. Týdny začínající pondělím se číslují podle ISO 8601, jiné začátky týdne podle minimálního počtu dní prvního týdne v jazyce data.

## Klávesnice

EasyCalendar se dá používat bez myši. Zkratky najdete v popiscích tlačítek i v hlavní nabídce. Klávesami Ctrl+? otevřete přehled všech zkratek a psaním ho můžete filtrovat (zkuste třeba „připomenutí“).

| Klávesy | Akce |
| --- | --- |
| ← → ↑ ↓ | Výběr dne, v týdnu i půlhodiny |
| Shift + šipky | Rozšíření výběru dnů nebo půlhodin |
| Enter | Vytvoření události ve výběru, nebo otevření události s fokusem; další Enter ji upraví |
| Tab, Shift+Tab | Další nebo předchozí událost zobrazeného měsíce či týdne; v agendě i ↑ ↓ |
| Delete | Smazání události s fokusem |
| Esc | Návrat z události na den, nebo zavření dialogu |
| Ctrl+Z | Vrácení smazání, přesunu nebo záznamu dávky |
| Page Up, Page Down, Alt+← → | Předchozí nebo další období |
| Home, Ctrl+T, Alt+↓ | Dnes |
| Alt+1, Alt+2, Alt+3 | Měsíc, týden nebo agenda; Ctrl+Page Up a Ctrl+Page Down přepínají zobrazení |
| Ctrl+N | Nová událost teď |
| Alt+T | Výběr typu v editoru nové události |
| Alt+A, Alt+S | Přidání balení nebo přesun fokusu na přehled dávek |
| Alt+P, Enter | Přejít na první akci obnovení a otevřít plán nebo opakovat uložení |
| Alt+V | Zápis otevřené dávky jako vzaté, nebo zrušení záznamu |
| Ctrl+F | Hledání; ↑ ↓ vybírají výsledek a Enter ho otevře |
| Ctrl+G | Přechod na datum |
| Ctrl+Enter, Ctrl+S | Uložení v editoru události |
| Ctrl++, Ctrl+−, Ctrl+0 | Přiblížení měsíce či týdne, nebo jeho obnovení |
| F5, Ctrl+R | Synchronizace |
| F8, F10 | Správa kalendářů, hlavní menu |
| F9 | Přejít do postranního panelu / skrýt ho |
| ← → ↑ ↓, Page Up / Page Down, Home, Space / Enter | V měsíci v postranním panelu: výběr dne, předchozí či další měsíc, dnes, přejít na vybraný den |
| Tab, ↑ / ↓, Home / End, Space / Enter, Esc | V postranním panelu: přepnout mezi měsícem a kalendáři, pohyb, zobrazit či skrýt kalendář, zpět do kalendáře (v úzkém okně se panel při návratu zavře) |
| Ctrl+W, Ctrl+Q | Zavření horního dialogu nebo okna; ukončení |

Editor události se zeptá, než jeho změny zahodí Esc, Ctrl+W nebo ukončení aplikace.

## Sestavení a spuštění

Potřebujete Flutter 3.50 nebo novější s podporou linuxového desktopu, překladač C++, CMake, Ninja, vývojové soubory GTK 3, SQLite, vývojové soubory libsecret a běžící Secret Service, například GNOME Keyring.

```sh
cd app
flutter pub get
flutter build linux
./build/linux/x64/release/bundle/easycalendar
```

Spustitelný soubor, `data/` a `lib/` nechte pohromadě. Balíček obsahuje desktopový záznam a ikonu v `share/`.

## Linuxový spouštěč

Instalační příkaz spuštěný z kořene repozitáře sestaví EasyCalendar a přidá ho do menu plochy.

```sh
./scripts/linux_desktop.py --install
easycalendar --status
easycalendar --build-only
easycalendar ./event.ics ./another-event.ics
```

Desktopový záznam používá absolutní cestu. Pro příkaz `easycalendar` v terminálu přidejte `~/.local/bin` do `PATH`. V nastavení plochy můžete EasyCalendar zvolit jako výchozí aplikaci pro soubory kalendáře.

Spouštěč sestavuje z místního Git `HEAD` a znovu použije hotové vydání, pokud se jeho vstupy ani Flutter SDK nezměnily. Když sestavení selže, oznámí cestu k logu a otevře poslední funkční vydání, pokud nějaké je. EasyCalendar používá jediné okno. Otevřené okno převezme další soubory a zůstane u své verze, dokud ho nezavřete; další spuštění už použije nové vydání. Log a vydání jsou v `.ai/desktop/`, kde zůstávají tři nejnovější vydání, aktivní vydání a každé vydání, které ještě používá otevřené okno.

Spouštěč potřebuje Python 3.10+, Git a závislosti pro sestavení na Linuxu uvedené výše. Pokud je Flutter mimo cesty, kde ho spouštěč hledá, nastavte `EASYCALENDAR_FLUTTER_BIN`. Když v `PATH` chybí CMake nebo Ninja, hledá je v `~/Android/Sdk/cmake`. Pro kontrolu a registraci desktopového záznamu nainstalujte `desktop-file-utils`, pro oznámení o sestavení `libnotify`.

## Server MCP

Server používá účet nastavený v EasyCalendaru a odemčenou systémovou klíčenku.

Výpis i hledání ve výchozím nastavení zahrnují skryté kalendáře a uvádějí, zda je kalendář viditelný. U obou lze vymezit období i kalendář a procházet výsledky po stránkách.

Plán léku načtete přes `medication_plan_get` pomocí ID plánu nebo adresy libovolné jeho události. Výsledek obsahuje revizi, zbývající dávky od času `at` (výchozí je aktuální čas), zásobu a vstup `saveInput` pro `medication_plan_save`. Pro náhled nového plánu nebo změny od času `effectiveAt` použijte `dryRun: true`. Nástroj `medication_plan_end` ponechá dřívější dávky. Volbou `deleteWhole: true` smažete celý plán. Pro změnu nebo ukončení předejte aktuální `expectedRevision`. Aplikace dávky i připomenutí zavolání otevírá jako jeden plán. Změnu dávky v rámci jedné krabičky zapíšete jako další položku `packs` s `continuesPreviousPack: true`. Jednotky `units` položek jedné krabičky pak dávají dohromady její obsah a `remainingUnits` i `stock` počítají celou krabičku. Aby plán připomněl první dávku dne v každé položce `packs` už večer předem, nastavte `eveningReminder` na `{"enabled": true, "time": "21:30"}`. `time` je `HH:mm` v časovém pásmu plánu a výchozí je 21:30. Bez objektu nebo s `enabled: false` je připomínka vypnutá, i když plán měníte, proto vycházejte z `saveInput`.

Nástroje `event_get`, `event_list` a `event_search` uvádějí u událostí plánu `planId` a `planRole`. Při přesunu dávky předejte jen nový `start`. Pro přesun nebo smazání jedné dávky použijte rozsah `only` u série nebo `all` u jednorázové dávky. Připomenutí zavolání lze smazat s rozsahem `all`. Ke změně plánu použijte plánovací nástroje. `calendar_import` události plánu přeskakuje.

Vzatou dávku zapíšete nástrojem `medication_dose_taken`. Předejte `href`, `etag` a `taken` dávky a u série i její `recurrenceId`. Zapsat lze dnešní nebo dřívější dávku v časovém pásmu plánu, záznam lze zrušit u dávky v kterýkoli den. Nástroje pro události uvádějí `start` událostí s časem v UTC spolu s `eventTimeZone` a `takenAt` označuje zapsanou dávku. `medication_plan_get` přidává `doseRecords`: počty vzatých dávek po baleních a nejvýš deset dřívějších dávek bez záznamu. Volba `deleteWhole: true` smaže spolu s plánem i záznamy dávek a `change_undo` je vrátí.

Každý zápis plánu má jeden záznam v deníku. Vrácení obnoví všechny dotčené události. Po částečném zápisu zopakujte původní požadavek s vrácenými hodnotami `planId` a `effectiveAt`. Tím dokončíte původní zápis. Čekající opakování zápisu z aplikace vyřešte nejdřív v aplikaci.

Zaznamenaný zápis vrací `changeId`. Předchozí zápisy najdete přes `changes_list` a pomocí `change_undo` můžete vrátit celé volání včetně rozdělení série nebo importu více událostí. Před zápisem se ověří verze dotčených položek. Vytvořený kalendář s položkami zůstane zachován. Odstranění prázdného kalendáře vyžaduje bezpečné podmíněné mazání kolekce, které DAViCal Go neposkytuje. Doručená odpověď na pozvánku zůstává organizátorovi. Vrácení obnoví kopii v kalendáři a nabídne možnost odeslat novou odpověď. Deník uchovává posledních 500 záznamů.

DAViCal Go má plánování ve výchozím stavu zapnuté a při požadavku PUT nebo při smazání schůzky organizátorem ignoruje `Schedule-Reply: F`. Úprava nebo vrácení schůzky může odeslat další pozvánku či odpověď a smazání schůzky organizátorem může rozeslat její zrušení. Výsledek označí zápisy týkající se organizátora nebo účastníků.

Z kořene repozitáře nainstalujte spouštěč a pak ho zaregistrujte v Claude Code.

```sh
./scripts/linux_mcp.py --install
claude mcp add --scope user --transport stdio easycalendar -- "$HOME/.local/bin/easycalendar-mcp"
```

Pro Codex přidejte do `~/.codex/config.toml` následující záznam s absolutní cestou ke svému spouštěči.

```toml
[mcp_servers.easycalendar]
command = "/home/you/.local/bin/easycalendar-mcp"
env_vars = ["DBUS_SESSION_BUS_ADDRESS", "XDG_DATA_HOME", "XDG_RUNTIME_DIR", "TZ", "LANG", "LC_ALL", "LC_MESSAGES", "LC_TIME"]
startup_timeout_sec = 120
```

Spouštěč sestavuje program v Dartu ze souborů uložených v Gitu. Po změně vstupů spustí poslední funkční verzi a novou sestaví na pozadí. Při prvním spuštění počká na dokončení sestavení. Instalace vytvoří symbolický odkaz na spouštěč. Agenta spusťte ve stejné linuxové relaci jako EasyCalendar.

Názvy a poznámky plánů léků se píšou v jazyce rozhraní zvoleném v Nastavení. Při jazyce systému se server řídí vlastní proměnnou `LC_MESSAGES`. Pokud chcete jazyk určit jen agentům, přidejte v `claude mcp add` za název serveru `-e LC_MESSAGES=cs_CZ.UTF-8`. V Codexu odeberte `LC_MESSAGES` z `env_vars` a nastavte ji v `[mcp_servers.easycalendar.env]`.

## Testy

Testy spouštěče spustíte z kořene repozitáře příkazem `python3 -B -m unittest discover -s scripts`.

Z adresáře `app/`:

```sh
flutter analyze
flutter test
./integration_test_server/server.sh start
(cd integration_test_server && flutter test --no-pub --reporter expanded --concurrency=1 .)
./integration_test_server/server.sh stop
```

Integrační testy používají rootless Podman a syntetické účty na `127.0.0.1:18142`. Pro implicitní doručování v DAViCalu nastavte `ENABLE_SCHEDULING=true` při startu serveru i při integračních testech. Po startu serveru spusťte `./integration_test_server/server.sh proxy` a nastavte `EASYCALENDAR_CADDY=true`, aby integrační testy zahrnuly i kompresi přes Caddy. Parametr `reset` znovu vytvoří databázi skriptu. Testy SMTP potřebují Python 3 a OpenSSL a poštu zachytávají na loopbacku.

Pro běh stejných testů proti Stalwartu spusťte `./integration_test_server/stalwart.sh start` a v podshellu přidejte před příkaz integračních testů `EASYCALENDAR_TEST_SERVER=stalwart`. Stalwart běží na `127.0.0.1:18146` v izolované síti Podmanu. Veškerá odchozí pošta míří do místního SMTP záchytu, který ukládá zprávy a obálky do `build/stalwart-test/`. Běh se Stalwartem vynechává variantu s Caddy. Příkaz `./integration_test_server/stalwart.sh stop` odstraní oba kontejnery, jejich síť, testovací svazek i adresář se stavem testu.

Testy MCP používají vlastní relaci D-Bus a klíčenku GNOME se zkušebními údaji. Server sestavte příkazem `dart build cli -t bin/easycalendar_mcp.dart` a absolutní cestu ke spustitelnému souboru nastavte v `EASYCALENDAR_MCP_TEST_BIN`. Proměnná `EASYCALENDAR_MCP_TEST_DESKTOP` s cestou ke spustitelnému souboru desktopové aplikace zapne test otevřeného okna, který potřebuje Xvfb, ImageMagick a knihovnu XTest. Příprava izolované klíčenky používá vazby Pythonu na libsecret přes GObject.

Widget testy běží bez obrazovky s písmem Liberation Sans z `/usr/share/fonts/liberation`. Pokud je písmo nainstalované jinde, nastavte `--dart-define=EASYCALENDAR_FONT_DIR=/cesta/k/pismum`. Pro uložení PNG předejte příkazu `flutter test` parametr `--dart-define=EASYCALENDAR_SCREENSHOTS=../.ai/screenshots`.

## Omezení

Jen pro Linux. Úpravy vyžadují připojení. EasyCalendar ukládá připomenutí do CalDAV. Upozornění na ploše doručují služby jako Evolution Alarm Notify a jiní klienti mohou ignorovat připomenutí, která přijdou až po začátku celodenní události. Dávka zapsaná před svým časem přestane na dalších zařízeních připomínat až po jejich synchronizaci. Evolution 3.62 počítá připomenutí celodenních událostí od půlnoci UTC, takže východně od Greenwiche chodí pozdě, ve střední Evropě o hodinu v zimě a o dvě v létě. Jiní klienti zobrazují narozeniny jako každoroční události bez věku. Servery se zapnutým automatickým plánováním mohou při změně události upozornit účastníky schůzky. Účty vyžadují HTTPS, s výjimkou testování na loopbacku.

Události s IANA TZID používají databázi IANA. Jiné TZID mohou využít vložený VTIMEZONE nebo známý alias z Windows. Pokud je k dispozici linuxový `zdump`, dodá přechody systémového pásma pro nové události s časem až do roku 2150. Aplikace omezuje výpočet opakování a ukáže upozornění, když zobrazené období limit přesáhne. Objekty kalendáře mohou mít při čtení i zápisu nejvýš 8 MiB. Některé složitější změny sérií vyžadují kompatibilní vzor opakování. Export celého kalendáře vychází z offline cache, a to i u kalendářů, které zjišťování na serveru označí jako nedostupné. Exporty a uložené odpovědi dostávají oprávnění jen pro vlastníka. Vytvoření kalendáře vyžaduje URL serveru nebo principalu. Přejmenování a přebarvení ověří stav na serveru před změnou i po ní. DAViCal Go nechává prostor pro souběžné změny, protože ignoruje podmínky na kolekcích.

GPL-3.0. Viz [LICENSE](LICENSE).
