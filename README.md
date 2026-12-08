# WinTweak

Pannello di personalizzazione per Windows 10 e 11: privacy, interfaccia e prestazioni, con backup automatico e ripristino completo.

## Cosa fa

Un'interfaccia grafica con le modifiche divise per categoria. Selezioni le voci, premi **Applica** e WinTweak:

1. crea un punto di ripristino di sistema (se attivo);
2. esporta le chiavi di registro interessate in file `.reg`;
3. registra il valore precedente di ogni impostazione in `state.json`;
4. applica solo ciò che hai scelto.

Con **Ripristina backup** ogni valore torna esattamente com'era: le chiavi create vengono rimosse, quelle modificate riportate al valore originale, i servizi alla modalità di avvio precedente.

## Contenuto

| Categoria | Voci |
| --- | --- |
| Privacy | telemetria, ID pubblicitario, cronologia attività, suggerimenti nella ricerca, app promosse, servizi DiagTrack e dmwappushservice |
| Interfaccia | estensioni dei file visibili, menu contestuale classico di Windows 11 |
| Prestazioni | animazioni ridotte, Game DVR disattivato |
| Sistema | percorsi lunghi, rimozione app preinstallate |

## Installazione

Serve Windows 10 o 11 e PowerShell 5.1 (già incluso).

1. Scarica `WinTweak-Setup.exe` dalla sezione **Releases** del repository (oppure usa **Code -> Download ZIP**).
2. Esegui l'installer: crea la voce nel menu Start e sul desktop. Se preferisci la versione portabile, estrai lo zip.
3. Tasto destro su `WinTweak.ps1` → **Esegui con PowerShell**. Se Windows blocca lo script:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\WinTweak.ps1
```

Lo script chiede l'elevazione amministratore da solo.

## Uso da riga di comando

```powershell
# elenco delle voci, senza modificare nulla
.\WinTweak.ps1 -List

# applica un preset
.\WinTweak.ps1 -Preset Privacy
.\WinTweak.ps1 -Preset Gaming

# voci singole
.\WinTweak.ps1 -Tweak telemetry-off,file-ext

# prova senza modificare nulla: mostra solo cosa verrebbe fatto
.\WinTweak.ps1 -Preset Privacy -DryRun

# annulla l'ultimo intervento
.\WinTweak.ps1 -Restore

# annulla un backup specifico
.\WinTweak.ps1 -Restore -BackupPath "C:\ProgramData\WinTweak\backups\20261208-143000-Privacy"
```

Preset disponibili: `Privacy`, `Gaming`, `Minimal`, `Performance`.

## Dove finiscono i backup

`C:\ProgramData\WinTweak\backups\<data>-<preset>\`

Dentro trovi `state.json` (valori precedenti) e i file `.reg` esportati. Non cancellare la cartella finché non sei soddisfatto delle modifiche.

## Sicurezza

- Ogni voce è dichiarativa nel catalogo `catalog/tweaks.json`: nessun comando arbitrario, solo chiavi di registro, servizi e pacchetti app.
- Prima di applicare viene creato un punto di ripristino (Windows ne consente uno ogni 24 ore; se non riesce, lo segnala e prosegue con il backup su file).
- Le app rimosse non si ripristinano dallo script: si reinstallano dal Microsoft Store.
- Lo script richiede privilegi di amministratore e va letto prima di eseguirlo: è codice aperto, non un installer firmato.

## Sviluppo

Il catalogo è la parte da modificare: aggiungi un oggetto in `catalog/tweaks.json` con `id` univoco, categoria, preset e azioni. Nessuna modifica al codice è necessaria.

Tipi di azione supportati:

- `registry`: `hive`, `path`, `name`, `value`, `kind` (`DWord`, `String`, `ExpandString`, `Binary`)
- `service`: `name`, `startup` (`Disabled`, `Manual`, `Automatic`), `stop`
- `appx`: `patterns` (nomi o wildcard dei pacchetti)

La CI su GitHub Actions valida il JSON ed esegue PSScriptAnalyzer su Windows a ogni push.

## Licenza

MIT.
