# Task Manager per macish

<img src="macish/icons/io.github.antoniopicone.TaskManager.svg" alt="" width="96">

Gestione delle attività per **macish**, una shell Quickshell su Hyprland: mostra
quanta memoria e CPU usano le app, le mette in pausa o le chiude.

È un fork di [avillagran/omarchy-task-manager](https://github.com/avillagran/omarchy-task-manager)
(v0.4.0) di Andrés Villagrán.

## Cosa fa

- **Barra della RAM a segmenti**, un colore per app, con la legenda dei processi
  in background.
- **Pausa e ripresa** di un'intera app (`cgroup.freeze`): a CPU ferma, il kernel
  può spostarne la memoria in zram/swap.
- **Chiusura** di un'app o di un singolo processo, anche cliccando sulla sua
  finestra.
- **Ricerca** per nome o PID e ordinamento per colonna.
- **Gestione automatica della memoria** (facoltativa): un servizio utente limita
  i processi in background quando la RAM scarseggia.
- Interfaccia in italiano, inglese, spagnolo, portoghese, francese e tedesco.
- Scorrimento con inerzia e rimbalzo ai bordi.

Non serve root.

## Requisiti

- Hyprland e Quickshell, con cgroup v2.
- `python3`: basta per il motore leggero.
- Facoltativo: Rust (`cargo`) per il motore completo, compilato in locale e senza
  dipendenze esterne.

## Installazione

```sh
git clone https://github.com/antoniopicone/task-manager
cd task-manager
./macish/install.sh              # aggiungere --governor per la gestione automatica
```

Lo script copia l'app in `~/.config/quickshell/taskmanager/` e installa il comando
`~/.local/bin/task-manager`, la voce di menu, le icone e il servizio.

Restano due passaggi a mano:

1. aggiungere a `~/.config/hypr/hyprland.lua` la regola di
   [`macish/hyprland.lua`](macish/hyprland.lua), che apre la finestra flottante e
   centrata;
2. se si vuole il pulsante nel pannello rapido, inserire
   [`macish/ControlCenter.snippet.qml`](macish/ControlCenter.snippet.qml) in
   `ControlCenter.qml`.

## Uso

`task-manager` apre e chiude la finestra.

| Tasto | Azione |
|---|---|
| `↑` `↓` | seleziona |
| `→` `←` | apre o chiude l'albero dei processi |
| `Invio` | porta in primo piano l'app |
| `Spazio` o `P` | pausa / riprendi |
| `X` o `Canc` | chiudi l'app |
| `K` | chiudi la finestra su cui si clicca |
| `/` | cerca |
| `O` | impostazioni |
| `R` | aggiorna |
| `Esc` | chiude |

Chiusa la finestra il programma esce, a meno che non ci siano app in pausa.

## Gestione automatica della memoria

```sh
systemctl --user enable --now task-manager-governor     # attiva
systemctl --user disable --now task-manager-governor    # disattiva
```

La pausa automatica delle app avviene solo se nelle impostazioni è acceso anche
il «Watchdog». Con carichi pesanti sulla memoria (modelli LLM, lavori sulla GPU)
conviene il profilo prudente (*Conservative*).

## Rimozione

Riprendere prima le app in pausa, poi:

```sh
systemctl --user disable --now task-manager-governor
rm -rf ~/.config/quickshell/taskmanager ~/.local/bin/task-manager \
  ~/.local/share/applications/task-manager.desktop \
  ~/.local/share/icons/hicolor/scalable/apps/io.github.antoniopicone.TaskManager.svg \
  ~/.config/quickshell/macish/icons/taskmanager-symbolic.svg \
  ~/.config/systemd/user/task-manager-governor.service
systemctl --user daemon-reload
```

Preferenze e cache sono in `~/.local/state/omarchy-task-manager/` e
`~/.cache/omarchy-task-manager/`.

## Struttura

    shell.qml                avvio come istanza Quickshell separata
    BarWidget.qml            finestra e logica dell'interfaccia
    Commons/, Ui/            adattatori al posto dei moduli di Omarchy
    KineticScroll.qml        scorrimento con inerzia
    i18n.json                traduzioni
    bin/                     motore Python, motore Rust e script
    macish/                  installazione e integrazione con il desktop
    tests/                   test del motore e dell'interfaccia

La palette in `Commons/Color.qml` è copiata dal tema di macish: se cambia quello,
va aggiornata. I file QML importano `QtQuick 6.11` con la versione esplicita,
altrimenti il singleton `Color` di Qt 6.12 copre quello di `Commons`.

## Licenza e crediti

MIT, vedi [LICENSE](LICENSE). Il progetto originale è di
[Andrés Villagrán](https://github.com/avillagran/omarchy-task-manager); la
mascotte Omi è un'idea di [@tahayvr](https://github.com/tahayvr).
