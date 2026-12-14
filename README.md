# Open WebUI pro Školu Gaudi

AI chat pro zaměstnance: Vchod (Caddy) → Chat (Open WebUI) → Brána (LiteLLM: rozpočty, útrata) →
Poskytovatelé (Anthropic, Google). Data drží Databáze (Postgres). Lokálně běží stejná sestava jako
v produkci; liší se jen hodnoty v `.env`. Nasazení na server: [docs/nasazeni.html](docs/nasazeni.html).

## Spuštění (lokálně)

1. `cp .env.example .env` a vyplň `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `WEBUI_ADMIN_EMAIL` (tvůj e-mail =
   účet správce Chatu), `LITELLM_MASTER_KEY` (`sk-` + náhodný text, např. `sk-$(openssl rand -hex 24)`)
   a `OPEN_TERMINAL_API_KEY` (`openssl rand -hex 24`).
2. `scripts/bootstrap.sh` — vygeneruje ostatní hesla (i `WEBUI_ADMIN_PASSWORD`), spustí stack a založí klíč
   Chatu v Bráně. Chat při prvním startu s prázdnou databází založí správce z `.env` a zavře registraci;
   bootstrap se jím přihlásí, vyrobí si admin API klíč (`OPENWEBUI_ADMIN_API_KEY` v `.env`, nová databáze =
   nový klíč sám) a připojí Chat k Bráně.
3. `scripts/smoke.sh`, pak otevři `http://localhost` a přihlas se jako správce (heslo `WEBUI_ADMIN_PASSWORD`
   v `.env`; když ho v Chatu změníš, zapiš ho i do `.env`). Rozhraní je česky; když prohlížeč pamatuje jiný
   jazyk, přepni ho v Nastavení → Obecné → Jazyk.

## Skripty

Podrobnosti jsou v hlavičce každého skriptu. Všechny kontroly jsou zdarma: žádná nevolá poskytovatele.

| Skript | Co dělá |
|---|---|
| `scripts/bootstrap.sh` | Uvede stack do nakonfigurovaného stavu; lze spouštět opakovaně. |
| `scripts/smoke.sh` | Ověří běžící stack přes porty, které používají lidé. Skutečnou odpověď a obrázek zkoušíš ručně (průvodce, krok Ověř, že vše funguje). |
| `scripts/check-docs.sh` | Ověří `docs/` a README: odkazy, slovník názvů, žádná tajemství, úplné kroky průvodce. Potřebuje `node` a běžící stack; `--offline` vynechá odkazy (CI). |
| `scripts/check-ssh-hardening.sh` | Spustí příkazy kroku „Zabezpeč SSH“ z průvodce v čistém Ubuntu 24.04 a ověří, že se root ani heslo přes SSH nepřihlásí a `gaudi` má `sudo`. Běží v CI. |
| `scripts/check-key-swap.sh` | Spustí příkaz kroku „Vyměň klíč poskytovatele“ z průvodce v čistém Ubuntu 24.04: platný klíč vymění jen svůj řádek v `.env` a znovu vytvoří Bránu; prázdný klíč, klíč druhého poskytovatele nebo neznámý název nic nezmění a nezavřou SSH. Běží v CI. |
| `scripts/check-nightly.sh` | Spustí `nightly.sh` pro každý případ (vše v pořádku, selhaná záloha, plný disk, restart čeká 8 dní, zkouška upozornění, hlídání vypnuté) a ověří hlášení, které by odešlo. Hlášení zachytí lokálně, bez sítě. Běží v CI. |
| `scripts/check-sign-in.sh` | Ověří, kdy bootstrap schová formulář s heslem: jen s celým Google klientem v `.env` a se správcem ze školní domény. Běží v CI. |
| `scripts/check-config.sh` | Bez spuštění stacku: ven je publikovaný jen Vchod, Brána jen na `127.0.0.1`, Brána nabízí modely Claude. Běží v CI. |
| `scripts/check-czech-errors.sh` | Testy českých hlášek Brány (`litellm/test_czech_errors.py`) uvnitř obrazu LiteLLM z `docker-compose.yml`, bez sítě. Běží v CI. |
| `scripts/check-gateway.sh` | Brána tak, jak ji volá Chat, jen s Bránou a Databází: rozpočty a české hlášky. Chybějící služby spustí. Běží v CI. |
| `scripts/check-chat-contract.sh` | Bootstrap proti Chatu bez Terminálu: najde všechna admin API, Chat nabízí modely Claude a zná svou adresu. V CI na prázdné databázi, jen když se změnilo něco, na čem to stojí. |
| `scripts/ci-env.sh` | Vyrobí `.env` pro CI: vygenerovaná hesla, vymyšlené klíče poskytovatelů. Existující `.env` nepřepíše. |
| `scripts/check-bootstrap-secrets.sh` | Bootstrap na čerstvém `.env` vygeneruje všechna hesla a bez `WEBUI_ADMIN_EMAIL` se zastaví. |
| `scripts/check-first-admin.sh` | Dočasný Chat s prázdnou databází: správce z `.env` se přihlásí, registrace je zavřená. |
| `scripts/backup.sh` | Záloha databází a souborů Chatu do `backups/<čas>/`, drží posledních 14. |
| `scripts/nightly.sh [alert-test]` | Noční běh z cronu: záloha, kontrola disku (aspoň 20 GB) a čekajícího restartu (nejvýš 7 dní), pak jedno hlášení na Healthchecks.io (`NIGHTLY_PING_URL` v `.env`; prázdné = vypnuto). `alert-test` pošle zkušební upozornění. |
| `scripts/restore.sh <adresář>` | Obnova ze zálohy; vše od zálohy se ztratí, aktuální stav se nejdřív uloží jako další záloha. |
| `scripts/check-backup-restore.sh` | Záloha vrátí smazaný chat, soubor i útratu, poškozenou zálohu obnova odmítne. **Ne na serveru v provozu.** |
| `scripts/offsite.sh upload \| list \| download <čas>` | Zašifrovaná kopie záloh na Google Drive. **Zatím vypnuto (#8)**, viz [Kopie na Google Drive](#kopie-na-google-drive). |
| `scripts/check-offsite.sh` | `offsite.sh` bez nastavení řekne, co doplnit; s nastavením Drive i cesta tam a zpět. **Zatím vypnuto (#8).** |
| `scripts/demo-staff.sh` | Ruční ukázka: dočasný účet běžného uživatele (modely, terminál, obrázky); po Enteru se smaže. |
| `scripts/demo-over-budget.sh` | Ruční ukázka: dočasný účet přes rozpočet; po Enteru se smaže. |

## Adresy

| Co | Kde |
|---|---|
| Chat přes Vchod | `http://localhost` — jediný vstup; Chat sám žádný port na hostu nemá |
| Brána (LiteLLM UI: útrata, klíče) | `http://127.0.0.1:4000/ui`, uživatel `admin`, heslo `LITELLM_UI_PASSWORD` v `.env` |

## Licence

Open source pod licencí MIT ([LICENSE](LICENSE)). Škola Gaudi projekt používá se souhlasem autora; na server se
stahuje z tohoto veřejného repa bez klíče, nebo z forku školy (průvodce, krok Stáhni kód na server).

## Dokumenty

- `docs/prehled.html` — z čeho je systém, pro netechnické lidi. Názvy částí: Vchod, Chat, Brána, Databáze, Terminál, Poskytovatelé.
- `docs/nasazeni.html` — průvodce nasazením na nový server krok za krokem.
- `docs/adr/` — zaznamenaná rozhodnutí.

## Přihlášení přes Google

Zaměstnanci se přihlašují školním účtem Google; Chat pustí jen `@skolagaudi.cz` (`SCHOOL_EMAIL_DOMAIN` v
`scripts/lib.sh`) a nového člověka rovnou jako uživatele. Správce z `WEBUI_ADMIN_EMAIL` se přes Google dostane do
svého účtu správce (párování podle e-mailu). Google klienta založí ten, kdo nasazuje (průvodce, krok Založ
přihlášení přes Google), do `.env` patří `GOOGLE_CLIENT_ID` a `GOOGLE_CLIENT_SECRET`.

Formulář s heslem bootstrap schová, jen když jsou oba údaje vyplněné a `WEBUI_ADMIN_EMAIL` je školní; jinak
zůstane (lokálně bez klienta se tedy přihlašuješ heslem). Heslo správce dál používá bootstrap.

**Když přihlášení přes Google nejde** (smazaný klient, výpadek): v `.env` vymaž hodnotu `GOOGLE_CLIENT_ID=` a
spusť `scripts/bootstrap.sh`. Formulář s heslem se vrátí a správce se přihlásí heslem `WEBUI_ADMIN_PASSWORD`
z `.env`. Po opravě klienta hodnotu vrať a bootstrap spusť znovu. Přihlášení přes Google se vypne
úplně smazáním klienta v Google Cloud Console (Google Auth Platform → Clients → Open WebUI → Delete).

## Modely

`claude-haiku`, `claude-sonnet`, `claude-opus`, `gemini-image` — mapování v `litellm/config.yaml`.
Kdo který model vidí, jak se jmenuje a který je výchozí, je **konfigurace správce v Chatu** (Administrace →
Modely). Bootstrap jen poprvé založí výchozí stav (`INITIAL_MODELS` v `scripts/bootstrap.sh`): Haiku
(výchozí) a Sonnet pro všechny, Opus a Gemini jen pro správce. Existující nastavení nikdy nepřepíše.
Bez záznamu by Chat model ukázal jen správcům. Tlačítko obrázku funguje s kterýmkoli modelem, proto
`gemini-image` nemusí být ve výběru vidět.

## Obrázky

Tlačítko pro obrázek volá přes Bránu model `gemini-image` (`gemini/gemini-3.1-flash-image`, ~$0.045 za
obrázek). Gemini API musí běžet v placené úrovni (Google pak nepoužívá data k tréninku). Obrázky se
počítají do stejných rozpočtů jako text. Kdo je přes rozpočet, uvidí u obrázku jen obecnou chybu
„Unprocessable Content“ — Chat důvod u obrázků neukazuje; důvod je v LiteLLM UI → Logs.

## Rozpočty

- **Na osobu:** $5 / 30 dní (`STAFF_BUDGET_USD` v `scripts/lib.sh`). Chat posílá e-mail přihlášeného, Brána
  podle něj počítá útratu. Kdo rozpočet vyčerpá, dostane českou hlášku s datem obnovy (kód `rozpocet`).
  Útrata lidí: LiteLLM UI → *Customers*.
- **Rozpočet školy:** klíč Chatu v Bráně má strop $100 / 30 dní (`scripts/bootstrap.sh`); po vyčerpání hláška
  s kódem `rozpocet-skoly`.
- **U poskytovatelů:** měsíční limit workspace `openwebui` u Anthropicu a spend cap projektu u Googlu
  (průvodce, krok Nastav stropy u poskytovatelů).

## Chybové hlášky

Chyby z Brány vidí lidé česky; přeloží je `litellm/czech_errors.py`. Každá hláška končí kódem `(kód: …)`.
Anglický originál zůstává v logu: `docker compose logs litellm` nebo LiteLLM UI → *Logs*. U obrázků Chat
hlášku neukazuje, viz [Obrázky](#obrázky).

| Kód | Kdy |
|---|---|
| `rozpocet` | člověk vyčerpal osobní rozpočet |
| `rozpocet-skoly` | došel rozpočet klíče Chatu (celé školy) |
| `pretizeno` | poskytovatel je přetížený nebo krátce omezuje počet dotazů (za chvíli to projde) |
| `kredit` | poskytovatel odmítl kvůli penězům: došel kredit, nebo je dosažený limit či strop útraty. Správce dobije kredit nebo zvýší strop u poskytovatele (Anthropic Console → workspace `openwebui`, Google AI Studio → projekt s klíčem Gemini) |
| `limit` | poskytovatel odmítl dotaz kvůli limitu, který není ani peníze, ani krátký výkyv (např. denní kvóta). Správce zkontroluje kvóty a limity u poskytovatele; když to přetrvá, zvýší je |
| `cas` | odpověď nepřišla včas |
| `dlouha-konverzace` | konverzace je na model moc dlouhá |
| `odmitnuto` | poskytovatel dotaz odmítl (obsah) |
| `nastaveni` | špatný klíč, chybí přístup nebo model není v `litellm/config.yaml` |
| `jina` | cokoli jiného — důvod je v logu |

## Vchod (Caddy)

Lidé přicházejí jen přes Vchod (`caddy/Caddyfile`), který přidává bezpečnostní hlavičky a předává
WebSockety (streamované odpovědi). Adresa je `WEBUI_URL` v `.env`; bootstrap ji zapíše i do Chatu.
Hodnoty pro server jsou v průvodci (krok Vyplň .env).

## Terminál

`open-terminal` je shell na serveru. Bootstrap ho připojí do Chatu (adresa a klíč z `.env`); nové připojení
nemá žádná pravidla přístupu, což Chat chápe jako „jen správce“. Kdo další ho smí používat, je konfigurace
správce v Chatu a bootstrap ji nepřepisuje. Co vidí běžný uživatel: `scripts/demo-staff.sh`.

## Nové verze obrazů

Verze obrazů v `docker-compose.yml` jsou pevné. Jednou týdně pošle Dependabot (`.github/dependabot.yml`) jeden PR
se všemi novými verzemi; novou hlavní verzi Postgresu nenabízí, protože ta potřebuje převod dat. Druhý PR
týdně zvedá verze akcí v CI. Oba PR ověří CI (níže).

Merge nic nenasadí. Na server se nová verze dostane krokem Aktualizace v průvodci (záloha → `git pull` →
bootstrap → smoke → úklid starých obrazů). Úklid (`docker image prune -a -f`) běží jen po samých ✓, takže po
nepovedené aktualizaci staré obrazy zůstanou. Lokálně `prune -a` nepoužívej: smazal by i obrazy jiných projektů.
Staré obrazy tohoto projektu smaž po ověření ručně, např. `docker image rm ghcr.io/open-webui/open-terminal:0.18.6`.

## CI

Každý PR do `main` ověří GitHub Actions (`.github/workflows/ci.yml`) čtyřmi povinnými checky. Bez zelených
checků merge nejde. Celý stack (`scripts/smoke.sh`) v CI neběží, jen lokálně a na serveru.

| Check | Co ověří | Jak dlouho |
|---|---|---|
| `unit` | konfigurace bez spuštění (`check-config.sh`), hesla z bootstrapu, offline `check-docs.sh`, krok „Zabezpeč SSH“ v čistém Ubuntu (`check-ssh-hardening.sh`), výměna klíče poskytovatele (`check-key-swap.sh`), noční hlášení (`check-nightly.sh`), formulář s heslem (`check-sign-in.sh`) | ~1 min |
| `czech-errors` | české hlášky Brány v obrazu LiteLLM (`check-czech-errors.sh`) | ~1 min |
| `gateway` | Brána a Databáze: rozpočty a hlášky tak, jak je vidí Chat (`check-gateway.sh`) | ~1,5 min |
| `chat-contract` | Chat bez Terminálu na prázdné databázi: bootstrap najde všechna admin API (`check-chat-contract.sh`). Jen když se změnilo něco, na čem stojí; jinak projde hned. | ~4 min |

CI nepotřebuje žádné secrets: `scripts/ci-env.sh` vyrobí `.env` s vymyšlenými klíči poskytovatelů a nic se
poskytovatele neptá. Ručně (ladění na Macu) totéž:

```sh
gh pr checkout <číslo PR>
scripts/bootstrap.sh
scripts/smoke.sh        # samé ✓
git switch main
```

## Nároky na server

Naměřeno 12. 11. 2026 na běžícím stacku (`docker stats --no-stream`): Chat 712 MB, Brána 611 MB,
Databáze 83 MB, Terminál 74 MB, Vchod 16 MB — dohromady asi 1,5 GB. Stropy v `docker-compose.yml`
(`mem_limit`) dávají 4,3 GB, proto server s 8 GB RAM. Měř znovu po větší změně nebo upgradu.

## Zálohy

`scripts/backup.sh` uloží dump databází `openwebui` a `litellm` a soubory Chatu (nahrané soubory, vyhledávací
index; bez `cache/`) do `backups/<čas>/` (jen pro vlastníka, mimo git). Chat se přitom asi na 15 s zastaví
(`backup.sh` vypíše `chat stopped for N s`), aby databáze a soubory byly ze stejné chvíle. Na serveru běží
každou noc ve 2:30 UTC z cronu přes `scripts/nightly.sh`, log je v `backups/backup.log`. `.env` v záloze není — kopie patří do správce hesel.

Zálohy zatím leží **jen na serveru**: když zmizí server, zmizí i ony (kopie na Google Drive je vypnutá, viz níže).
**Obnova je na serveru zatím nevyzkoušená.** Průvodce (krok Zapni noční zálohu) proto doporučuje ji při nasazení
zkusit, dokud v Chatu nejsou data lidí: `scripts/backup.sh`, `scripts/restore.sh` na nejnovější zálohu, `scripts/smoke.sh`.

### Hlídání

Dvě služby zdarma pošlou e-mail správci a druhému člověku ze školy (průvodce, krok Zapni hlídání):
- **Healthchecks.io** dostává jedno hlášení z `scripts/nightly.sh` každou noc. E-mail přijde, když hlášení
  řekne `/fail` (záloha selhala, na disku méně než 20 GB, restart čeká déle než 7 dní; důvod je v e-mailu), nebo
  když do 3 h po termínu nedorazí vůbec (server stojí, cron neběží). Adresa je `NIGHTLY_PING_URL` v `.env`.
- **UptimeRobot** každých 5 minut zkouší `https://ai.skolagaudi.cz/health` a ozve se, když Chat neodpovídá.

`scripts/nightly.sh alert-test` pošle zkušební upozornění.

### Kopie na Google Drive

**Zatím vypnutá:** proti skutečnému Google Drive se ještě neověřila (issue #8, ADR 0003), proto ji průvodce
nezapíná a noční běh (`scripts/nightly.sh`) ji nevolá. Kód je připravený; zapnutí = krok v průvodci a
volání `scripts/offsite.sh upload` v `nightly.sh` hned po záloze. Až bude zapnutá, platí:

Hned po noční záloze `scripts/offsite.sh upload` nahraje zálohu zašifrovanou (rclone `crypt`) na sdílený
disk školy na Google Drive; drží se posledních 30 záloh (při výpadcích tedy pokryjí víc než 30 dní).
Zapisuje servisní účet, ne člověk ([ADR 0003](docs/adr/0003-zalohy-mimo-server.md)). V `.env`:
`OFFSITE_DRIVE_ID` (ID sdíleného disku), `OFFSITE_SERVICE_ACCOUNT_FILE` (klíč robota, `secrets/`, mimo git)
a `OFFSITE_ENCRYPTION_PASSWORD` (vygeneruje bootstrap). **Bez toho hesla se ze zálohy na Drive nic
neobnoví** — patří do správce hesel spolu s celým `.env` a klíčem robota. Bez nastavení se `offsite.sh`
zastaví s větou, co doplnit; nikdy kopii tiše nepřeskočí.

### Obnova z Google Drive

Platí, až bude kopie na Google Drive zapnutá (viz výše).

Jen když server zmizel a chceš zpátky data (chaty, soubory, útratu). Čistý start bez dat je jiný postup:
[Spuštění](#spuštění-lokálně) nebo průvodce — tam se bootstrap spouští hned a na zálohy nesahá.

Na novém serveru: kód (průvodce, kroky do Stáhni kód na server), `.env` a klíč robota ze správce hesel
(klíč do `secrets/drive-backup.json`). Bootstrap tu přijde až na konec, protože starý `.env` obsahuje
klíče, které platí jen ve starých databázích, a ty vrátí až obnova:

```sh
docker compose up -d --wait                   # prázdný stack se starými hesly
scripts/offsite.sh list                       # vyber čas zálohy, např. 20261112T023000Z
scripts/offsite.sh download 20261112T023000Z  # → backups/20261112T023000Z/
scripts/restore.sh backups/20261112T023000Z   # databáze a soubory jsou zpět i se starými klíči
scripts/bootstrap.sh                          # připojí Chat k Bráně a doplní, co chybí
scripts/smoke.sh
```
