# Mixer

<p align="center">
  <img src="Docs/icon-default.png" width="180" alt="Icona di Mixer, aspetto chiaro">
  <img src="Docs/icon-dark.png" width="180" alt="Icona di Mixer, aspetto scuro">
</p>

<p align="center">
  <a href="https://github.com/TommyPuruu/Mixer/releases/latest/download/Mixer.dmg"><b>Scarica Mixer per macOS (DMG)</b></a><br>
  macOS 15 o successivo · Apple Silicon e Intel
</p>

**Mixer** è un'app nativa per macOS che porta il controllo dell'audio oltre ciò che offrono il menu Suono e Configurazione MIDI Audio: volume generale e volume di ogni singola applicazione fino al **200 %**, guadagno dei microfoni, equalizzatore a 10 bande con controlli di tono, spazialità e tutte le impostazioni hardware di ogni dispositivo di uscita e ingresso, in un'unica finestra progettata secondo le Human Interface Guidelines di Apple.

Scritta interamente in Swift 6 e SwiftUI, con un motore DSP in C ottimizzato per il thread audio in tempo reale. Usa esclusivamente il font di sistema (SF Pro) e i simboli SF Symbols.

<p align="center">
  <img src="Docs/screenshot-mixer.png" width="820" alt="Pagina Mixer: volume generale e canali verticali delle app con livelli e lucchetti">
</p>
<p align="center">
  <img src="Docs/screenshot-equalizer.png" width="820" alt="Equalizzatore a 10 bande con curva di risposta, valori in dB e controlli di tono">
</p>
<p align="center">
  <img src="Docs/screenshot-menubar.png" width="280" alt="Pannello della barra dei menu: uscita, volume generale e canali delle app">
</p>
<p align="center"><sub>App, dispositivi e livelli di esempio.</sub></p>

---

## Funzionalità

### Mixer
- **Volume generale** dell'uscita attuale, con selezione rapida del dispositivo. A 0 % attiva anche il muto, perché molti dispositivi al minimo si sentono ancora.
- **Volume per applicazione**: ogni app che riproduce audio compare automaticamente, in un canale verticale con fader, indicatore di livello in tempo reale, silenziamento e lucchetto. Le app di sistema con processi ausiliari (browser, lettori web) vengono raggruppate sotto l'app principale.
- **Oltre il 100 %**: ogni app e ogni uscita ha il proprio lucchetto, che sblocca solo quell'elemento fino al 200 %. Richiudendolo, il valore torna entro il 100 %. Il guadagno extra passa attraverso un limitatore a −0,3 dBFS che evita la distorsione. Gli ingressi restano al massimo dell'hardware: superarlo richiederebbe un driver audio virtuale.
- **Microfoni**: guadagno hardware e silenziamento di ogni dispositivo di ingresso.
- **Livelli a basso consumo**: le app al 100 % vengono solo ascoltate, senza modificarne l'audio, e soltanto mentre il mixer è visibile sullo schermo.
- **Barra dei menu**: un mixer compatto con volume generale, scelta dell'uscita e canali delle app, disponibile anche a finestra chiusa.

### Dispositivi di uscita (cuffie, altoparlanti integrati, monitor HDMI/DisplayPort, Bluetooth, AirPlay, USB…)
Le impostazioni di **Configurazione MIDI Audio**:
- uscita predefinita e uscita per avvisi ed effetti sonori;
- volume, silenziamento e sorgente (ad esempio altoparlanti interni / cuffie);
- frequenza di campionamento, formato dello stream (canali, profondità in bit), sorgente clock;
- dimensione del buffer di I/O con la latenza risultante;
- volume e silenziamento **per canale**.

E in più, regolabili in tempo reale con slider:
- **Equalizzatore grafico a 10 bande** (31 Hz – 16 kHz) con curva di risposta calcolata dagli stessi filtri usati dal motore audio;
- **12 preimpostazioni** (Bassi potenziati, Voce, Loudness, Podcast, Notte, Altoparlanti piccoli…) compensate per non saturare;
- **Tono**: bassi (shelving 105 Hz), medi (1 kHz), alti (shelving 9 kHz);
- **Preamplificazione**, **bilanciamento**, **ampiezza stereo** e **audio mono**;
- **Limitatore** di protezione.

Le impostazioni sono memorizzate per dispositivo: collegando le cuffie si ritrova il loro equalizzatore.

### Dispositivi di ingresso
Ingresso predefinito, guadagno, silenziamento, sorgente, formato, buffer e livelli per canale.

---

## Architettura

```mermaid
flowchart LR
    subgraph UI["SwiftUI"]
        Root["RootView<br/>NavigationSplitView"] --> MixerV["MixerView"]
        Root --> DevV["Output / InputDeviceView<br/>EQ · Stereo · Formato · Canali"]
        Menu["MenuBarExtra"]
    end
    Store["MixerStore<br/>@Observable · @MainActor"]
    UI --> Store
    Store -->|listener Core Audio| HAL["Core Audio HAL<br/>dispositivi · processi · volumi"]
    Store --> Engine["RoutingEngine"]
    Engine -->|"CATapDescription<br/>mutedWhenTapped"| Taps["Process tap<br/>per app + globale"]
    Taps --> Agg["Dispositivo aggregato privato<br/>(uscita + tap, drift compensation)"]
    Agg -->|IOProc tempo reale| DSP["MixerDSP (C)<br/>mix · EQ biquad · M/S · limitatore"]
    DSP --> Out["Uscita hardware"]
```

- **Nessun driver, nessuna estensione di sistema.** Il volume per app e l'amplificazione oltre il 100 % usano i *process tap* di Core Audio (macOS 14.4+): l'audio delle app interessate viene silenziato alla sorgente, elaborato e riprodotto sul dispositivo di uscita tramite un dispositivo aggregato privato, invisibile alle altre app.
- **Motore DSP in C**: privo di allocazioni e di lock nel thread audio. I parametri passano dal thread principale con un *try-lock* non bloccante; guadagni e preamplificazione vengono interpolati a ogni ciclo per evitare scatti. Filtri biquad (RBJ Audio EQ Cookbook) in forma diretta trasposta II.
- **Elaborazione solo quando serve.** Se tutte le app sono al 100 %, il volume generale non supera il 100 % e gli effetti sono neutri, Mixer non crea alcun tap: l'audio va direttamente all'hardware e l'app non consuma CPU. Solo le app con volume diverso dal 100 % vengono intercettate singolarmente.
- **Basato su eventi.** Dispositivi, volumi, processi e uscita predefinita sono osservati con i listener di Core Audio, senza polling. Gli indicatori di livello si aggiornano a 30 fps, tramite Core Animation, solo mentre sono visibili.
- **Interfaccia mai in attesa dell'audio.** Volumi hardware, tap e salvataggi passano su code in background e di ogni controllo viene scritto solo il valore più recente. Dopo l'ultima modifica i tap restano attivi per 3 secondi, così attraversare il 100 % avanti e indietro non ricostruisce il circuito.
- **Sicuro per impostazione predefinita.** Senza il permesso *Registrazione audio di sistema* Mixer non intercetta nulla, così nessuna app viene silenziata per errore. Alla chiusura (o in caso di arresto) i tap privati vengono rimossi e macOS riprende a riprodurre ogni app normalmente.

### Prestazioni
Catena completa (4 app, EQ a 13 filtri, M/S, limitatore) su un ciclo di 512 campioni a 48 kHz: **≈ 28 µs in Debug, 0,26 % del tempo reale** di un core (misurato dal test `testRenderCostWithEveryEffectOn`).

### Struttura del progetto

| Percorso | Contenuto |
|---|---|
| `Sources/DSP` | Motore audio in C (`MixerDSP.c/.h`) |
| `Sources/Audio` | Wrapper Core Audio, dispositivi, processi, permesso, `RoutingEngine` |
| `Sources/Model` | `MixerStore`, effetti per dispositivo e preimpostazioni, regole dei volumi |
| `Sources/UI` | Viste SwiftUI e componenti |
| `Tests` | 43 test XCTest: DSP, EQ, limitatore, prestazioni, regole dei volumi, scritture hardware, persistenza |
| `Resources/AppIcon.icon` | Icona Liquid Glass di Icon Composer, con variante chiara e scura |
| `Tools/render-icon.sh` | Esporta le anteprime dell'icona in `Docs/` |

---

## Requisiti
- macOS 15 o successivo, Apple Silicon o Intel
- Xcode 16 o successivo e [XcodeGen](https://github.com/yonaskolb/XcodeGen) per compilare

## Installazione
[Scarica `Mixer.dmg`](https://github.com/TommyPuruu/Mixer/releases/latest/download/Mixer.dmg), aprilo e trascina **Mixer** in **Applicazioni**. L'app non è autenticata da Apple: al primo avvio macOS la blocca, e per aprirla scegli **Apri comunque** in Impostazioni di Sistema › Privacy e sicurezza.

Al primo utilizzo di una funzione che elabora l'audio, macOS chiede il permesso di **registrare l'audio di sistema** (Impostazioni di Sistema › Privacy e sicurezza › Registrazione audio dello schermo e del sistema). L'audio viene elaborato solo in memoria su questo Mac: non viene mai registrato né inviato altrove.

## Compilazione
```bash
cp local.env.example local.env   # inserisci il tuo Team ID (e il percorso di Xcode se non è in /Applications)
./build.sh                       # build Debug
./test.sh                        # test
./make-dmg.sh                    # build Release + DMG accanto alla cartella del progetto
```
Il progetto Xcode viene generato da `project.yml`.

## Limiti noti
- Il guadagno dei **microfoni** arriva al 100 % dell'hardware: portarlo oltre richiederebbe un dispositivo audio virtuale (driver HAL) che le altre app selezionino come ingresso.
- Volume generale oltre il 100 %, volume per app ed effetti vengono applicati all'**uscita attualmente in uso**; per gli altri dispositivi gli effetti si attivano quando diventano l'uscita.
- I tap producono un mix stereo: sui dispositivi multicanale l'audio elaborato esce sui primi due canali.

## Icona
L'icona è un documento di **Icon Composer** (`Resources/AppIcon.icon`) in stile Liquid Glass: due gruppi di vetro (binari e manopole dei fader) con illuminazione, riflessi e rifrazione gestiti dal sistema. Le manopole sono lenti traslucide: il binario sottostante si piega e si riflette al loro interno. Ha due varianti che macOS sceglie in automatico: chiara, con fader in vetro viola su fondo lavanda, e scura, con manopole in vetro chiaro su binari viola. Il glifo è disegnato appositamente in SVG: la licenza dei simboli SF Symbols non ne consente l'uso nelle icone delle app.

## Riconoscimenti
SF Pro e SF Symbols, usati nell'interfaccia, sono di Apple Inc. Progetto personale, non affiliato ad Apple.

## Licenza
© 2026 TommyPuruu. **Tutti i diritti riservati.** Il codice è pubblico solo per consultazione: copia, modifica, distribuzione e riutilizzo richiedono l'autorizzazione scritta dell'autore. Vedi [LICENSE](LICENSE).
