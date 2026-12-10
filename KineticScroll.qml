import QtQuick
import Quickshell

// Scorrimento con inerzia e rimbalzo per un Flickable (su Wayland li calcola il programma).
//  - sotto le dita: stessa corsa di macish e del browser;
//  - al rilascio: l'inerzia parte alla stessa velocità delle dita e decade con l'attrito di GTK
//    (come Nautilus ed emails), senza scalini;
//  - ai bordi: trascinando oltre il contenuto cede con resistenza, e un lancio che arriva in fondo
//    supera un poco il limite e torna indietro.
// Va dichiarato DENTRO il Flickable:  ListView { id: elenco; KineticScroll { target: elenco } }
MouseArea {
    id: root

    required property Flickable target
    property real wheelStep: 100                // pixel per scatto di rotella

    // QT_SCALE_FACTOR ingrandisce le unità di questa finestra
    readonly property real zoom: Math.max(0.5, Number(Quickshell.env("QT_SCALE_FACTOR")) || 1)
    // px del compositore per unità di touchpad (dopo lo scroll_factor 0.4 di Hyprland), come in macish
    readonly property real fingerGain: 6.875 / zoom

    readonly property real friction: 4          // 1/s, come GtkScrolledWindow
    readonly property real minSpeed: 80         // px/s: sotto, niente lancio
    readonly property real maxSpeed: 7000       // px/s
    readonly property real stopSpeed: 12        // px/s: il lancio è finito
    readonly property real window: 90           // ms di movimenti per misurare la velocità
    readonly property real resistance: 0.55     // quanto cede oltre il bordo (curva di Apple)
    readonly property real stiffness: 13        // 1/s: molla critica del ritorno

    readonly property bool flinging: fling.running
    readonly property bool busy: stroking || fling.running || bounce.running
    property bool stroking: false               // dita sul touchpad
    property var samples: []                    // {t, d}
    property real velocity: 0                   // px/s del lancio
    property real virtualY: 0                   // posizione delle dita, senza resistenza
    property real bounceOffset: 0
    property real bounceVelocity: 0
    property bool bounceTop: false
    property real wheelTarget: 0

    // Strato SOPRA il Flickable, non dentro il contenuto: la rotella e il touchpad arrivano solo qui.
    // Se li vedeva anche il Flickable, a fine gesto riportava il contenuto al punto di partenza.
    // Clic e hover passano sotto.
    parent: target
    anchors.fill: parent
    z: 1000

    function minY() { return target.originY - target.topMargin; }
    function maxY() { return Math.max(minY(), target.originY + target.contentHeight + target.bottomMargin - target.height); }
    function clamp(y) { return Math.max(minY(), Math.min(maxY(), y)); }
    function overshoot() {
        const y = target.contentY;
        return y < minY() ? y - minY() : y > maxY() ? y - maxY() : 0;
    }
    function band(x) { const h = Math.max(1, target.height); return h * (1 - 1 / (x * resistance / h + 1)); }
    function unband(y) { const h = Math.max(1, target.height); return h / resistance * (1 / (1 - Math.min(0.95, y / h)) - 1); }
    function rubber(v) {
        return v < minY() ? minY() - band(minY() - v) : v > maxY() ? maxY() + band(v - maxY()) : v;
    }
    function unrubber(y) {
        return y < minY() ? minY() - unband(minY() - y) : y > maxY() ? maxY() + unband(y - maxY()) : y;
    }

    function stop() {
        fling.stop();
        bounce.stop();
        wheelAnimation.stop();
        samples = [];
        stroking = false;
    }

    function begin() {
        stop();
        target.cancelFlick();
        virtualY = unrubber(target.contentY);
        stroking = true;
    }

    // velocità media degli ultimi movimenti; 0 se le dita si erano fermate prima di alzarsi
    function releaseVelocity() {
        const now = Date.now();
        const n = samples.length;
        if (n < 2 || now - samples[n - 1].t > 60) return 0;
        let first = n - 1;
        while (first > 0 && samples[n - 1].t - samples[first - 1].t <= window) first--;
        if (first === n - 1) first = n - 2;
        let d = 0;
        for (let i = first + 1; i < n; i++) d += samples[i].d;
        // eventi arrivati in blocco non devono gonfiare la velocità: almeno 7 ms l'uno
        const ms = Math.max(samples[n - 1].t - samples[first].t, 7 * (n - 1 - first));
        return d * 1000 / ms;
    }

    function release() {
        const v = releaseVelocity();
        samples = [];
        stroking = false;
        if (overshoot() !== 0) settle();
        else startFling(v);
    }

    function startFling(v) {
        if (Math.abs(v) < minSpeed) return;
        velocity = Math.max(-maxSpeed, Math.min(maxSpeed, v));
        pointer.armed = false;
        fling.restart();
    }

    // torna al bordo partendo da dove si trova, con la velocità data
    function springBack(v, top) {
        bounceTop = top;
        bounceOffset = target.contentY - (top ? minY() : maxY());
        bounceVelocity = v;
        bounce.restart();
    }
    function settle() { const o = overshoot(); if (o !== 0) springBack(0, o < 0); }

    // Il clic passa alle righe sotto: va rifiutato esplicitamente. Solo mentre scorre da sé viene
    // trattenuto, così il tocco che ferma il lancio non attiva la riga.
    acceptedButtons: Qt.AllButtons
    onPressed: mouse => {
        if (!fling.running && !bounce.running) { mouse.accepted = false; return; }
        stop();
        settle();
    }

    onWheel: wheel => {
        // niente da scorrere, o gesto solo orizzontale: passa a chi sta sotto
        if (maxY() - minY() < 1 || (wheel.angleDelta.y === 0 && wheel.angleDelta.x !== 0)) {
            wheel.accepted = false;
            return;
        }
        wheel.accepted = true;
        if (wheel.phase === Qt.NoScrollPhase) {           // rotella
            fling.stop();
            bounce.stop();
            const d = -wheel.angleDelta.y / 120 * wheelStep;
            if (d === 0) return;
            const from = wheelAnimation.running ? wheelTarget : target.contentY;
            wheelAnimation.stop();
            target.cancelFlick();
            wheelTarget = clamp(from + d);
            wheelAnimation.from = target.contentY;
            wheelAnimation.to = wheelTarget;
            wheelAnimation.start();
            return;
        }
        if (wheel.phase === Qt.ScrollBegin) {
            if (!stroking) begin();
            return;
        }
        if (wheel.phase === Qt.ScrollEnd) {               // dita sollevate (Qt lo manda due volte)
            if (stroking) release();
            return;
        }
        if (wheel.phase === Qt.ScrollMomentum) return;
        // angleDelta è 12 volte il valore di Wayland e non è arrotondato, a differenza di pixelDelta
        const unit = -(wheel.angleDelta.y !== 0 ? wheel.angleDelta.y / 12 : wheel.pixelDelta.y);
        if (unit === 0) return;
        if (!stroking) begin();
        const d = unit * fingerGain;
        const now = Date.now();
        samples = samples.filter(s => now - s.t < 200).concat([{ t: now, d: d }]);
        virtualY += d;
        target.contentY = rubber(virtualY);
    }

    // Le animazioni lavorano per differenze: se l'elenco si aggiorna e sposta il contenuto,
    // il movimento prosegue invece di interrompersi.
    FrameAnimation {
        id: fling
        onTriggered: {
            const dt = Math.min(frameTime, 0.05);
            const k = Math.exp(-root.friction * dt);
            const wanted = root.target.contentY + root.velocity * (1 - k) / root.friction;
            root.velocity *= k;
            if (wanted < root.minY() || wanted > root.maxY()) {
                // urto col bordo: la velocità che resta passa alla molla
                const top = wanted < root.minY();
                root.target.contentY = root.clamp(wanted);
                fling.stop();
                root.springBack(root.velocity, top);
                return;
            }
            root.target.contentY = wanted;
            if (Math.abs(root.velocity) < root.stopSpeed) fling.stop();
        }
    }

    FrameAnimation {
        id: bounce
        onTriggered: {
            const t = elapsedTime, w = root.stiffness;
            const offset = (root.bounceOffset + (root.bounceVelocity + w * root.bounceOffset) * t) * Math.exp(-w * t);
            const done = t > 0.12 && Math.abs(offset) < 0.5;
            root.target.contentY = (root.bounceTop ? root.minY() : root.maxY()) + (done ? 0 : offset);
            if (done) bounce.stop();
        }
    }

    NumberAnimation {
        id: wheelAnimation
        target: root.target
        property: "contentY"
        duration: 180
        easing.type: Easing.OutCubic
    }

    // pannello chiuso a metà di un gesto: la fine non arriverà
    onVisibleChanged: if (!visible) { stop(); target.contentY = clamp(target.contentY); }

    // Il puntatore che si muove vuol dire che le dita sono tornate sul touchpad: il lancio si ferma.
    // Il riferimento è la prima posizione vista DURANTE il lancio (quella di prima può essere vecchia).
    HoverHandler {
        id: pointer
        property bool armed: false
        property point origin
        onPointChanged: {
            if (!fling.running) return;
            if (!armed) { origin = point.scenePosition; armed = true; }
            else if (Math.hypot(point.scenePosition.x - origin.x, point.scenePosition.y - origin.y) > 6) fling.stop();
        }
    }
}
