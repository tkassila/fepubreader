# fepubreader – Käyttöohje (Help)

Tämä opas kuvaa **fepubreader**-kirjanlukijan keskeiset toiminnot kirjahyllystä lukemiseen, ääneenlukuun (TTS) ja ylläpitoon.

---

## 1. Kirjahylly

- **Kirjan avaaminen:** Napauta kirjariviä tai viimeksi luetun kirjan korttia. Kirja avautuu suoraan edelliseen lukukohtaan (ja mahdolliseen TTS-kohtaan).
- **Tietojen muokkaus:** Pidä kirjariviä painettuna pitkään tai napauta rivin oikeassa reunassa olevaa **kynäikonia**.
- **Yksittäisen kirjan poisto:** Napauta rivin oikeassa reunassa olevaa **roskakori-ikonia** ja vahvista poisto (*Kyllä, poista*). Toiminto poistaa kirjatiedoston, kansikuvan, metatiedot ja lukukohdan.
- **Suodattimet ja kokoelmat:**
  - Yläpalkin siruilla voit suodattaa kirjoja (*Kaikki*, *Kesken*, *Suosikit*, *Luetut*) tai omien kokoelmien mukaan (`+ Kokoelma`).
  - Lajitteluvalikosta voit järjestää kirjat mm. lukuajankohdan, nimen, kirjailijan, tuontiajan, julkaisuvuoden, kustantajan, tagien tai sarjan mukaan.

### Kirjojen tuonti (`+` -ikoni)
- Voit tuoda `.pdf`-, `.epub`-, `.mobi`- ja `.prc`-tiedostoja laitteen muistista, kansiosta tai Google Drivesta / järjestelmän tiedostoselaimesta.
- `.mobi`- ja `.prc`-tiedostot muunnetaan automaattisesti EPUB-muotoon tuonnin tai skannauksen yhteydessä.

### `/Books`-kansio ja `calibre_metadata.json`
- Jos `/Books`-kansiossa on `calibre_metadata.json` (esim. `ReceiveCalibreBooks`-sovelluksesta), fepubreader lukee kirjojen metatiedot ensisijaisesti siitä.
- Jos tuot uusia kirjoja käsin ilman `calibre_metadata.json`-tietuetta, fepubreader lukee niiden sisäiset EPUB/PDF-metatiedot automaattisesti ja säilyttää ne myös tulevien JSON-päivitysten yli.
- Asetuksista (`⚙️`) voit vaihtaa **SAF-kansion** ja **suoraluvun (`/Books`)** välillä, hakea puuttuvat metatiedot, lukea kaikki metatiedot uudelleen tai tyhjentää koko `/Books`-kansion ja kirjahyllyn.

---

## 2. Metatietohaku (`🔍` kirjahyllyssä)

- Hakusivulla voit lisätä tai poistaa allekkaisia **hakukontrolleja** (ensimmäistä ei voi poistaa). Jokainen kontrolli rajaa edellisten tulosta (AND-haku).
- Valitse jokaiselle tekstikentälle haluamasi metatietokenttä (*Nimike*, *Kirjailija*, *Kustantaja*, *Sarja*, *Tagit*, *Kuvaus*, *Kieli*, *ISBN*, *Arvosana*, *Julkaisuvuosi* jne.).
- `Aa`-painike kytkee kirjainkoon erottelun päälle/pois.
- **Lyhyt painallus** tulosrivillä avaa/sulkee kirjan täydelliset metatiedot rivin alle.
- **Pitkä painallus** avaa kirjan suoraan lukemista varten.
- Jokaisella hakutulosrivillä on myös samat **muokkaus- (`✏️`) ja poistoikonit (`🗑️`)** kuin kirjahyllyssä.
- Hakusivu muistaa edellisen haun ja tulokset istunnon ajan, kun käyt lukemassa kirjaa ja palaat hakuun.

---

## 3. Kirjan lukeminen (EPUB ja PDF)

### Yläpalkin toiminnot (AppBar 2 rivillä)
- **1. rivi:** Takaisin-nuoli, kirjan otsikko ja sivunumero, **TTS Play/Pause**, **TTS Stop**, **Tekstihaku (`🔍`)** sekä **Koko näyttö (`±`)**.
- **2. rivi:** Teema ja ulkoasu (*Vaalea*, *Seepia*, *Yötila*, riviväli, fontti), **Kirjanmerkit ja muistiinpanot**, EPUB-zoom (`- % +`) sekä **2 näkymää (`2 s`)**.

### Koko näytön tila (`±`)
- Painamalla `±`-ikonia yläpalkista piilotat AppBarin, hakupalkin ja alareunan leijuvan TTS-palkin.
- Pieni puoliläpinäkyvä `±`-ikoni jää leijumaan suoraan sivusliderin alapuolelle oikeaan yläkulmaan — sitä painamalla palautat kaikki valikot takaisin.

### 2 näkymän tila (`2 s`)
- Jakaa ruudun kahteen itsenäiseen näkymään (**N1** ja **N2**), joilla voit selata saman kirjan eri kohtia (esim. tekstiä ja sisällysluetteloa tai viitteitä) rinnakkain.
- Näkymän napautus siirtää fokuksen kyseiseen näkymään (oranssi `N1` tai sininen `N2` -merkki), jolloin myös TTS-komennot ja leijuva TTS-ohjain kohdistuvat siihen.

### Sisällysluettelo, pienoiskuvat ja lähtökohtahistoria
- Sivusliderin vasemmalla puolella olevasta **sisällysluetteloikonista** avautuu navigointinäkymä, jonka yläosassa on **6 sivun 2-rivinen pienennetty sivulayout** ja vaakasuora sivuslideri — sivu vaihtuu vasta pienoiskuvan klikkauksesta.
- Sisällysluettelon ja hakemiston (indeksin) sivunumerolinkkien napautus hyppää suoraan kohteeseen (2 näkymän tilassa toiseen näkymään).
- Sivusliderin oikealla puolella oleva **historiaikoni** näyttää kyseisen näkymän **10 viimeistä lähtökohtaa**, joihin voit palata yhdellä napautuksella.

---

## 4. Tekstin valinta, valintayksiköt, kääntäminen ja kirjanmerkit

Kun maalaat tekstiä kirjassa (EPUB tai PDF), tekstin yläpuolelle avautuu **valkoinen toimintovalikko** ja näytön alareunaan **musta valintapaneeli**:
- **Loogiset valintayksiköt (`1 sana ▼`):** Napauta keskellä olevaa yksikkövalitsinta vaihtaaksesi yksiköksi **sana** (oletus), **lause**, **kappale** tai **otsikon kappaleet**. Lausevalinta ylittää yksittäiset rivinvaihdot ja tunnistaa tarkasti lauseen alun sekä lopetusmerkin.
- **Määrän säätö ja siirto (`<<`, `<`, `>`, `>>`):** `<` (*Vähennä*) ja `>` (*+ Laajenna*) muuttavat valitun yksikön kappalemäärää (`x` yksikköä), ja `<<` / `>>` siirtävät `x` yksikön laajuista maalausta vasemmalle tai oikealle.
- **Molemmat valikot näkyvissä yhdessä:** Valkoinen ylävalikko pysyy näkyvissä alavalikon säätimiä käytettäessä, ja molempien valikoiden toiminnot kohdistuvat päivitettyyn maalaukseen, kunnes suljet jommankumman valikon tai valitset toiminnon:
  - **Kopioi**, **Verkkohaku**, **Tekoälyhaku** (sis. äänihaun).
  - **Käännä / Sanakirja:**
    - **Google Kääntäjä:** Lähettää maalatun tekstin suoraan puhelimen Google Kääntäjä -sovellukselle niin, että sana/lause on valmiina käännettävänä (tai avaa selaimessa, jos sovellusta ei ole asennettu).
    - **Sanakirja.org** ja **Wiktionary:** Avaavat suoraan hakutuloksen valitulle sanalle.
  - **Lue tästä (TTS):** Aloittaa ääneenluvun täsmälleen maalatusta kohdasta ja jatkaa siitä eteenpäin.
  - **Kirjanmerkki:** Tallentaa kirjanmerkin, värillisen yliviivauksen tai muistiinpanon (vietävissä Markdown-muodossa).
  - **Metaotsikkoon:** Asettaa valitun tekstin kirjan otsikoksi kirjahyllyyn.

---

## 5. Ääneenluku (TTS)

- **Aloitus / Tauko / Jatko:** Napauta yläpalkin TTS-ikonia. Kun puhe on päällä tai tauolla, alareunaan ilmestyy leijuva TTS-ohjainpalkki (`-3 sanaa`, `Play/Pause`, keltainen `Puheasetukset`, `Stop`, `+3 sanaa` sekä vedettävä puhekohtaslideri).
- **Tauon aikana ja jatkettaessa:** Tauolla (Pause) vieritys, zoomaus ja muiden sivujen selailu ovat täysin vapaita, ja maalattu TTS-sana pysyy alkuperäisessä tauotuskohdassa. Painettaessa **Jatka puhetta** näkymä palaa automaattisesti takaisin tauotetulle sivulle ja sanalle ja jatkaa lukemista siitä.
- **Lopetus (`Stop`):** Pysäyttää puheen kokonaan ja poistaa TTS-maalauksen, minkä jälkeen selailu, sivun alusta aloittaminen sekä tekstin maalaus / `Lue tästä (TTS)` toimivat normaalisti nykyisestä kohdasta.
- **Kieli, puhenopeus ja uniajastin:** Avaa **pitämällä TTS-ikonia pohjassa** tai painamalla leijuvan TTS-palkin **keltaista ikonia**. Voit säätää nopeutta (`0.4x – 2.0x`), asettaa uniajastimen (*15 / 30 / 45 / 60 min* tai *Luvun loppuun*), vaihtaa kieltä/ääntä tai ladata puuttuvia offline-äänipaketteja.
- **2 näkymän TTS:** Kummallakin näkymällä (`N1` ja `N2`) on oma puhekohta ja sanakorostus; näkymät lukevat vuorotellen.
- **Käynnistys ja lukukohdan tallennus:** Poistuessasi kirjasta (myös tauko-tilassa) TTS-kohta tallentuu. Kun avaat sovelluksen uudelleen ja TTS oli päällä ennen poistumista, sovellus avautuu kirjahyllyyn odottamaan kirjavalintaasi. Kirjaa avattaessa tarkistetaan, oliko siinä TTS päällä: jos oli, siirrytään tallennettuun kohtaan ja jatketaan puhetta maalatusta sanasta; muuten avataan viimeksi selailtu lukukohta.

---

## 6. Varmuuskopiointi ja palautus

Kirjahyllyn asetuksista (`⚙️`) kohdasta **Varmuuskopiointi ja palautus (JSON)** voit viedä ja palauttaa lukukohdat, TTS-kohdat, kirjanmerkit, yliviivaukset, muistiinpanot, kokoelmat ja mukautetut metatiedot yhtenä JSON-tiedostona.
