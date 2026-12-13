# 0003 — Zálohy mimo server: servisní účet, sdílený disk, šifrování

**Stav:** přijato, 2026-11-12. Od 2026-11-26 do zapnutí v #8 byla kopie vypnutá, protože ještě neběžela proti
skutečnému Drive.

## Kontext
Noční záloha leží na serveru; když zmizí server, zmizí i ona. Škola má Google Workspace, takže kopie
jde na školní Google Drive přes rclone. Zálohy obsahují chaty všech zaměstnanců.

## Rozhodnutí
- Na Drive zapisuje **servisní účet** (robot s klíčem JSON) do **sdíleného disku** školy, ne osobní
  účet přes OAuth. Sdílený disk patří škole, ne člověku: kopie přežijí odchod kohokoli a přístup robota
  nevyprší se změnou hesla. Disk a robota zakládá správce Google Workspace.
- Před odesláním se zálohy **šifrují** (rclone `crypt`) heslem `OFFSITE_ENCRYPTION_PASSWORD` z `.env`,
  které vygeneruje `scripts/bootstrap.sh`. Google ani nikdo s přístupem k disku je nepřečte.
- Na Drive se drží posledních 30 záloh (podle jména složky); smazané končí v koši sdíleného disku.

## Důsledky
- **Bez hesla se ze zálohy na Drive nic neobnoví.** Heslo musí být ve správci hesel spolu s `.env`.
- Změna hesla znamená nahrát kopie znovu; staré jdou přečíst jen starým heslem.
- Návrat na osobní účet nebo bez šifrování znamená nové kopie a nový postup pro správce — proto ADR.

## Zvažované alternativy
- **Vyhrazený účet školy (např. `zalohy@skolagaudi.cz`) přihlášený do rclone přes OAuth.** Obejde se bez klíče
  servisního účtu, ale přístup visí na hesle a tokenu člověka a vyprší s jejich změnou. Odmítnuto; je to
  záložní cesta pro případ, že správce Workspace nesmí vytvořit klíč ani s výjimkou z politiky
  `iam.disableServiceAccountKeyCreation` jen pro projekt `skolagaudi-ai`. Pak vznikne nové ADR, které tohle nahradí.
