// Input → animation state → render. The native app calls `window.cat.*`.
'use strict';
(() => {
  const { V, mix, clamp, approach, smooth } = K;
  const { camera, scene, renderer, keyboard, mouseProp, cat, cup, life, sound } = K;
  // In dev the clock can be frozen and stepped (`cat.freeze()` / `cat.step(s)`) to film motion frame by frame.
  let frozen = null;
  const now = () => frozen ?? performance.now() / 1000;

  const { Spring } = K;
  // `role`: 'both', or with two cats 'keys' (this one only types) and 'mouse' (this one only works
  // the mouse). `persist`: whether this cat writes the shared memory.
  const opts = { privacy: false, sleepAfter: 60, sound: false, festival: true, cup: true, pomodoro: false,
    role: 'both', persist: true, outfit: null };
  const S = {
    lastInput: now(), lastKey: -100, lastMouse: -100, mouseDown: false,
    musicPlaying: false, musicLocked: false, musicListening: false, lastDeskInput: now(), deskKeys: new Set(), deskMouseDown: false,
    nativeMusicIdle: null, nativeMusicHeld: false, nativeMusicAt: -100, musicForcedUntil: -100, musicPoseReport: '', musicBPM: 120, musicPhase: 0, musicPhaseAt: now(),
    cursor: null, cursorSeen: -100, petting: false, petUntil: 0, petX: 0,
    sleep: 0, asleep: false, wakeAt: -100, sleepBreathPhase: 0, lieBreathPhase: 0, nextBlink: now() + 3, nextZ: 0,
    rub: 0, busyUntil: now() + 2, lastPaw: 'R', hit: 'none',
    // How worked up the cat is (fast typing, quick mouse moves): wider pupils, livelier tail.
    excite: 0, strokes: [], tailPhase: 0,
    // An idle fidget: { kind, t0, dur, side }.
    act: null, nextAct: now() + 4,
    // Irritation, 0..1, from key mashing, very fast typing, petting for too long or being woken
    // up. Past a threshold the cat is `cross`: it thumps its tail on the desk until it calms.
    annoy: 0, cross: false, crossSince: 0, thumpPhase: 0, thumpLift: 0, lastSlam: 0, petStart: -1,
    // Fast pointer movement makes the cat curious instead, like a cat watching a laser dot: eyes
    // wide, round pupils, ears up and forward, head cocked, tail tip twitching. `moves` holds
    // recent [time, distance] samples for the pointer speed; `curiousUntil` keeps it watching a
    // while after the pointer stops.
    moves: [], mouseSpeed: 0, curiousUntil: -100,
    // A longer scripted episode (push the cup, stretch, nudge, swat): { kind, t0, dur, ... }.
    // Only one runs at a time; most end early on input.
    scene: null, nextPush: now() + 90, nextNudge: 0, keysQuietSince: now(),
    // Yawning runs alongside everything else, since it only moves the face.
    yawn: null, yawnAt: 0, stretchUntil: 0, nextNightYawn: now() + 60, nightSaidAt: 0,
    // Lying down: where ('board', sprawled over the keys, is the only place), set when it lies down.
    // `sleepPose` is picked on falling asleep: loaf, curl, tuck (paws tucked under) or board.
    lieAt: 'board', sleepPose: 'loaf',
    // Purring when petted (or, once you are close, when the pointer rests by its head).
    purr: 0, breath: 0, nextHeart: 0, rubCursor: false, lastPetDown: -100, blinkAskAt: 0,
    // Keyboard shortcuts it recognises.
    mods: new Set(), backs: [], lastOops: -100, clip: null,
    // Wall-clock bookkeeping (Date.now(), ms) for breaks, greetings and the memory.
    lastInputWall: 0, workStart: Date.now(), nag: null, lastWall: Date.now(),
    greetPending: false, sulkUntil: 0, sulkPet: 0,
    pomo: null, friend: null, rec: null, lying: null,
    // Small signs of life that run under everything else: an ear flicking at nothing, the weight
    // moving from one haunch to the other now and then.
    twitch: null, nextTwitch: now() + 3, lean: 0, nextLean: now() + 6, dream: null, nextDream: 0,
    // At the keyboard: when you last typed, the paw held up at you ({ t0, last }), its own go at
    // typing ({ t0, dur, next, side, up }), and when it may have another.
    lastUserKey: -100, stop: null, play: null, nextPlay: 0,
  };
  const effects = [];
  // Pose springs. Gaze is quickest, then the head, then the body, like a real cat whose eyes
  // lock on first and whose body catches up last; damping under 1 gives a touch of follow-through.
  const P = {
    padLean: new Spring(0, 3.6, 1), // small weight shift, not arm stretching
    shift: new Spring(0, 1.8, 0.72),     // sideways bend of the chest towards the busy paw
    hunch: new Spring(0, 1.6, 0.8),      // leaning forward over the board
    squash: new Spring(0, 2.2, 0.55),    // loafing down, plus the little dip on each key strike
    yaw: new Spring(0, 2.6, 0.7),
    pitch: new Spring(-0.28, 2.4, 0.68),
    roll: new Spring(0, 2.2, 0.6),
    gazeX: new Spring(0, 7, 0.9),
    gazeY: new Spring(0, 7, 0.9),
    ears: new Spring(0, 5, 0.35),
    cross: new Spring(0, 1.6, 0.9),
    curious: new Spring(0, 3.5, 0.75),   // quick to light up, a slight overshoot reads as a start
    desk: new Spring(0, 9, 0.35),        // the desk hop when the tail slams down
    lie: new Spring(0, 1.5, 0.8),        // 0 sitting up, 1 lying on its side
    tailLie: new Spring(0, 1.4, 0.7),    // the tail flops down after the body
    melt: new Spring(0, 0.3, 1),         // lying, 0 still holding itself, 1 settled into the pose (see LIE)
    doze: new Spring(0, 0.4, 1),         // lying, 0 the awake pose, 1 the asleep one
    purr: new Spring(0, 1.2, 1),
    flinch: new Spring(0, 4, 0.5),       // swatted by the other cat
    hunt: new Spring(0, 3, 0.8),         // locked onto something it means to bat: still, ears up
  };
  // Paw 'L' is on screen left (the cat's right) and also works the mouse.
  const paws = {
    L: { side: -1, pos: V(-0.36, 0.26, 0.68), from: V(), key: null, t0: -100, dur: 0.08, down: false },
    R: { side: 1, pos: V(0.36, 0.26, 0.68), from: V(), key: null, t0: -100, dur: 0.08, down: false },
  };
  for (const p of Object.values(paws)) {
    Object.assign(p, { spring: new Spring(p.pos, 3.2, 0.78), last: p.pos.clone(), hang: 0, limp: 0, elbow: { at: V(), k: 0 }, elbowWant: null,
      aim: { toes: V(0, 0, 1), top: V(0, 1, 0), k: 0 }, aimWant: null });
  }
  // The paw held up to stop you typing: toes up, the sole to you.
  const STOP_AIM = { toes: V(0.1, 1, 0.15), top: V(0, -0.3, -1) };
  // Washing: the right paw held up to the mouth, toes up and in, the beans to the face and its
  // back to you. `lick` is each lick, 0..1: the head dips into it as the paw presses up.
  const GROOM_AIM = { toes: V(-0.35, 1, -0.2), top: V(0.3, 0, 1) };
  const lick = t => 0.5 - 0.5 * Math.cos(t * 11);
  // Where its elbow rests meanwhile, on the left end of the keys.
  const STOP_ELBOW = V(-0.62, 0.32, 0.86);
  // The tail presses the space bar: it swings over in `dur`, the key goes down when the tip lands
  // (`landAt`), and the tail hovers there a while in case more spaces follow before curling back.
  const tailTap = { key: null, t0: -100, dur: 0.18, from: 0, down: false, landAt: -100, reach: 0, hover: 0.12, tip: V() };
  const popups = [], zs = [];
  const tmp = V(0, 0, 0), tmp2 = V(0, 0, 0), tmp3 = V(0, 0, 0);
  const ray = new THREE.Raycaster(), ndc = new THREE.Vector2();
  const MODS = new Set(['MetaLeft', 'MetaRight', 'ControlLeft', 'ControlRight']);
  // The lying pose, drawn from the user's sticker sheet (黑猫键盘日常贴纸图鉴): a chibi black
  // cat whose lying body is one round soft shape, with short stubby legs ending in big white
  // mittens, pink beans on the soles, and the tail standing up out of it in a hooked curl.
  // What makes them read: the outline stays one round mound with the head, the paws and the tail
  // standing out of it; whatever it lies on flattens the underside (cat.js does that against
  // `floor`); and the paws say what it is doing: spread on the keys, or one held up so you see
  // the beans.
  // A cat gets into it in stages: it lies down still holding itself (`loaf`), then settles into
  // the pose over a few seconds, one part after another (MELT): `awake` or `asleep`, which it
  // blends between as it dozes off. Each stage gives, in world space:
  // - `path`: the spine, from the end of the rump to past the neck; `side`: the cat's left at the
  //   hips and at the neck; `kS`, `kF`: the cross-section (see cat.js `lying`).
  // - `head`: where the middle of the head rests; `roll`: how far it is tipped over (+ is towards
  //   screen left), face still turned to you; `pitch`: how far it looks down.
  // - `paws`: the front paws (the wrists) [screen left, screen right]; `hang`: how limp each wrist
  //   is; `aims`, for paws turned on purpose: where their toes point and their tops face.
  // - `hind`: where each hind leg bends (`knee`) and its `paw`, optionally `toes` and `top` as
  //   above; `tail`: where the tail lies, after the root.
  // 'board', 霸占键盘: lying on the desk right behind the keyboard, facing you, chin on the keys
  // and a front paw on each end of the board, so the keyboard is plainly its now; the body a loaf
  // going back to the right, tail up with a hook at the tip. It gets there from 盯着键盘: down on
  // its elbows over the keys, rump and tail up, looking at the keys (`loaf`). Asleep it lies the
  // same way, the head a little lower and the tail down round its side.
  const LIE = {
    board: {
      lead: 0.6,
      loaf: {
        path: [V(0.5, 0.86, -0.5), V(0.42, 0.9, -0.34), V(0.3, 0.84, -0.12), V(0.17, 0.7, 0.1), V(0.06, 0.55, 0.3),
          V(-0.02, 0.46, 0.45), V(-0.06, 0.43, 0.54)],
        side: [V(1, 0, 0), V(1, 0, 0)], kS: [1.0, 0.95], kF: [0.88, 0.85],
        head: V(-0.14, 0.64, 0.86), roll: 0.22, pitch: 0.28,
        paws: [V(-0.4, 0.25, 0.98), V(0.26, 0.25, 1.04)], hang: [0, 0],
        hind: [{ knee: V(0.1, 0.3, 0.02), paw: V(0.05, 0.06, -0.08) }, { knee: V(0.78, 0.3, -0.05), paw: V(0.74, 0.06, -0.12) }],
        tail: [V(0.8, 0.94, -0.58), V(0.98, 1.14, -0.58), V(1.02, 1.38, -0.56), V(0.9, 1.55, -0.54), V(0.73, 1.52, -0.52)],
      },
      awake: {
        path: [V(0.8, 0.44, -0.55), V(0.66, 0.5, -0.4), V(0.48, 0.52, -0.2), V(0.3, 0.5, 0.02), V(0.14, 0.47, 0.24),
          V(0.03, 0.45, 0.4), V(-0.03, 0.45, 0.5)],
        side: [V(0.87, 0, 0.5), V(0.95, 0, 0.3)], kS: [1.1, 1.0], kF: [0.84, 0.82],
        head: V(0.0, 0.67, 0.84), roll: 0, pitch: -0.05,
        paws: [V(-0.52, 0.25, 1.0), V(0.58, 0.25, 1.04)], hang: [0, 0],
        hind: [{ knee: V(0.24, 0.28, -0.05), paw: V(0.2, 0.06, -0.16) }, { knee: V(0.96, 0.28, -0.12), paw: V(0.94, 0.06, -0.24) }],
        tail: [V(1.1, 0.58, -0.62), V(1.24, 0.8, -0.62), V(1.26, 1.04, -0.6), V(1.14, 1.2, -0.58), V(0.98, 1.17, -0.56)],
      },
    },
  };
  // Asleep on the board the head sinks a little between the paws and the tail comes down round
  // its side.
  LIE.board.asleep = { ...LIE.board.awake, head: V(0.0, 0.64, 0.82), pitch: 0.04, kF: [0.8, 0.78],
    tail: [V(0.98, 0.3, -0.5), V(1.12, 0.2, -0.28), V(1.16, 0.16, -0.02), V(1.06, 0.15, 0.2), V(0.88, 0.15, 0.3)] };
  // Lying and cross: the tail along the desk out to the right of the rump (see `update`).
  const THUMP_LIE = [V(1.18, 0.3, -0.52), V(1.36, 0.12, -0.38), V(1.48, 0.06, -0.2), V(1.54, 0.05, -0.02), V(1.56, 0.05, 0.14)];
  // When each part lets go, over the settling (0..1): the body first, then the head goes down, a
  // front paw slides into place, the other, the tail and last the hind legs.
  const MELT = { body: [0, 0.7], head: [0, 0.6], near: [0.15, 0.55], far: [0.35, 0.8], tail: [0.25, 0.85], hind: [0.4, 0.95] };
  const melted = (part, m) => smooth(MELT[part][0], MELT[part][1], m);
  const stageOf = () => ({
    path: LIE.board.loaf.path.map(() => V()), side: [V(), V()], kS: [1, 1], kF: [1, 1], head: V(), roll: 0, pitch: 0,
    paws: [V(), V()], hang: [0, 0], aims: [0, 1].map(() => ({ toes: V(), top: V() })), aimed: false,
    hind: [0, 1].map(() => ({ knee: V(), paw: V(), toes: V(), top: V(), aimed: false })), tail: LIE.board.loaf.tail.map(() => V()),
  });
  // Writes stage A blended towards B into `out`; `k` gives the blend for each part.
  function blendStage(A, B, k, out) {
    const kb = k('body'), kh = k('hind'), kt = k('tail'), kd = k('head');
    // A stage blended earlier carries its flags; a stage from LIE has them if it has the parts.
    out.aimed = 'aimed' in A ? A.aimed : !!A.aims;
    A.path.forEach((q, i) => out.path[i].lerpVectors(q, B.path[i], kb));
    for (const j of [0, 1]) {
      out.side[j].lerpVectors(A.side[j], B.side[j], kb).normalize();
      out.kS[j] = mix(A.kS[j], B.kS[j], kb);
      out.kF[j] = mix(A.kF[j], B.kF[j], kb);
      const a = A.hind[j], b = B.hind[j], o = out.hind[j];
      for (const q of ['knee', 'paw']) o[q].lerpVectors(a[q], b[q], kh);
      o.aimed = 'aimed' in a ? a.aimed : !!a.toes;
      if (o.aimed) { o.toes.lerpVectors(a.toes, b.toes, kh); o.top.lerpVectors(a.top, b.top, kh); }
      const kp = k(j ? 'near' : 'far');
      out.paws[j].lerpVectors(A.paws[j], B.paws[j], kp);
      out.hang[j] = mix(A.hang[j], B.hang[j], kp);
      if (out.aimed) for (const q of ['toes', 'top']) out.aims[j][q].lerpVectors(A.aims[j][q], B.aims[j][q], kp);
    }
    A.tail.forEach((q, i) => out.tail[i].lerpVectors(q, B.tail[i], kt));
    out.head.lerpVectors(A.head, B.head, kd);
    out.roll = mix(A.roll, B.roll, kd);
    out.pitch = mix(A.pitch, B.pitch, kd);
    return out;
  }
  // The pose it is settling into (awake or asleep, as far as it has dozed off), and where it is now.
  // Lying down already asleep (`calm`) it goes straight into the pose.
  const restStage = stageOf(), lieStage = stageOf();
  function poseNow(L, m, doze, calm) {
    blendStage(L.awake, L.asleep, () => doze, restStage);
    return blendStage(calm ? restStage : L.loaf, restStage, part => melted(part, m), lieStage);
  }
  Object.assign(cat.lying, {
    path: lieStage.path.map(() => V()), side: [V(), V()], kS: [1, 1], kF: [1, 1],
    hind: [0, 1].map(() => ({ knee: V(), paw: V(), toes: null, top: null })), tail: lieStage.tail.map(() => V()),
    floor: (x, z) => keyboard.surfaceAt(x, z),
  });
  // Writes a stage into `cat.lying`, in body space about `origin`.
  function shapeLying(st, lead, origin) {
    const o = cat.lying;
    o.lead = lead;
    st.path.forEach((q, i) => o.path[i].subVectors(q, origin));
    for (const j of [0, 1]) {
      o.side[j].copy(st.side[j]);
      o.kS[j] = st.kS[j];
      o.kF[j] = st.kF[j];
      const h = o.hind[j], s = st.hind[j];
      for (const q of ['knee', 'paw']) h[q].subVectors(s[q], origin);
      h.toes = s.aimed ? s.toes : null;
      h.top = s.aimed ? s.top : null;
    }
    st.tail.forEach((q, i) => o.tail[i].subVectors(q, origin));
  }
  const headLie = new THREE.Quaternion(), headLieEuler = new THREE.Euler();
  const chinAt = [V(), V(), V()];
  // Lying down takes steps, as a cat does it. At the keyboard: it leans over and puts its front
  // paws out onto the keys one after the other, then lowers itself, chest first, stays down on
  // its elbows staring at the keys a moment (STARE) and only then settles. `FLOP` is when the
  // body goes down, in seconds from the start.
  const FLOP = { board: 0.6 }, STARE = 2.2;
  const post = message => window.webkit?.messageHandlers?.cat?.postMessage(message);

  // Adds irritation; it only starts to fade a couple of seconds after the last poke. Switched off
  // in the settings, nothing irritates the cat (the 试试 button still forces it).
  function poke(amount, t, force = false) {
    if (!TUNING.annoyOn && !force) return;
    S.annoy = clamp(S.annoy + amount, 0, 1);
    S.lastPoke = t;
  }

  function wake(t) {
    // Wake is an edge, not a per-input effect. Repeated HID/mouse reports
    // while the sleep blend decays must not restart the head shake or anger.
    if (S.asleep) {
      S.wakeAt = t;
      poke(TUNING.wakeAnnoy / 100, t);
      S.yawnAt = t + (S.lying ? 1.25 : 0.55);
      S.dream = null;
      S.twitch = null;
      S.nextTwitch = t + 3;
      S.nextDream = t + 6;
    }
    S.asleep = false;
    S.lastInput = t;
    // Springs need a couple of seconds at full frame rate to settle after any input.
    S.busyUntil = t + 3;
    S.act = null;
    S.nextAct = t + 4 + Math.random() * 4;
    if (S.scene && !catchPush(t)) endScene(t, true);
  }

  // Bookkeeping for any real input: the work session for break reminders, greetings, stats.
  function noteInput(kind) {
    deskActivity();
    const w = Date.now();
    if (S.lastInputWall && w - S.lastInputWall > 3 * 3600e3) S.greetPending = true;
    // A gap of three minutes or more counts as a break; the work session starts over.
    if (!S.lastInputWall || w - S.lastInputWall > 180e3) S.workStart = w;
    S.lastInputWall = w;
    if (kind === 'key') life.add('keys');
    if (S.greetPending && S.sulkUntil < now()) {
      S.greetPending = false;
      say(new Date().getHours() < 11 ? '早呀' : '回来啦', 2.4);
      heart(now());
    }
  }

  // Music is a presentation state, never a reason to disable input or statistics.
  const MUSIC_IDLE = 5;
  function beatPhase(t) { return S.musicPhase + (t - S.musicPhaseAt) * S.musicBPM / 60; }
  function applyDeskVisibility() {
    const hidden = !!window.DeskCatNintendo?.showController || S.musicListening;
    keyboard.group.visible = !hidden && opts.role !== 'mouse';
    mouseProp.setVisible(!hidden && opts.role !== 'keys');
  }
  function setListening(on, t = now()) {
    if (S.musicListening === on) return;
    S.musicListening = on;
    applyDeskVisibility();
    if (on) {
      if (S.scene) endScene(t, true);
      S.act = null;
      S.nag = null;
      S.lying = null;
      S.stop = null;
      S.stretchUntil = 0;
      S.yawn = null; S.yawnAt = 0;
      S.asleep = false; S.sleepPose = 'loaf';
      S.annoy = 0; S.cross = false; S.curiousUntil = -100;
      S.lastKey = -100; S.lastMouse = -100;
      S.keysQuietSince = t;
      S.sleep = 0;
      P.lie.set(0); P.melt.set(0); P.doze.set(0); P.tailLie.set(0);
      clearDeskInputVisuals();
      clearSpeechBubble();
    }
    S.busyUntil = Math.max(S.busyUntil, t + 1);
    renderCapsLockState();
  }
  function deskActivity(t = now()) {
    S.lastDeskInput = t;
    // Native HID idle is authoritative when available. Animation callbacks can
    // include synthesized releases, accumulated motion, and repeated reports.
    if (S.musicLocked || (S.nativeMusicIdle !== null && t-S.nativeMusicAt < 1)) return;
    if (t < S.musicForcedUntil) return;
    if (S.musicListening) setListening(false, t);
  }
  function updateMusicPose(t) {
    const native = S.nativeMusicIdle !== null && t-S.nativeMusicAt < 1;
    const forced = t < S.musicForcedUntil;
    const idle = native ? S.nativeMusicIdle + Math.max(0,t-S.nativeMusicAt) : t-S.lastDeskInput;
    const held = native ? S.nativeMusicHeld : (S.deskMouseDown || S.deskKeys.size || S.rawPadActive);
    const game = !!window.DeskCatNintendo?.showController;
    const wanted = S.musicPlaying && !opts.privacy && !game &&
      (S.musicLocked || forced || (!held && !S.petting && idle >= MUSIC_IDLE));
    setListening(wanted, t);
    if (wanted) {
      S.asleep = false;
      S.busyUntil = Math.max(S.busyUntil, t + 0.2);
    }
    const status = !S.musicPlaying ? '未开启' : opts.privacy ? '隐私模式' :
      game ? '手柄模式优先' : wanted ? (S.musicLocked ? '正在听歌 · 外设隐藏 · 后台统计' : '正在听歌 · 外设已收起') :
      held ? '检测到按住的键鼠' : S.petting ? '正在互动' : '等待键鼠空闲';
    if (status !== S.musicPoseReport) {
      S.musicPoseReport = status;
      post({ musicPose: status });
    }
  }

  function mousing(t) { return !S.musicListening && !S.asleep && !window.DeskCatNintendo?.showController && opts.role !== 'keys' && (S.mouseDown || (S.pointerDevice === 'trackpad' && S.rawPadActive) || t - S.lastMouse < 1.4); }
  // Lying over the keys to make you take a break: your keys still go in under it, its paws stay put.
  function blocking() { return !!S.nag; }
  // 敲键盘 (see `update`) holds down one key at a time; whatever ends the play lets it back up,
  // or the key stays down and its label never fades.
  function releasePlayKey(pl) { pl.up.k.down = false; paws[pl.up.side].down = false; pl.up = null; }
  function endPlay() { if (S.play && S.play.up) releasePlayKey(S.play); S.play = null; }

  let nudgeReleaseTimer = null;
  // The controller owns the paws. Release visual keyboard state without touching
  // native listeners, real input counters, or the physical Caps Lock state.
  function clearDeskInputVisuals() {
    if (nudgeReleaseTimer !== null) {
      clearTimeout(nudgeReleaseTimer);
      nudgeReleaseTimer = null;
    }
    endPlay();
    keyboard.releaseAll();
    for (const p of Object.values(paws)) {
      p.key = null; p.down = false; p.t0 = -100;
    }
    Object.assign(tailTap, {key:null, t0:-100, down:false, landAt:-100, reach:0, from:0, hover:0.12});
    for (const p of popups) {
      scene.remove(p.sprite);
      p.sprite.material.dispose();
    }
    popups.length = 0;
    stableScrollPopup = null;
    stableScrollKind = null;
  }
  // Holding a paw up at you because you typed while it has the keyboard (see `key`).
  const STOP_HOLD = 1.1;
  function stopping(t) { return !!S.stop && t - S.stop.last < STOP_HOLD && S.lying && S.lieAt === 'board' && !S.lying.up; }

  let shortcutLetterMode = false;

  function shortcutPopupLabel(code, key) {
    if (
      shortcutLetterMode &&
      /^Key[A-Z]$/.test(code)
    ) {
      return code.slice(3).toUpperCase();
    }

    return key.label;
  }

  function key(code, down, symbol = null, systemFunction = false) {
    const t = now();
    if (MODS.has(code)) { if (down) S.mods.add(code); else S.mods.delete(code); }
    if (code !== 'CapsLock' && !systemFunction) {
      if (down) S.deskKeys.add(code); else S.deskKeys.delete(code);
    }
    if (down) { noteInput('key'); S.lastUserKey = t; }
    else if (S.musicPlaying) deskActivity(t);
    // Preserve input statistics but never animate hidden keys.
    if (S.musicListening) return;
    // The mouse cat of a pair notices the typing but leaves it to the other one.
    if (opts.role === 'mouse') { if (down) wake(t); return; }
    const k = keyboard.resolve(code);
    if (!k) return;
    if (window.DeskCatNintendo?.showController) {
      // Real keys are still counted above and by the native statistics collector.
      // Never leave a hidden key in a visually pressed state.
      k.down = false;
      return;
    }
    // Caps lock sends no key-up on the Mac (it is often the input source switch too); let it
    // spring back by itself, whatever the press ends up doing, or its label never fades.
    if (
      down &&
      code === 'CapsLock' &&
      !window.webkit?.messageHandlers?.cat
    ) {
      setTimeout(() => key(code, false), 120);
    }
    if (!down) {
      if (tailTap.key === k) { tailTap.down = false; return; }
      k.down = false;
      for (const p of Object.values(paws)) if (p.key === k) p.down = false;
      return;
    }
    // Typing ends a cup push outright: the paw is needed on the keys.
    if (S.scene && S.scene.kind === 'push') endScene(t, true);
    wake(t);
    S.keysQuietSince = t;
    if (k.down || (tailTap.key === k && tailTap.down)) return;
    if (blocking()) {
      k.down = true;
      S.lastKey = t;
      S.strokes.push(t);
      if (!opts.privacy && !systemFunction) popup(
        k, t, 1,
        shortcutPopupLabel(code, k),
        symbol, code
      );
      // 阻止打字: with the keyboard taken, typing gets a paw held up at you and a wink.
      if (S.lying && S.lieAt === 'board' && P.lie.x > 0.6) {
        if (!stopping(t)) {
          S.stop = { t0: t, last: t };
          effect('marks', lieStage.head.clone().add(V(-0.92, 0.7, 0.26)), 0.7, 0.26, V(-0.05, 0.12, 0), 44);
          P.squash.kick(0.2);
        } else S.stop.last = t;
        endPlay();
      }
      return;
    }
    // Easter egg: space goes to the tail, unless the tail is busy thumping in a huff.
    if (k.code === 'Space' && !S.cross) {
      tailPat(k, t);
      // Not a paw key: the paws stay where they are rather than curling up to type.
      S.strokes.push(t);
      if (S.strokes.filter(s => t - s < 0.15).length >= TUNING.mashKeys) poke(0.3, t);
      return;
    }
    let side = keyboard.leftHand(code) ? 'R' : 'L';
    if (mousing(t)) side = 'R';
    const paw = strike(k, side, t);
    S.strokes.push(t);
    // Mashing the keyboard (four or more keys inside 150 ms) is upsetting.
    if (S.strokes.filter(s => t - s < 0.15).length >= TUNING.mashKeys) poke(0.3, t);
    // F keys have no caps of their own and press the digit below; the label still names the F key.
    if (!opts.privacy && !systemFunction) popup(
      k, t, paw.side,
      /^F\d+$/.test(code)
        ? code
        : shortcutPopupLabel(code, k),
      symbol, code
    );
    shortcut(k.code, code, t, paw);
  }

  function tailPat(k, t) {
    tailTap.from = tailTap.reach;
    tailTap.dur = mix(0.18, 0.07, tailTap.reach);
    tailTap.key = k;
    tailTap.t0 = t;
    tailTap.down = true;
  }

  // A paw comes down on key `k`. Also used when the cat presses a key on its own.
  function strike(k, side, t) {
    const paw = paws[side];
    paw.from.copy(paw.pos);
    paw.key = k;
    paw.t0 = t;
    paw.dur = clamp(paw.pos.distanceTo(keyboard.keyTop(k, tmp)) * 0.09, 0.05, 0.1);
    paw.down = true;
    // No two strikes alike: a little more or less lift and jolt each time.
    paw.lift = mix(0.8, 1.25, Math.random());
    k.down = true;
    S.lastKey = t;
    S.lastPaw = side;
    // Each strike jolts the body a little: a dip into the shoulders and a small nod.
    P.squash.kick(0.35);
    P.pitch.kick(mix(0.65, 1.1, Math.random()));
    return paw;
  }

  // Shortcuts it knows: Enter gets a hearty whack, a run of Backspace makes it sweat, Save gets a
  // nod, and Copy has it hold the copied thing up until you paste it.
  function shortcut(name, code, t, paw) {
    const mod = S.mods.size > 0;
    if (name === 'Enter') {
      paw.lift = 2.2;
      P.squash.kick(0.5);
      P.desk.kick(0.12);
      effect('bang', keyboard.keyTop(keyboard.resolve(code), V()).add(V(0, 0.12, 0)), 0.2, 0.22, V(0, 0.2, 0), 42);
    } else if (name === 'Backspace') {
      S.backs.push(t);
      while (S.backs.length && t - S.backs[0] > 1.6) S.backs.shift();
      if (S.backs.length >= 5 && t - S.lastOops > 3) {
        S.lastOops = t;
        S.backs = [];
        S.act = { kind: 'oops', t0: t, dur: 1.4, side: Math.random() < 0.5 ? -1 : 1 };
        cat.head.getWorldPosition(tmp3);
        effect('sweat', tmp3.clone().add(V(0.5, 0.35, 0.1)), 1.2, 0.2, V(0, -0.12, 0), 44);
      }
    } else if (mod && name === 'KeyS') {
      S.act = { kind: 'nod', t0: t + 0.05, dur: 0.7, side: 1 };
      cat.head.getWorldPosition(tmp3);
      effect('check', tmp3.clone().add(V(-0.55, 0.4, 0.1)), 0.9, 0.2, V(0, 0.2, 0), 44);
    } else if (
      mod && name === 'KeyC' &&
      !window.webkit?.messageHandlers?.cat
    ) {
      clipboardCopy('text', code);

    } else if (
      mod && name === 'KeyV' &&
      !window.webkit?.messageHandlers?.cat
    ) {
      clipboardPaste();
    }
  }


  function clearClipboardSprite() {
    if (!S.clip) return;

    scene.remove(S.clip.sprite);
    S.clip.sprite.material.dispose();
    S.clip = null;
  }

  function clipboardCopy(kind, originCode = null) {
    if (opts.privacy) return;

    const t = now();

    clearClipboardSprite();

    const textureKind = {
      text: 'card',
      files: 'clipFolder',
      image: 'clipImage',
      other: 'card'
    }[kind] || 'card';

    const sprite = fxSprite(textureKind, 44);

    const key = originCode
      ? keyboard.resolve(originCode)
      : null;

    if (key) {
      keyboard.keyTop(key, sprite.position);
    } else {
      // A clipboard change does not necessarily
      // originate from the keyboard.
      cat.head.getWorldPosition(sprite.position);
      sprite.position.add(V(0.45, 0.05, 0.1));
    }

    sprite.scale.setScalar(0.01);

    S.clip = {
      sprite,
      kind,
      t0: t,
      from: sprite.position.clone(),
      pasteAt: -1,
      landed: false
    };

    scene.add(sprite);

    S.busyUntil = Math.max(
      S.busyUntil, t + 0.6
    );

    wake(t);
  }

  function clipboardPaste() {
    if (opts.privacy) return;

    const t = now();

    if (S.clip && S.clip.pasteAt >= 0) {
      return;
    }

    // A paste request can occur even if the previous
    // copy was not observed by DeskCat.
    if (!S.clip) {
      clipboardCopy('other');

      if (!S.clip) return;

      cat.head.getWorldPosition(
        S.clip.sprite.position
      );

      S.clip.sprite.position.add(
        V(0.62, 0.42, 0.1)
      );

      S.clip.sprite.scale.setScalar(0.24);
    }

    const key = keyboard.resolve('KeyV');

    if (!key) {
      clearClipboardSprite();
      return;
    }

    S.clip.pasteAt = t;
    S.clip.from = S.clip.sprite.position.clone();
    S.clip.to = keyboard.keyTop(key, V());
    S.clip.landed = false;

    S.busyUntil = Math.max(
      S.busyUntil, t + 0.6
    );

    wake(t);
  }

  const fxSprite = (kind, order) => {
    const sprite = new THREE.Sprite(new THREE.SpriteMaterial({ map: K.fxTexture(kind), depthTest: false, transparent: true }));
    sprite.renderOrder = order;
    return sprite;
  };
  const angerMark = fxSprite('anger', 45);
  angerMark.visible = false;
  scene.add(angerMark);

  // A sticker that drifts with `vel` and fades over `life` seconds.
  function effect(kind, at, life, size, vel, order) {
    const sprite = fxSprite(kind, order);
    sprite.position.copy(at);
    scene.add(sprite);
    effects.push({ kind, sprite, t0: now(), life, size, from: at.clone(), vel });
  }

  // The tail lands: a burst and puffs of dust where it hits, the desk jumps, the body flinches.
  function slam(t) {
    S.lastSlam = t;
    const tip = cat.tailTip(V());
    tip.y = keyboard.surfaceAt(tip.x, tip.z) + 0.08;
    effect('bang', tip, 0.24, 0.36, V(0, 0.15, 0), 42);
    for (const s of [-1, 0, 1]) effect('dust', tip, 0.5, 0.13 + 0.04 * Math.random(), V(s * 0.5 + 0.1, 0.3 + 0.15 * Math.random(), 0.1), 41);
    P.desk.kick(0.35);
    P.squash.kick(0.25);
  }

  // The label floats beside the striking arm, on its outer side, like the reference.

  // Keep animated key labels fully inside the render viewport.
  function keepPopupInsideViewport(sprite) {
    const width = window.innerWidth;
    const height = window.innerHeight;

    if (width <= 0 || height <= 0) return;

    camera.updateMatrixWorld();

    const view = sprite.position.clone()
      .applyMatrix4(camera.matrixWorldInverse);

    const depth = -view.z;
    if (depth <= 0) return;

    const matrix = camera.projectionMatrix.elements;
    const px = matrix[0];
    const py = matrix[5];

    const center = view.clone()
      .applyMatrix4(camera.projectionMatrix);

    const marginX = 16 / width;
    const marginY = 16 / height;

    // Keep popups inside the keyboard's projected right edge.
    let rightLimit = 1 - marginX;
    const keyboardCase = keyboard.hitMeshes[0];

    if (keyboardCase && keyboard.group.visible) {
      keyboard.group.updateMatrixWorld(true);

      const geometry = keyboardCase.geometry;
      if (!geometry.boundingBox) geometry.computeBoundingBox();

      const box = geometry.boundingBox;
      let boardRight = -Infinity;

      for (const x of [box.min.x, box.max.x]) {
        for (const y of [box.min.y, box.max.y]) {
          for (const z of [box.min.z, box.max.z]) {
            const point = new THREE.Vector3(x, y, z)
              .applyMatrix4(keyboardCase.matrixWorld)
              .project(camera);

            boardRight = Math.max(boardRight, point.x);
          }
        }
      }

      if (Number.isFinite(boardRight) &&
          boardRight > -1 + 2 * marginX) {
        rightLimit = Math.min(
          rightLimit, boardRight - marginX
        );
      }
    }

    let halfX = Math.abs(px * sprite.scale.x / (2 * depth));
    let halfY = Math.abs(py * sprite.scale.y / (2 * depth));

    // Preserve the original size unless the viewport is too small.
    const fit = Math.min(
      1,
      ((rightLimit + 1 - marginX) / 2) / Math.max(halfX, 0.000001),
      (1 - marginY) / Math.max(halfY, 0.000001)
    );

    if (fit < 1) {
      sprite.scale.x *= fit;
      sprite.scale.y *= fit;
      halfX *= fit;
      halfY *= fit;
    }

    const targetX = clamp(
      center.x,
      -1 + marginX + halfX,
       rightLimit - halfX
    );

    const targetY = clamp(
      center.y,
      -1 + marginY + halfY,
       1 - marginY - halfY
    );

    view.x += (targetX - center.x) * depth / px;
    view.y += (targetY - center.y) * depth / py;

    sprite.position.copy(
      view.applyMatrix4(camera.matrixWorld)
    );
  }


  // Keep simultaneous key labels separated in screen space.
  function layoutKeyPopups() {
    const width = window.innerWidth;
    const height = window.innerHeight;
    const margin = 8;
    const gap = 5;
    const occupied = [];

    const q = camera.getWorldQuaternion(
      new THREE.Quaternion()
    );

    const right = V(1, 0, 0).applyQuaternion(q);
    const up = V(0, 1, 0).applyQuaternion(q);

    function project(v) {
      const p = v.clone().project(camera);
      return {
        x: (p.x + 1) * width / 2,
        y: (1 - p.y) * height / 2,
        z: p.z
      };
    }

    function overlaps(a, b) {
      return (
        Math.abs(a.x - b.x) <
          a.hw + b.hw + gap &&
        Math.abs(a.y - b.y) <
          a.hh + b.hh + gap
      );
    }

    const items = popups.filter(p =>
      p.key &&
      p.sprite.visible &&
      p.sprite.material.opacity > 0.05
    );

    for (const p of items) {
      const sprite = p.sprite;
      const center = project(sprite.position);

      const edgeX = project(
        sprite.position.clone().addScaledVector(
          right, sprite.scale.x / 2
        )
      );

      const edgeY = project(
        sprite.position.clone().addScaledVector(
          up, sprite.scale.y / 2
        )
      );

      const hw = Math.max(1,
        Math.abs(edgeX.x - center.x)
      );

      const hh = Math.max(1,
        Math.abs(edgeY.y - center.y)
      );

      const base = {
        x: center.x,
        y: center.y,
        hw, hh
      };

      let chosen = base;

      if (occupied.some(o => overlaps(base, o))) {
        const xs = [base.x];
        const ys = [base.y];

        for (const o of occupied) {
          xs.push(o.x - o.hw - hw - gap);
          ys.push(o.y - o.hh - hh - gap);
          ys.push(o.y + o.hh + hh + gap);
        }

        let best = Infinity;

        for (const x of xs) {
          for (const y of ys) {
            const candidate = { x, y, hw, hh };

            // Never move farther toward the right boundary.
            if (x > base.x + 0.1) continue;

            if (x - hw < margin ||
                x + hw > width - margin ||
                y - hh < margin ||
                y + hh > height - margin) {
              continue;
            }

            if (occupied.some(o =>
              overlaps(candidate, o))) {
              continue;
            }

            // Prefer a horizontal arrangement.
            const score =
              Math.abs(x - base.x) +
              Math.abs(y - base.y) * 1.8 +
              (y > base.y ? 8 : 0);

            if (score < best) {
              best = score;
              chosen = candidate;
            }
          }
        }
      }

      if (chosen.x !== base.x ||
          chosen.y !== base.y) {
        sprite.position.set(
          chosen.x / width * 2 - 1,
          1 - chosen.y / height * 2,
          center.z
        ).unproject(camera);
      }

      occupied.push(chosen);
    }
  }

  function popup(k, t, side, label = k.label, symbol = null, code = null) {
    if (window.DeskCatNintendo?.showController) return;

    if (
      k.code === 'CapsLock' &&
      code !== 'CapsLockState' &&
      popups.some(p => p.capsLockState)
    ) {
      return;
    }
    for (let i = popups.length - 1; i >= 0; i--) if (
      popups[i].key === k &&
      !popups[i].dictation &&
      !popups[i].capsLockState
    ) {
      scene.remove(popups[i].sprite);
      popups[i].sprite.material.dispose();
      popups.splice(i, 1);
    }
    const { tex, aspect } = K.labelTexture(symbol?.fallback || label, 'cap', symbol);
    const sprite = new THREE.Sprite(new THREE.SpriteMaterial({ map: tex, depthTest: false, transparent: true }));
    sprite.renderOrder = 40;
    keyboard.keyTop(k, sprite.position).add(V(side * 0.3, 0.2, -0.1));
    sprite.userData.base = sprite.position.clone();
    sprite.userData.aspect = aspect;
    scene.add(sprite);
    popups.push({ key: k, sprite, t0: t, upAt: null, code });
  }

  // What the cat says, in a bubble by its head. One at a time.
  let bubble = null;

  let systemBubble = null;
  let voiceFeedback = null;
  let spotlightFeedback = false;
  let clipboardFeedback = null;

  // On macOS, use the exact same Canvas textures in click-through panels
  // outside the cat's fixed WebGL crop. Browser preview retains sprites.
  function hasNativeFeedback() {
    return opts.persist && !opts.privacy && !!window.webkit?.messageHandlers?.cat;
  }
  function hideNativeFeedback(channel) {
    if (window.webkit?.messageHandlers?.cat && opts.persist) post({feedbackOverlay:{channel,hide:true}});
  }
  // Publish compact screen-space bounds of the actually drawn model. Never
  // read back the WebGL framebuffer; project only the geometry we already own.
  let feedbackGeometryAt = -100, feedbackGeometryKey = '';
  const feedbackMVP = new THREE.Matrix4();
  const feedbackViewProjection = new THREE.Matrix4();
  function reportFeedbackGeometry(force = false) {
    if (!window.webkit?.messageHandlers?.cat || opts.privacy || !window.innerWidth || !window.innerHeight) return;
    const t = now();
    // Higher cadence only while feedback is visible. Idle geometry remains cheap.
    const active = !!(bubble || systemBubble || clipboardFeedback);
    const interval = active ? 1/30 : opts.persist ? 0.25 : 1/15;
    if (!force && t - feedbackGeometryAt < interval - 0.001) return;
    feedbackGeometryAt = t;
    const width = window.innerWidth, height = window.innerHeight;
    feedbackViewProjection.multiplyMatrices(camera.projectionMatrix, camera.matrixWorldInverse);
    // Cache each mesh projection within this sample (head and blockers share it).
    const projectedCache = new Map();
    function projected(meshes, pad = 1) {
      let l = Infinity, top = Infinity, r = -Infinity, bottom = -Infinity;
      for (const m of meshes) {
        if (!m || !m.isMesh || !m.visible) continue;
        let visible = true;
        for (let p = m.parent; p; p = p.parent) if (!p.visible) { visible = false; break; }
        if (!visible) continue;
        const cached = projectedCache.get(m);
        if (cached) {
          l=Math.min(l,cached[0]); top=Math.min(top,cached[1]);
          r=Math.max(r,cached[2]); bottom=Math.max(bottom,cached[3]);
          continue;
        }
        let ml=Infinity, mt=Infinity, mr=-Infinity, mb=-Infinity;
        const a = m.geometry?.attributes?.position;
        if (!a) continue;
        const e = feedbackMVP.multiplyMatrices(feedbackViewProjection, m.matrixWorld).elements;
        for (let i = 0; i < a.count; i++) {
          const x = a.getX(i), y = a.getY(i), z = a.getZ(i);
          const w = e[3]*x+e[7]*y+e[11]*z+e[15];
          if (w <= 0.0001) continue;
          const px = ((e[0]*x+e[4]*y+e[8]*z+e[12])/w+1)*width/2;
          const py = (1-(e[1]*x+e[5]*y+e[9]*z+e[13])/w)*height/2;
          ml=Math.min(ml,px); mr=Math.max(mr,px); mt=Math.min(mt,py); mb=Math.max(mb,py);
        }
        if (![ml,mt,mr,mb].every(Number.isFinite)) continue;
        projectedCache.set(m,[ml,mt,mr,mb]);
        l=Math.min(l,ml); top=Math.min(top,mt); r=Math.max(r,mr); bottom=Math.max(bottom,mb);
      }
      if (![l,top,r,bottom].every(Number.isFinite)) return null;
      // Subpixel geometry; the native window follows it smoothly.
      const grid = 0.5;
      l=Math.max(0,Math.floor((l-pad)/grid)*grid); top=Math.max(0,Math.floor((top-pad)/grid)*grid);
      r=Math.min(width,Math.ceil((r+pad)/grid)*grid); bottom=Math.min(height,Math.ceil((bottom+pad)/grid)*grid);
      return r>l && bottom>top ? [l/width,top/height,(r-l)/width,(bottom-top)/height] : null;
    }
    const head = projected(cat.petMeshes, 0.75);
    if (!head) return;
    // Head accessories and whiskers occupy real space too. Keep the head
    // anchor separate so wide whiskers do not move the preferred position.
    const headMeshes = [];
    cat.head.traverseVisible(m => { if (m.isMesh) headMeshes.push(m); });
    // A single head AABB also reserves the empty corners beside the ears.
    // Use conservative horizontal strips of individual mesh bounds instead.
    const parts = [...new Set([...headMeshes, ...cat.petMeshes])]
      .map(m => projected([m], 1.25)).filter(Boolean);
    const blocks = [];
    if (parts.length) {
      const top = Math.min(...parts.map(b => b[1]));
      const bottom = Math.max(...parts.map(b => b[1]+b[3]));
      for(let i=0;i<4;i++) {
        const y0=top+(bottom-top)*i/4, y1=top+(bottom-top)*(i+1)/4;
        const hits=parts.filter(b=>b[1]<y1 && b[1]+b[3]>y0);
        if(!hits.length) continue;
        const l=Math.min(...hits.map(b=>b[0])), r=Math.max(...hits.map(b=>b[0]+b[2]));
        blocks.push([l,y0,r-l,y1-y0]);
      }
    } else blocks.push(head);
    const body = cat.dragMeshes || [];
    blocks.push(...body.map(m => projected([m], 2)).filter(Boolean));
    // Keep the keyboard, mouse and other desk props clear. This narrow lower
    // band does not reserve the large empty upper portion of the panel.
    blocks.push([0, 0.76, 1, 0.24]);
    const geometry = {head, blocks};
    const key = JSON.stringify(geometry);
    if (force || key !== feedbackGeometryKey) {
      feedbackGeometryKey = key;
      post({feedbackGeometry:geometry});
    }
  }
  function publishFeedback(channel, tex, ttl, plain = false) {
    if (!hasNativeFeedback()) return false;
    try {
      const canvas = tex.image;
      if (!canvas || typeof canvas.toDataURL !== 'function' || !window.innerWidth) return false;
      const px = feedbackPixelsPerWorldUnit();
      const factor = plain ? Math.min(0.36/canvas.height, (window.innerWidth*0.44)/(px*canvas.width))*px : 0.60/174*px;
      const png = canvas.toDataURL('image/png').split(',')[1];
      reportFeedbackGeometry(true);
      post({feedbackOverlay:{channel,png,widthRatio:canvas.width*factor/window.innerWidth,heightRatio:canvas.height*factor/window.innerWidth,ttl:Number.isFinite(ttl)?Math.max(0.05,ttl):-1}});
      return true;
    } catch (_) { return false; }
  }
  function publishSystem(b) {
    b.sprite.visible = !publishFeedback('system',b.sprite.material.map,b.expires-now());
  }
  function publishSpeech(b) {
    b.sprite.visible = !publishFeedback('activity',b.sprite.material.map,b.t0+b.dur-now(),!b.activity);
  }
  function clearClipboardFeedback() {
    clipboardFeedback=null;
    hideNativeFeedback('clipboard');
  }
  function renderClipboardFeedback() {
    if (!clipboardFeedback || now() >= clipboardFeedback.expires) return;
    const b=clipboardFeedback;
    const {tex}=feedbackTexture(b.message,b.kind,null,null,'center');
    publishFeedback('clipboard',tex,b.expires-now());
    tex.dispose();
  }
  function showClipboardFeedback(message,kind) {
    if (opts.privacy || !opts.persist || !message) return;
    clipboardFeedback={message,kind,expires:now()+1.2};
    renderClipboardFeedback();
    S.busyUntil=Math.max(S.busyUntil,now()+1.3);
  }

  function clearSystemBubble() {
    if (!systemBubble) return;
    hideNativeFeedback('system');
    scene.remove(systemBubble.sprite);
    systemBubble.sprite.material.map.dispose();
    systemBubble.sprite.material.dispose();
    systemBubble = null;
  }

  // Genuine SF Symbols provided by NSImage on the host Mac.
  // Tint their original alpha masks to match the monochrome cat palette.
  const feedbackIcons = new Map();
  const voiceKinds = new Set(['voice','siri','voicePending','siriPending','voiceFailed','voiceUnknown','voiceEnded','siriEnded','siriFailed']);
  function drawFeedbackIcon(g, kind, x, y, size) {
    const image = feedbackIcons.get(kind);
    if (image) { g.drawImage(image, x, y, size, size); return; }
    // Never silently substitute an unrelated icon for a failed microphone.
    const mic = feedbackIcons.get('voice');
    if ((kind === 'voiceFailed' || kind === 'voiceUnknown' || kind === 'voiceEnded') && mic) {
      g.drawImage(mic,x,y,size,size);
      g.save();g.strokeStyle='#252522';g.lineWidth=6;g.lineCap='round';
      g.beginPath();g.moveTo(x+10,y+10);g.lineTo(x+size-10,y+size-10);g.stroke();g.restore();
    } else if (feedbackIcons.has('system')) g.drawImage(feedbackIcons.get('system'),x,y,size,size);
  }
  function redrawFeedbackIcon(kind) {
    if (systemBubble && (systemBubble.icon === kind || kind === 'system' || (kind === 'voice' && ['voiceFailed','voiceUnknown','voiceEnded'].includes(systemBubble.icon)))) {
      const b = systemBubble;
      const {tex,aspect,height} = feedbackTexture(b.message,b.icon,b.value,b.detail,true);
      b.sprite.material.map.dispose(); b.sprite.material.map=tex;
      b.sprite.material.needsUpdate=true; b.aspect=aspect; b.textureHeight=height;
      publishSystem(b);
    }
    if (bubble?.activity && (bubble.icon === kind || kind === 'system')) {
      const b = bubble;
      const {tex,aspect,height} = feedbackTexture(b.message,b.icon,null,null,false);
      b.sprite.material.map.dispose(); b.sprite.material.map=tex;
      b.sprite.material.needsUpdate=true; b.aspect=aspect; b.textureHeight=height;
      publishSpeech(b);
    }
    if (clipboardFeedback && (clipboardFeedback.kind === kind || kind === 'system')) renderClipboardFeedback();
  }
  function installFeedbackSymbols(catalog) {
    for (const [kind, uri] of Object.entries(catalog || {})) {
      if (typeof uri !== 'string' || !(uri.startsWith('data:image/png;base64,') || (kind.startsWith('siri') && uri.startsWith('data:image/svg+xml;base64,')))) continue;
      const img = new Image();
      img.onload = () => {
        const c = document.createElement('canvas'); c.width=96; c.height=96;
        const g = c.getContext('2d');
        // Measure visible pixels, not the SF Symbol's typographic bounding box.
        const raw=document.createElement('canvas'); raw.width=192; raw.height=192;
        const rg=raw.getContext('2d',{willReadFrequently:true});
        const ratio=Math.min(192/Math.max(img.naturalWidth,1),192/Math.max(img.naturalHeight,1));
        const iw=img.naturalWidth*ratio,ih=img.naturalHeight*ratio;
        rg.drawImage(img,(192-iw)/2,(192-ih)/2,iw,ih);
        const pixels=rg.getImageData(0,0,192,192).data;
        let l=192,r=-1,t=192,b=-1;
        for(let y=0;y<192;y++) for(let x=0;x<192;x++) if(pixels[(y*192+x)*4+3]>24){
          l=Math.min(l,x);r=Math.max(r,x);t=Math.min(t,y);b=Math.max(b,y);
        }
        if(r<l || b<t) return;
        const sw=r-l+1,sh=b-t+1;
        const scale=88/Math.max(sw,sh);
        const dw=sw*scale,dh=sh*scale;
        g.drawImage(raw,l,t,sw,sh,(96-dw)/2,(96-dh)/2,dw,dh);
        if (catalog[kind + ':color'] !== '1') { g.globalCompositeOperation='source-in'; g.fillStyle='#252522'; g.fillRect(0,0,96,96); }
        feedbackIcons.set(kind,c); redrawFeedbackIcon(kind);
      };
      img.src=uri;
    }
  }

  function feedbackPixelsPerWorldUnit() {
    const a=screen(V(0,0,0),V()), b=screen(V(1,0,0),V());
    return Math.max(1,Math.abs(b.x-a.x));
  }
  function feedbackTexture(message, kind, value = null, detail = null, left = true) {
    const canvas = document.createElement('canvas');
    const g = canvas.getContext('2d');
    const hasValue = typeof value === 'number' && Number.isFinite(value);
    const font = '600 42px "PingFang SC", sans-serif';
    const small = '500 34px "PingFang SC", sans-serif';
    // Fixed font and icon size. All labels are single-line; only a very long
    // application/display name is ellipsized at the physical viewport limit.
    function singleLine(value,typeface) {
      const text=String(value ?? '').replace(/\s+/g,' ').trim();
      g.font=typeface;
      const limit=Math.max(260,Math.floor((window.innerWidth-16)/(feedbackPixelsPerWorldUnit()*0.60/174))-58);
      if(hasNativeFeedback() || g.measureText(text).width<=limit) return text;
      const chars=Array.from(text);
      while(chars.length && g.measureText(chars.join('')+'…').width>limit) chars.pop();
      return chars.join('')+'…';
    }
    const text=singleLine(message,font), caption=singleLine(detail,small);
    g.font=font;const textWidth=g.measureText(text).width;
    g.font=small;const detailWidth=g.measureText(caption).width;
    canvas.width=Math.max(hasValue?300:184,Math.ceil(Math.max(textWidth,detailWidth))+58);
    canvas.height=174+(hasValue?64:0)+(caption?42:0);
    const w=canvas.width, h=canvas.height, bottom=h-27, tail=left==='center'?w/2:left?w-46:46;
    g.fillStyle='#fbfaf3';g.strokeStyle='#1d1d1b';g.lineWidth=5;g.lineJoin='round';
    g.beginPath();g.roundRect(7,7,w-14,bottom-7,30);g.fill();g.stroke();
    g.beginPath();g.moveTo(tail-17,bottom-1);g.lineTo(tail+(left==='center'?0:left?12:-12),h-4);g.lineTo(tail+18,bottom-1);g.fill();g.stroke();
    g.fillRect(tail-15,bottom-5,32,8);
    g.font=font;g.fillStyle='#1d1d1b';g.textAlign='center';g.textBaseline='middle';
    g.fillText(text,w/2,41);
    drawFeedbackIcon(g,kind,w/2-32,66,64);
    let y=134;
    if(hasValue){
      const percent=Math.max(0,Math.min(100,Math.round(value)));
      const barX=25,barW=w-50;
      g.fillStyle='#d9d9d2';g.beginPath();g.roundRect(barX,y,barW,12,6);g.fill();
      if(percent>0){g.fillStyle='#30312e';g.beginPath();g.roundRect(barX,y,barW*percent/100,12,Math.min(6,barW*percent/200));g.fill();}
      g.font=font;g.fillStyle='#252522';g.fillText(percent+'%',w/2,y+38);y+=64;
    }
    if(caption){g.font=small;g.fillStyle='#555650';g.fillText(caption,w/2,y+16);}
    const tex=new THREE.CanvasTexture(canvas);tex.anisotropy=4;
    return {tex,aspect:w/h,height:h};
  }

  function showSystemBubble(message, kind = 'system', persistent = false, value = null, detail = null) {
    if (opts.privacy || !opts.persist || !message) return;
    const icon = kind === 'voice' && String(message).includes('Siri') ? 'siri' : kind;
    const family = ['volume','volumeDown','volumeUp','muted'].includes(kind) ? 'audio' : ['brightness','brightnessDown'].includes(kind) ? 'brightness' : voiceKinds.has(kind) ? 'voice' : kind;
    const {tex,aspect,height}=feedbackTexture(message,icon,value,detail,true);
    const t=now();
    if(systemBubble && systemBubble.family === family){
      // Preserve the sprite and animation during rapid adjustments.
      systemBubble.sprite.material.map.dispose();systemBubble.sprite.material.map=tex;
      systemBubble.sprite.material.needsUpdate=true;systemBubble.aspect=aspect;systemBubble.textureHeight=height;
      systemBubble.expires=persistent?Infinity:t+2.3;systemBubble.kind=kind;
      Object.assign(systemBubble,{message,icon,value,detail});
      publishSystem(systemBubble);
      return;
    }
    clearSystemBubble();
    const sprite=new THREE.Sprite(new THREE.SpriteMaterial({map:tex,depthTest:false,transparent:true,opacity:0}));
    sprite.renderOrder=47;scene.add(sprite);
    systemBubble={sprite,aspect,textureHeight:height,t0:t,expires:persistent?Infinity:t+2.3,kind,family,message,icon,value,detail};
    publishSystem(systemBubble);
    P.pitch.kick(kind==='voice'?0.12:0.22);S.busyUntil=Math.max(S.busyUntil,t+2.4);
  }

  function updateSystemBubble(t) {
    if (!systemBubble && !opts.privacy && opts.persist) {
      if (voiceFeedback) showSystemBubble(voiceFeedback, 'voice', true);
      else if (spotlightFeedback) showSystemBubble('聚焦搜索', 'spotlight', true);
    }
    if (!systemBubble) return;

    const b = systemBubble;
    const age = t - b.t0;

    if (opts.privacy || !opts.persist || t > b.expires) {
      clearSystemBubble();
      return;
    }

    // A fixed world-unit per texture pixel: extra rows enlarge the card,
    // never reduce the title or symbol. 174 px was the original single-row card.
    const h = 0.60 * (b.textureHeight || 174) / 174;

    cat.head.getWorldPosition(b.sprite.position);

    b.sprite.position.add(
      V(-0.24 - h * b.aspect / 2, 0.76 + (h - 0.60) / 2, 0.2)
    );

    const grow = 0.85 + 0.15 * smooth(0, 0.16, age);

    b.sprite.scale.set(
      h * b.aspect * grow,
      h * grow,
      1
    );

    screen(b.sprite.position, tmp2);

    const px=feedbackPixelsPerWorldUnit();
    const halfW=h*b.aspect*px/2, halfH=h*px/2;
    const targetX=Math.max(6+halfW,Math.min(window.innerWidth-6-halfW,tmp2.x));
    b.sprite.position.x+=(targetX-tmp2.x)/px;
    screen(b.sprite.position,tmp2);
    const top=6-(tmp2.y-halfH);
    if(top>0)b.sprite.position.y-=top/px;

    b.sprite.material.opacity =
      smooth(0, 0.12, age) *
      (Number.isFinite(b.expires) ? 1 - smooth(b.expires - 0.3, b.expires, t) : 1);

    S.busyUntil = Math.max(S.busyUntil, t + 0.25);
  }

  const activityBubbleQueue = [];

  function drainActivityBubbles() {

    if (opts.privacy || !opts.persist) {

      activityBubbleQueue.length = 0;

      return;
    }

    const t = now();

    while (
      activityBubbleQueue.length &&
      t - activityBubbleQueue[0].time > 7
    ) {
      activityBubbleQueue.shift();
    }

    if (!activityBubbleQueue.length || bubble) {
      return;
    }

    const item = activityBubbleQueue.shift();

    say(
      item.text,
      item.text.startsWith('切换到 ') ? 1.7 : 2.2,
      true
    );
  }

  function enqueueActivityBubble(message, priority = false) {

    if (
      opts.privacy ||
      !opts.persist ||
      typeof message !== 'string'
    ) {
      return;
    }

    const text = Array.from(message.trim())
      .slice(0, 36)
      .join('');

    if (!text) return;

    const t = now();

    if (priority) {

      // Prevent an identical event already in the
      // queue from appearing a second time.
      for (
        let i = activityBubbleQueue.length - 1;
        i >= 0;
        i--
      ) {

        if (activityBubbleQueue[i].text === text) {

          activityBubbleQueue.splice(i, 1);
        }
      }

      // Show immediately instead of waiting
      // for the previous speech bubble.
      say(text, 1.8, true);

      S.busyUntil = Math.max(
        S.busyUntil,
        t + 2
      );

      return;
    }

    if (text.startsWith('切换到 ')) {

      // When switching rapidly, keep only the newest
      // pending foreground destination.

      for (
        let i = activityBubbleQueue.length - 1;
        i >= 0;
        i--
      ) {

        if (
          activityBubbleQueue[i].text
            .startsWith('切换到 ')
        ) {

          activityBubbleQueue.splice(i, 1);
        }
      }
    }

    if (activityBubbleQueue.some(
      item => item.text === text
    )) {
      return;
    }

    activityBubbleQueue.push({
      text,
      time: t
    });

    // Bound the queue so old notifications never
    // continue appearing long after an action.

    while (activityBubbleQueue.length > 5) {

      activityBubbleQueue.shift();
    }

    S.busyUntil = Math.max(
      S.busyUntil,
      t + 2.5
    );

    drainActivityBubbles();
  }


  function clearSpeechBubble() {

    if (!bubble) return;

    hideNativeFeedback('activity');
    scene.remove(bubble.sprite);

    if (bubble.activity) {
      bubble.sprite.material.map?.dispose();
    }

    bubble.sprite.material.dispose();

    bubble = null;
  }

  function say(text, dur = 2.6, activity = false) {

    clearSpeechBubble();

    const icon = /关闭|退出|结束运行/.test(text) ? 'close' : /切换/.test(text) ? 'switch' : /文件夹|文件/.test(text) ? 'folder' : 'window';
    const { tex, aspect, height } = activity ? feedbackTexture(text, icon, null, null, false) : K.bubbleTexture(text, true);
    const sprite = new THREE.Sprite(new THREE.SpriteMaterial({ map: tex, depthTest: false, transparent: true }));
    sprite.renderOrder = 46;
    scene.add(sprite);
    bubble = { sprite, aspect, textureHeight:height, t0: now(), dur, activity, icon, message:text };
    publishSpeech(bubble);
    S.busyUntil = Math.max(S.busyUntil, now() + 0.6);
  }

  // The pomodoro badge in the top left corner.
  const badge = new THREE.Sprite(new THREE.SpriteMaterial({ depthTest: false, transparent: true }));
  badge.renderOrder = 46;
  badge.visible = false;
  scene.add(badge);

  // The tail's reach is scripted like a paw strike so the tip lands on time; the key goes down and
  // its label pops up only when the tip touches it.
  function updateTailTap(t, dt) {
    const k = tailTap.key;
    if (!k) { tailTap.reach += (0 - tailTap.reach) * approach(10, dt); return; }
    const age = t - tailTap.t0, swinging = age < tailTap.dur;
    if (swinging) tailTap.reach = mix(tailTap.from, 1, smooth(0, 1, age / tailTap.dur));
    else if (tailTap.landAt < tailTap.t0) {
      tailTap.landAt = t;
      // A tail pat is lighter than a paw strike: a small dip and nod.
      P.squash.kick(0.15);
      P.pitch.kick(0.4);
      if (!opts.privacy) popup(k, t, 1);
    }
    const pressing = !swinging && (tailTap.down || t - tailTap.landAt < 0.09);
    k.down = pressing;
    // Up in an arc while swinging over, down onto the cap, then a little bounce back up.
    let hover = 0.12;
    if (swinging) hover = 0.12 + Math.sin(age / tailTap.dur * Math.PI) * 0.1 * (1 - tailTap.from);
    else if (pressing) hover = 0;
    tailTap.hover += (hover - tailTap.hover) * approach(swinging ? 60 : pressing ? 70 : 18, dt);
    // Done hovering: let the reach ease off and the tail curl back to its usual place.
    if (!pressing && !swinging && t - tailTap.landAt > 0.8) { tailTap.key = null; return; }
    S.busyUntil = Math.max(S.busyUntil, t + 1);
  }

  // Where the paws go when they are not striking a key, if something other than the usual
  // resting places applies: a scene, lying down, kneading, a tucked-in sleep. Returns the target
  // and the stiffness of the paw's spring, or null.
  function pawPose(name, paw, t) {
    const sc = S.scene, u = sc ? (t - sc.t0) / sc.dur : 0;
    if (sc && sc.kind === 'push' && name === 'L') {
      const pose = pushPaw(sc, t);
      if (pose) return pose;
    }
    if (sc && sc.kind === 'swat' && name === sc.paw && u < 0.6) {
      const arm = cat.arms[paw.side < 0 ? 0 : 1];
      cat.attach(arm.shoulderLocal, arm.shoulder);
      return [tmp.copy(arm.shoulder).add(V(paw.side * 0.85, -0.38 + 0.15 * Math.sin(u / 0.6 * Math.PI), 0.35)), 12];
    }
    const lie = clamp(P.lie.x, 0, 1);
    const LS = S.lying;
    if (LS && !LS.up && LS.at === 'board' && lie < 0.45) {
      // Reaching out onto the keys before it lies down: one paw, then the other.
      if (t - LS.t0 < (paw.side < 0 ? 0.05 : 0.25)) return null;
      return [tmp.copy(LIE.board.loaf.paws[paw.side < 0 ? 0 : 1]), 6];
    }
    if (lie > 0.45) {
      // Lying, the paws go where the pose puts them as the cat lets go (see LIE): the near one
      // first. Asleep, now and then one twitches in a dream, and a hanging one swings a little
      // after it.
      const k = paw.side < 0 ? 0 : 1;
      if (k === 0 && stopping(t)) {
        // 阻止打字: the elbow stays down on the keys at the end of the board and the forearm
        // comes up from it beside the face, the beans to you, wagging "no".
        paw.hang = 0;
        paw.aimWant = STOP_AIM;
        paw.elbowWant = STOP_ELBOW;
        return [tmp.copy(STOP_ELBOW).add(V(-0.1 + 0.04 * Math.sin(t * 13), 0.49 + 0.02 * Math.sin(t * 26), 0.07)), 7];
      }
      tmp.copy(lieStage.paws[k]);
      paw.hang = lieStage.hang[k];
      const d = S.dream;
      if (d && d.part === k) {
        const u = (t - d.t0) / 0.9;
        if (u >= 0 && u < 1) {
          const envelope = Math.sin(Math.PI * u) ** 2;
          tmp.add(V(0.015 * Math.sin(u * 12) * envelope, 0.009 * Math.max(0, Math.sin(u * 12)) * envelope, 0.009 * Math.sin(u * 6) * envelope));
        }
      }
      // Blend across the lying/sitting boundary rather than jump at 0.45.
      // The current pose is the target; the spring retains its position.
      const weight = smooth(0.45, 0.85, lie);
      const rest = restPaw(paw, V());
      tmp.lerpVectors(rest, tmp, weight);
      paw.hang *= weight;
      return [tmp, paw.hang > 0.5 ? 3 : 4];
    }
    if (name === 'L' && mousing(t)) return null;
    const act = S.act, actU = act ? (t - act.t0) / act.dur : 0;
    if (act && act.kind === 'groom' && name === 'R' && actU > 0.08 && actU < 0.86) {
      cat.head.getWorldPosition(tmp2);
      paw.aimWant = GROOM_AIM;
      return [tmp.copy(tmp2).add(V(0.12, -0.35 + 0.025 * lick(t), 0.5)), 4.5];
    }
    if (sc && sc.kind === 'stretch') {
      const env = smooth(0, 0.3, u) * (1 - smooth(0.7, 1, u));
      return [restPaw(paw, tmp).add(V(paw.side * 0.08 * env, 0.06 * env, 0.62 * env)), 2.4];
    }
    if (S.purr > 0.6 && t - S.lastKey > 1.2 && !sc) {
      // Kneading: each paw in turn presses down onto the keyboard edge and lifts again.
      const beat = Math.sin(S.breath * Math.PI * 4 + (paw.side < 0 ? 0 : Math.PI));
      return [restPaw(paw, tmp).add(V(0, 0.07 * Math.max(0, beat), -0.03 * Math.max(0, beat))), 5];
    }
    if (S.sleep > 0.01 && S.sleepPose === 'tuck') {
      // Blend the tuck continuously in both directions.
      const tucked = cat.attach(tmp2.set(paw.side * 0.13, 0.1, 0.56), V());
      return [restPaw(paw, tmp).lerp(tucked, smooth(0.15, 0.95, S.sleep)), 2];
    }
    return null;
  }

  const PAD_AIM = { toes: V(0, 0, 1), top: V(0, 1, 0) };

  // Where a paw rests: hanging over the far edge of the keyboard, or on the desk without one.
  function restPaw(paw, out) {
    const arm = cat.arms[paw.side < 0 ? 0 : 1];
    cat.attach(arm.shoulderLocal, arm.shoulder);
    return out.set(arm.shoulder.x + paw.side * 0.02, keyboard.group.visible ? 0.26 : 0.07, 0.68);
  }

  // A strike is scripted (it has to land on time); every other paw move goes through the paw's
  // spring so it eases out, carries momentum from the strike, and settles with a small bob.
  function updatePaw(name, paw, t, dt) {
    if (window.DeskCatNintendo?.showController && K.nintendoProp) {
      paw.spring.hz = K.nintendoProp.pawTarget(paw.side, tmp);
      paw.spring.damping = 0.94;
      paw.pos.copy(paw.spring.step(tmp, dt));
      paw.last.copy(paw.pos);
      paw.hang = 0;
      paw.limp = 0;
      paw.elbow.k = 0;
      paw.aim.k += (1 - paw.aim.k) * approach(12, dt);
      const gripping = window.DeskCatNintendo.state.pose === 'grip';
      const active = K.nintendoProp.pawIsActive(paw.side);
      // The idle wrist hangs naturally by the chest; only active paws point at the controls.
      // Match the top of the paw to the tilted faceplate on reach, and
      // keep its relaxed wrist pointing down instead of turning up at the viewer.
      if (gripping) {
        paw.aim.toes.lerp(tmp2.set(-paw.side*.85,-.10,.53).normalize(),approach(14,dt));
        paw.aim.top.lerp(tmp2.set(0,1,0),approach(12,dt));
      } else {
        paw.aim.toes.lerp(tmp2.set(-paw.side*(active? .10:.04),active?-.35:-.78,active? .94:.63).normalize(),approach(14,dt));
        paw.aim.top.lerp(tmp2.set(0,active? .94:.63,active? .35:.78).normalize(),approach(12,dt));
      }
      return;
    }
    const k = paw.key;
    const strikeAge = t - paw.t0;
    if (k && (paw.down || strikeAge < paw.dur + 0.06)) {
      const top = keyboard.keyTop(k, tmp2);
      const hover = tmp.copy(top).add(V(0, 0.12, 0));
      const press = top.clone().add(V(0, 0.07, 0));
      if (strikeAge < paw.dur) {
        // Lift first, then come down onto the key: the arc peaks early. Enter gets a bigger swing.
        const u = smooth(0, 1, strikeAge / paw.dur);
        paw.pos.lerpVectors(paw.from, hover, u);
        paw.pos.y += Math.sin(Math.sqrt(u) * Math.PI) * clamp(paw.from.distanceTo(hover) * 0.3, 0.04, 0.2) * (paw.lift || 1);
      } else if (paw.down) {
        paw.pos.lerpVectors(hover, press, clamp((strikeAge - paw.dur) / 0.035, 0, 1));
      } else {
        paw.pos.lerp(hover, approach(30, dt));
      }
      paw.spring.x.copy(paw.pos);
      if (dt > 0) paw.spring.v.subVectors(paw.pos, paw.last).divideScalar(dt).multiplyScalar(0.5);
      paw.last.copy(paw.pos);
      return;
    }
    let target, hz = 3.2, damping = 0.78;
    paw.hang = 0;
    // A paw the lying pose turns on purpose turns that way.
    paw.elbowWant = null;
    paw.aimWant = S.lying && lieStage.aimed ? lieStage.aims[paw.side < 0 ? 0 : 1] : null;
    const pose = pawPose(name, paw, t);
    if (pose) {
      [target, hz] = pose;
    } else if (name === 'L' && mousing(t)) {
      // Holding the mouse the paw sticks to it, so this spring is stiff.
      target = S.pointerDevice === 'trackpad' && K.trackpadProp
        ? K.trackpadProp.top(tmp)
        : mouseProp.top(tmp);

      if (S.pointerDevice === 'trackpad') {
        if (S.mouseDown) target.y -= 0.006;
        // Keep the paw flat on the pad, rather than twisting the wrist toward each new point.
        paw.aimWant = PAD_AIM;
      }
      hz = t - S.lastMouse < 0.05 || S.mouseDown ? 9 : 6;
      damping = 0.9;
    } else if (k && t - paw.t0 < 0.45) {
      // Hovers over the key it just hit, ready for the next one.
      target = keyboard.keyTop(k, tmp).add(V(0, 0.13, 0));
      hz = 5;
    } else if (t - S.lastKey < 1.2) {
      // While typing, the free paw curls up against the side of the belly.
      target = cat.attach(tmp2.set(paw.side * 0.55, 0.6, 0.44), tmp);
      hz = 3.6;
    } else {
      // At rest both paws hang straight down onto the far edge of the keyboard.
      target = restPaw(paw, tmp);
      hz = 2.4;
    }
    paw.spring.hz = hz;
    paw.spring.damping = (S.asleep || S.sleep > 0.05 || S.lying) ? Math.max(damping, 1) : damping;
    paw.pos.copy(paw.spring.step(target, dt));
    paw.last.copy(paw.pos);
    paw.limp += (paw.hang - paw.limp) * approach(3, dt);
    // An elbow put down somewhere on purpose (see pawPose) eases there, and back again after.
    const el = paw.elbow;
    el.k += ((paw.elbowWant ? 1 : 0) - el.k) * approach(7, dt);
    if (paw.elbowWant) el.at.lerp(paw.elbowWant, el.k < 0.05 ? 1 : approach(9, dt));
    const aim = paw.aim, want = paw.aimWant;
    aim.k += ((want ? 1 : 0) - aim.k) * approach(7, dt);
    if (want) { aim.toes.lerp(want.toes, approach(9, dt)); aim.top.lerp(want.top, approach(9, dt)); }
  }

  // Screen position (canvas CSS pixels) of a world point.
  function screen(p, out) {
    tmp.copy(p).project(camera);
    return out.set((tmp.x + 1) / 2 * window.innerWidth, (1 - tmp.y) / 2 * window.innerHeight, 0);
  }

  const headEuler = new THREE.Euler(), headTurn = new THREE.Quaternion();

  // MARK: Scenes

  function startScene(kind, t, extra = {}) {
    if (kind === 'nudge' && window.DeskCatNintendo?.showController) return;
    const dur = { push: 7.2, stretch: 2.4, nudge: 2.6, swat: 1 }[kind];
    S.scene = { kind, t0: t, dur, ...extra };
    if (kind === 'push') planPush(S.scene, t, freshPush());
    S.act = null;
    S.busyUntil = Math.max(S.busyUntil, t + S.scene.dur + 1);
  }

  function endScene(t, interrupted = false) {
    const sc = S.scene;
    S.scene = null;
    if (!sc) return;
    if (sc.kind === 'push') {
      const fell = S.cupFall || S.cupBackAt;
      S.nextPush = t + (fell ? 600 : 120);
      // Job done: a long, satisfied blink at you, or a quick wash as if nothing happened. Caught
      // and backing down, it looks off to one side.
      if (fell && !interrupted) S.act = Math.random() < 0.55 ? { kind: 'slowBlink', t0: t, dur: 1.8, side: 1 } : { kind: 'groom', t0: t, dur: 2.6, side: 1 };
      else if (sc.caught && !interrupted) S.act = { kind: 'look', t0: t, dur: 2, side: -1 };
    }
  }

  // Cup pushing, the way cats do it: it locks onto the cup and goes still, checks that you are
  // watching, lifts a paw and holds it there, gives a tentative pat, then a few harder ones at
  // uneven intervals, glancing back at you between them with the paw still raised. One last look,
  // a big shove, and it watches the cup go over the edge before turning back to you all innocence.
  // The plan is a list of beats with randomised lengths, so no two pushes play out the same. The
  // cup is moved by the paw touching it (see `slideCup`), not on a timer.
  const CUP_EDGE = -1.5;
  const rnd = (a, b) => a + Math.random() * (b - a);
  function planPush(sc, t, list) {
    let at = 0;
    sc.beats = list.map(([kind, dur, extra]) => { const b = { kind, t: at, dur, ...extra }; at += dur; return b; });
    sc.t0 = t;
    sc.dur = at;
  }
  function freshPush() {
    const list = [['notice', rnd(0.9, 1.5)], ['check', rnd(0.6, 1)], ['reach', 0.55], ['hover', rnd(0.3, 0.8)],
      ['tap', 0.6, { d: 0.015, slow: true }]];
    const n = 1 + Math.floor(Math.random() * 3);
    for (let i = 0; i < n; i++) {
      list.push(Math.random() < 0.5 ? ['check', rnd(0.5, 0.9)] : ['hover', rnd(0.2, 0.6)]);
      list.push(['tap', rnd(0.4, 0.5), { d: 0.05 + 0.035 * i }]);
      if (Math.random() < 0.3) list.push(['tap', 0.3, { d: 0.04 }]);
    }
    list.push(['hover', rnd(0.3, 0.6)], ['check', rnd(0.6, 0.9)], ['shove', 0.55], ['watch', 1.2], ['innocent', 1.4]);
    return list;
  }
  // The beat playing now and how far into it (0..1).
  function beatOf(sc, t) {
    const age = t - sc.t0;
    let b = sc.beats[0];
    for (const x of sc.beats) if (x.t <= age) b = x;
    return { b, u: clamp((age - b.t) / b.dur, 0, 1), age };
  }
  // Caught in the act (you moved the mouse): it freezes, paw in the air, and stares at you. Then
  // either it holds your gaze and shoves the cup off anyway, or it lowers the paw slowly and
  // looks away as if nothing happened. Only before the shove, and only once.
  function catchPush(t) {
    const sc = S.scene;
    if (!sc || sc.kind !== 'push') return false;
    if (sc.caught) return true;
    const { b } = beatOf(sc, t);
    if (!['reach', 'hover', 'tap', 'check'].includes(b.kind) || !sc.raised) return false;
    sc.caught = t;
    sc.hold = paws.L.pos.clone();
    planPush(sc, t, Math.random() < 0.5
      ? [['caught', rnd(0.7, 1.1)], ['shove', 0.4], ['watch', 1.1], ['innocent', 1.4]]
      : [['caught', rnd(0.7, 1.1)], ['retreat', 1.1]]);
    return true;
  }
  // Where the paw goes during the push, and how stiff its spring is: snappy pats, slow lifts.
  function pushPaw(sc, t) {
    const { b, u } = beatOf(sc, t);
    const c = cup.group.position, R = cup.radius;
    // Touching the cup on its front right, a little below the rim, so the paw shows in front of
    // it; hovering, raised and drawn back.
    // A pat aims at where the cup was when it began, so the cup moves by the pat's own depth.
    if (b.cx === undefined) b.cx = c.x;
    const contact = tmp3.set((b.kind === 'tap' ? b.cx : c.x) + R * 0.7 + 0.09, c.y + 0.12, c.z + R * 0.7 + 0.06);
    const hover = V(contact.x + 0.07, contact.y + 0.22, contact.z + 0.05);
    const tremble = V(0, Math.sin(t * 9) * 0.008, 0);
    switch (b.kind) {
      case 'reach': sc.raised = true; return [tmp.copy(hover), 5];
      case 'hover': return [tmp.copy(hover).add(tremble), 6];
      case 'check': return sc.raised ? [tmp.copy(hover).add(tremble), 6] : null;
      case 'tap':
        // The spring carries the paw a little past its aim, so it aims short; and it always leaves
        // the cup some way from the edge for the final shove.
        if (u < (b.slow ? 0.5 : 0.28)) return [tmp.copy(contact).add(V(-Math.min(b.d * 0.6, Math.max(0, (b.cx - CUP_EDGE - 0.12) * 0.3)), 0, 0)), b.slow ? 5 : 16];
        return [tmp.copy(hover), 5];
      case 'shove':
        if (u < 0.3) return [tmp.copy(hover).add(V(0.06, 0.12, 0)), 8];
        return [tmp.set(CUP_EDGE - 0.08 + R * 0.7 + 0.09, contact.y, contact.z), 13];
      case 'caught': return [tmp.copy(sc.hold), 20];
      case 'retreat': return [restPaw(paws.L, tmp), 1.6];
      case 'watch': return u < 0.35 ? [tmp.copy(paws.L.pos), 3] : null;
      default: return null;
    }
  }
  // The paw shoves the cup when it presses on its side; let go, the cup slides on a little and
  // stops. It tips in the direction it moves.
  function slideCup(dt) {
    const c = cup.group.position, paw = paws.L.pos, R = cup.radius;
    const edge = paw.x - 0.09 - R * 0.7;
    const touching = Math.abs(paw.y - (c.y + 0.12)) < 0.16 && Math.abs(paw.z - c.z - R * 0.7 - 0.06) < 0.25 && edge < c.x;
    if (touching && dt > 0) {
      // Heavy and grippy: it keeps only a little of the paw's speed once let go.
      S.cupV = Math.max(-0.9, Math.min(S.cupV || 0, (edge - c.x) / dt));
      c.x = edge;
    } else {
      c.x += (S.cupV || 0) * dt;
      S.cupV = (S.cupV || 0) * Math.exp(-14 * dt);
    }
    cup.group.rotation.z += (clamp(-(S.cupV || 0) * 0.12, 0, 0.22) - cup.group.rotation.z) * approach(14, dt);
    if (c.x < CUP_EDGE && !S.cupFall) {
      S.cupFall = { t0: now(), from: c.clone(), vx: Math.min(-0.4, S.cupV || 0) };
      S.cupV = 0;
      life.add('pushes');
      // Over it goes: skip ahead to watching it fall.
      const sc = S.scene;
      if (sc && sc.kind === 'push' && sc.beats) {
        const { b } = beatOf(sc, now());
        if (b.kind !== 'watch' && b.kind !== 'innocent') planPush(sc, now(), [['watch', 1.2], ['innocent', 1.4]]);
      }
    }
  }

  function updateCup(t, dt) {
    if (!opts.cup) { cup.setOpacity(0); return; }
    if (S.cupFall) {
      const f = S.cupFall, age = t - f.t0;
      cup.group.position.set(f.from.x + f.vx * age, f.from.y - 4.5 * age * age, f.from.z);
      cup.group.rotation.z = age * 4;
      cup.setOpacity(1 - smooth(0.25, 0.6, age));
      cup.update(t, 0);
      if (age > 0.6 && !f.landed) {
        f.landed = true;
        effect('bang', V(f.from.x - 0.3, f.from.y - 1.3, f.from.z), 0.3, 0.3, V(0, 0.1, 0), 42);
      }
      if (age > 0.7) { S.cupFall = null; S.cupBackAt = t + 90; cup.group.rotation.set(0, 0, 0); }
      S.busyUntil = Math.max(S.busyUntil, t + 0.5);
      return;
    }
    if (S.cupBackAt) {
      cup.setOpacity(0);
      if (t > S.cupBackAt && !S.scene) { S.cupBackAt = 0; S.cupIn = t; cup.group.position.copy(cup.home); }
      return;
    }
    slideCup(dt);
    cup.setOpacity(S.cupIn ? smooth(0, 1, t - S.cupIn) : 1);
    // Steam rises while the cup stands still.
    cup.update(t, 1 - clamp(Math.abs(S.cupV || 0) * 5, 0, 1));
  }

  // The cat presses a key by itself, or pats the space bar with its tail, then looks at you: are
  // you going to pay it some attention?
  function updateNudge(sc, t) {
    if (window.DeskCatNintendo?.showController) return;
    const age = t - sc.t0;
    if (!sc.pressed && age > 0.2) {
      sc.pressed = true;
      if (Math.random() < 0.4) tailPat(keyboard.resolve('Space'), t);
      else {
        const k = keyboard.randomLetter();
        const paw = strike(k, mousing(t) || keyboard.leftHand(k.code) ? 'R' : 'L', t);
        if (!opts.privacy) popup(k, t, paw.side);
        if (nudgeReleaseTimer !== null) clearTimeout(nudgeReleaseTimer);
        nudgeReleaseTimer = setTimeout(() => {
          nudgeReleaseTimer = null;
          k.down = false;
          if (paw.key === k) paw.down = false;
        }, 130);
      }
    }
    if (!sc.said && age > 0.8) { sc.said = true; say('喵?', 1.8); }
  }

  // Swatting at the other cat when it sits close by.
  function swatFriend(t) {
    const hs = screen(cat.head.getWorldPosition(tmp2), V());
    const side = S.friend.x < hs.x ? 'L' : 'R';
    startScene('swat', t, { paw: side });
    setTimeout(() => post({ friend: 'swat' }), 250);
  }

  // MARK: Frame

  let controllerWasShown = false;
  function update(t, dt) {
    const controllerShown = !!window.DeskCatNintendo?.showController;
    if (controllerShown !== controllerWasShown) {
      controllerWasShown = controllerShown;
      if (controllerShown) setListening(false, t);
      applyDeskVisibility();
      clearDeskInputVisuals();
      S.keysQuietSince = t;
      if (controllerShown) {
        wake(t);
        if (S.scene?.kind === 'nudge') endScene(t, true);
        S.lying = null;
        S.stretchUntil = 0;
        S.stop = null;
        P.lie.set(0); P.melt.set(0); P.doze.set(0);
      } else {
        // Rebuild the persistent indicator from actual Caps Lock state only.
        renderCapsLockState();
      }
    }
    if (K.nintendoProp) K.nintendoProp.update(dt, controllerShown);
    if (controllerShown) {
      S.asleep = false;
      S.lastInput = t;
      S.busyUntil = Math.max(S.busyUntil, t + 0.15);
    }
    updateMusicPose(t);
    const idle = t - S.lastInput;
    const wall = Date.now(), wallDt = clamp((wall - S.lastWall) / 1000, 0, 5);
    S.lastWall = wall;
    if (!controllerShown && !S.musicListening && !S.asleep && !S.petting && !S.nag && !S.mouseDown &&
        !S.rawPadActive && !S.deskKeys.size && idle > opts.sleepAfter) {
      S.asleep = true;
      S.act = null;
      if (S.scene) endScene(t, true);
      S.yawn = null; S.yawnAt = 0; S.stretchUntil = 0;
      S.dream = null; S.twitch = null;
      S.nextTwitch = t + 4;
      S.nextDream = t + 6;
      S.busyUntil = Math.max(S.busyUntil, t + 3);
      // Picks how to sleep this time.
      const r = Math.random();
      S.sleepPose = r < 0.5 ? 'loaf' : r < 0.75 ? 'curl' : 'tuck';
    }
    // Left alone long enough, it goes and lies down across the keyboard.
    if (S.asleep && TUNING.sprawlAfter > 0 && idle > opts.sleepAfter + TUNING.sprawlAfter * 60 && opts.role !== 'mouse') S.sleepPose = 'board';
    S.sleep += ((S.asleep ? 1 : 0) - S.sleep) * approach(S.asleep ? 1.2 : 3.6, dt);
    if (S.asleep) life.add('napSec', wallDt);
    if (S.petting) S.petUntil = t + 0.25;
    const pet = t < S.petUntil;
    if (S.petting) { life.add('petSec', dt); life.addBond(dt / 10); }

    keyboard.update(dt);
    mouseProp.update(dt, S.mouseDown && S.pointerDevice !== 'trackpad');

    if (K.trackpadProp && !S.rawPadActive && !S.rawPadSeen && t - S.lastMouse > 0.15) {
      K.trackpadProp.offset.multiplyScalar(Math.exp(-dt * 4));
    }
    updateCup(t, dt);
    updatePaw('L', paws.L, t, dt);
    updatePaw('R', paws.R, t, dt);
    if (!controllerShown) updateTailTap(t, dt);

    // Excitement: how busy the last two seconds were.
    while (S.strokes.length && t - S.strokes[0] > 2) S.strokes.shift();
    const busyness = clamp(S.strokes.length / 8, 0, 1);
    S.excite = Math.max(S.excite * Math.exp(-dt / 1.5), busyness, mousing(t) ? 0.6 : 0);

    // Irritation builds from sustained very fast typing and petting that goes on too long, and
    // fades once things are quiet again. Thresholds come from the 调节 window. The closer you
    // are, the longer it puts up with being petted.
    const level = life.level().level;
    const rate = S.strokes.length / 2;
    if (rate > TUNING.typeRate) poke((rate - TUNING.typeRate) * 0.05 * dt, t);
    // Petted too long before it has started purring, it gets fed up; once it purrs it is happy
    // for as long as you keep going.
    if (S.petting && S.petStart >= 0 && S.purr < 0.2 && t - S.petStart > TUNING.petLimit * (1 + 0.25 * (level - 1))) poke(0.3 * dt, t);
    if (t - (S.lastPoke || 0) > 2) S.annoy = Math.max(0, S.annoy - TUNING.calmRate / 100 * dt);
    const crossAt = TUNING.crossAt / 100;
    if (!S.cross && S.annoy >= crossAt) { S.cross = true; S.crossSince = t; S.thumpPhase = 0; S.act = null; if (S.scene) endScene(t, true); }
    if (S.cross && S.annoy < crossAt * 0.42 && t - S.crossSince > 3) S.cross = false;
    if (S.asleep) S.cross = false;

    // Pointer speed over the last 0.2 s, in screen points per second. Fast enough, the cat
    // gets curious and keeps watching for a moment after the pointer stops.
    while (S.moves.length && t - S.moves[0][0] > 0.2) S.moves.shift();
    S.mouseSpeed = S.moves.reduce((sum, m) => sum + m[1], 0) / 0.2;
    if (TUNING.curiousOn && !S.asleep && S.mouseSpeed > TUNING.curiousSpeed) S.curiousUntil = t + TUNING.curiousHold;
    const curiousNow = t < S.curiousUntil && !S.asleep;
    P.curious.step(curiousNow ? 1 : 0, dt);
    // Something fascinating beats a grudge: curiosity eases the cross face while it lasts.
    const curious = clamp(P.curious.x, 0, 1);
    P.cross.step(S.cross && !curiousNow ? 1 : 0, dt);
    const cross = clamp(P.cross.x, 0, 1);
    if (S.cross || curiousNow) S.busyUntil = Math.max(S.busyUntil, t + 1);

    // The break reminder: after a long stretch of work, it lies down across the keys.
    const pomoOn = !!S.pomo;
    if (!S.musicListening && !S.nag && TUNING.breakAfter > 0 && !pomoOn && !S.asleep && opts.role !== 'mouse'
      && wall - S.workStart > TUNING.breakAfter * 60e3 && wall - S.lastInputWall < 10e3) {
      S.nag = { t0: t, lastSay: t };
      if (S.scene) endScene(t, true);
      say(['起来活动一下吧', '该休息一下啦', '眼睛也要休息哦'][Math.floor(Math.random() * 3)], 4);
    }
    if (S.nag) {
      if (t - S.nag.lastSay > 40 && t - S.lastUserKey < 5) { S.nag.lastSay = t; say(['休息一下嘛', '喵！起来走走', '不让你打字了'][Math.floor(Math.random() * 3)], 3); }
      if (idle > 45) endNag('rested', t);
      else if (t - S.nag.t0 > 180) endNag('gaveup', t);
      S.busyUntil = Math.max(S.busyUntil, t + 1);
    }

    // Late at night it gets sleepy while you are still at it, and says so now and then.
    const hours = new Date().getHours() + new Date().getMinutes() / 60;
    const night = TUNING.nightOn && (hours < 12 ? hours + 24 : hours) >= TUNING.nightAt && hours < 6 + (hours < 12 ? 0 : 24)
      && wall - S.lastInputWall < 60e3 && !S.asleep;
    if (night) {
      if (t > S.nextNightYawn) { S.nextNightYawn = t + 70 + Math.random() * 80; S.yawnAt = t; }
      if (wall - S.nightSaidAt > 30 * 60e3) { S.nightSaidAt = wall; say('该睡觉啦', 3); }
    }

    // Pomodoro: focus, then a short break, round and round until switched off.
    if (S.pomo) {
      const left = S.pomo.until - wall;
      if (left <= 0) {
        if (S.pomo.phase === 'focus') {
          life.add('focus');
          S.pomo = { phase: 'break', until: wall + TUNING.pomoBreak * 60e3 };
          say(`专注完成！休息 ${TUNING.pomoBreak} 分钟`, 4);
          heart(t);
          if (!S.scene) startScene('stretch', t);
        } else {
          S.pomo = { phase: 'focus', until: wall + TUNING.pomoFocus * 60e3 };
          say('继续专注吧', 3);
        }
      }
      const mins = Math.max(1, Math.ceil((S.pomo.until - wall) / 60e3));
      const { tex } = K.badgeTexture(String(mins), S.pomo.phase);
      if (badge.material.map !== tex) { badge.material.map = tex; badge.material.needsUpdate = true; }
      badge.visible = true;
      badge.position.set(-1.12, 1.82, 0.3);
      badge.scale.set(0.5, 0.25, 1);
    } else badge.visible = false;
    const quiet = S.pomo && S.pomo.phase === 'focus';

    // Sulking after you stayed away for days: face turned away until petted for a while.
    const sulking = t < S.sulkUntil;
    if (sulking && S.petting) {
      S.sulkPet += dt;
      if (S.sulkPet > 3) { S.sulkUntil = 0; say('好吧，原谅你了', 2.4); heart(t); }
    }

    // A yawn: woken up, or sleepy late at night, or now and then when idle for a long time.
    if (S.yawnAt && t > S.yawnAt) { S.yawnAt = 0; S.yawn = { t0: t, dur: 2.4 }; S.stretchUntil = t + 7; }
    let yawnOpen = 0;
    if (S.yawn) {
      const u = (t - S.yawn.t0) / S.yawn.dur;
      if (u >= 1) S.yawn = null;
      // Wide open and held there, quivering a little at the top of the yawn, then shut.
      else yawnOpen = smooth(0, 0.25, u) * (1 - smooth(0.75, 1, u)) * (1 + 0.05 * Math.sin(t * 22) * smooth(0.3, 0.45, u) * (1 - smooth(0.6, 0.75, u)));
      S.busyUntil = Math.max(S.busyUntil, t + 0.5);
    }
    cat.setYawn(yawnOpen);
    // After a wake-up yawn, if left alone, it stretches its front legs out over the keys.
    if (!S.musicListening && !S.yawn && t < S.stretchUntil && !S.scene && idle > 1.2 && !S.asleep && !S.lying && !S.nag) {
      S.stretchUntil = 0;
      startScene('stretch', t);
    }

    // Scenes run their course; a few check for their end conditions.
    let sc = S.scene;
    if (sc && t > sc.t0 + sc.dur) {
      endScene(t);
      sc = null;
    }
    if (sc && sc.kind === 'nudge') updateNudge(sc, t);

    // Over the keys: to make you take a break, or asleep there after a long while alone.
    let lieWant = null;
    if (!S.musicListening && !controllerShown && (S.nag || (S.asleep && S.sleepPose === 'board'))) lieWant = 'board';
    if (lieWant && lieWant !== S.lieAt && P.lie.x > 0.05) lieWant = null;     // get up first, then move
    else if (lieWant) S.lieAt = lieWant;
    if (lieWant && (!S.lying || S.lying.up)) S.lying = { at: lieWant, t0: t, calm: S.asleep };
    const LS = S.lying;
    let rollWant = 0, meltWant = 0;
    if (LS && lieWant) {
      const age = t - LS.t0;
      rollWant = age >= FLOP[LS.at] ? 1 : 0;
      // Onto the keys it lowers itself, chest first. Getting up is slower and steadier.
      P.lie.hz = 1.4; P.lie.damping = 1;
      if (!LS.landed && P.lie.x > 0.9) {
        LS.landed = t;
        if (!S.asleep) P.squash.kick(0.25);
      }
      // Once down it stares at the keys a moment, then settles into the pose.
      meltWant = LS.landed && (LS.calm || t - LS.landed > STARE) ? 1 : 0;
      // Asleep, it wakes enough to move, and only dozes off again once down.
      if (!LS.landed || t - LS.landed < 1) S.sleep = Math.min(S.sleep, 0.3);
    } else if (LS) {
      LS.up = true;
      P.lie.hz = 1.1; P.lie.damping = 1;
      // It gathers its limbs first, then up (chest first, as going down), and a stretch.
      rollWant = P.melt.x > 0.3 ? 1 : 0;
      if (P.lie.x < 0.02) {
        if (LS.at === 'board' && !S.asleep) S.stretchUntil = t + 4;
        S.lying = null;
      }
    }
    P.lie.step(rollWant, dt);
    P.melt.hz = meltWant > P.melt.x ? 0.3 : 1.8;
    P.melt.step(meltWant, dt);
    P.doze.step(S.asleep && (!LS || (LS.landed && t - LS.landed >= 1)) ? 1 : 0, dt);
    P.tailLie.step(P.lie.x, dt);
    const lie = clamp(P.lie.x, 0, 1.12);
    // A settled sleeping pose is not an interaction: keep breathing at idle cadence.
    if (S.lying && (!S.asleep || S.lying.up || !S.lying.landed || t - S.lying.landed < 2 || P.melt.x < 0.95)) S.busyUntil = Math.max(S.busyUntil, t + 0.5);
    sc = S.scene;
    const scU = sc ? (t - sc.t0) / sc.dur : 0;

    // Purring: petted past the 呼噜 threshold, or the pointer resting by its head once close.
    const hs = screen(cat.head.getWorldPosition(tmp2), V());
    S.rubCursor = level >= 3 && !pet && !S.asleep && !S.cross && !sc && S.cursor && t - S.cursorSeen > 1.2
      && Math.hypot(S.cursor.x - hs.x, S.cursor.y - hs.y) < 85 && !sulking;
    const purring = (pet && !S.cross && S.petStart >= 0 && t - S.petStart > TUNING.purrAfter && !sulking) || S.rubCursor;
    P.purr.step(purring ? 1 : 0, dt);
    S.purr = clamp(P.purr.x, 0, 1);
    S.breath += dt * mix(0.45, 0.38, S.purr);
    sound.enabled = opts.sound;
    sound.purr(S.purr, S.breath);
    if (S.purr > 0.7 && t > S.nextHeart) { S.nextHeart = t + 1.4; heart(t, 0.16); }
    if (S.purr > 0.02) S.busyUntil = Math.max(S.busyUntil, t + 0.5);

    // Slow blink back when you slow-blink at it (double-click its head).
    if (S.blinkAskAt && t > S.blinkAskAt) {
      S.blinkAskAt = 0;
      if (Math.random() < clamp(TUNING.blinkBack / 100 + 0.08 * (level - 1), 0, 0.98) && !sulking) {
        S.act = { kind: 'slowBlink', t0: t, dur: 1.8, side: 1 };
        heart(t);
        life.add('blinks');
        life.addBond(2);
      } else {
        S.act = { kind: 'look', t0: t, dur: 2.2, side: Math.random() < 0.5 ? -1 : 1 };
      }
    }

    // Idle fidgets, only when nothing else is going on.
    const idleFor = t - S.lastInput;
    const friendNear = S.friend && Math.abs(S.friend.x - hs.x) < 520 && Math.abs(S.friend.y - hs.y) < 300;
    if (S.act && t > S.act.t0 + S.act.dur) S.act = null;
    if (!S.musicListening && !S.act && !sc && t > S.nextAct && idleFor > 2.5 && !S.asleep && !pet && !S.cross && !curiousNow && !quiet && !S.nag && !sulking) {
      S.nextAct = t + 4 + Math.random() * 5;
      const r = Math.random();
      if (opts.cup && !S.cupFall && !S.cupBackAt && idleFor > 20 && t > S.nextPush && r < 0.25 && opts.role !== 'keys') {
        startScene('push', t);
      } else if (friendNear && r >= 0.32 && r < 0.55) {
        if (Math.random() < 0.6) swatFriend(t);
        else { S.act = { kind: 'slowBlink', t0: t, dur: 1.6, side: 1 }; post({ friend: 'blink' }); }
      } else {
        const kinds = ['tilt', 'tilt', 'ear', 'slowBlink', 'look', 'tail', 'groom'];
        if (idleFor > 40) kinds.push('yawn');
        const kind = kinds[Math.floor(Math.random() * kinds.length)];
        if (kind === 'yawn') S.yawnAt = t;
        else S.act = { kind, t0: t, dur: { tilt: 1.8, ear: 0.4, slowBlink: 1.4, look: 2.2, tail: 1, groom: 2.6 }[kind], side: Math.random() < 0.5 ? -1 : 1 };
      }
      S.busyUntil = Math.max(S.busyUntil, t + (S.act ? S.act.dur : 1) + 0.8);
    }
    // Only using the mouse for a long while, it comes looking for attention.
    if (!S.musicListening && !controllerShown && !sc && TUNING.needyAfter > 0 && !quiet && !S.asleep && !S.nag && opts.role !== 'mouse' && t - S.lastMouse < 5
      && t - S.keysQuietSince > TUNING.needyAfter * 60 && t > S.nextNudge) {
      S.nextNudge = t + TUNING.needyAfter * 60;
      S.keysQuietSince = t;
      startScene('nudge', t);
    }
    sc = S.scene;
    const act = S.act, actU = act ? (t - act.t0) / act.dur : 0;
    // Smooth in, hold, smooth out over the fidget's duration.
    const actEnv = act && actU >= 0 ? smooth(0, 0.25, actU) * (1 - smooth(0.7, 1, actU)) : 0;
    const scEnv = sc ? smooth(0, 0.15, scU) * (1 - smooth(0.85, 1, scU)) : 0;

    // Body: the haunches stay planted; the spine bends towards whatever the busy paw reaches for.
    const striking = !controllerShown && Object.values(paws).find(p => p.key && (p.down || t - p.t0 < 0.3));
    let shift = 0, hunch = 0, squash = 0;
    const push = sc && sc.kind === 'push' ? beatOf(sc, t) : null;
    // Reaching for the cup counts from the lift until it has watched the cup go.
    const pushing = push && sc.raised && ['reach', 'hover', 'tap', 'check', 'shove', 'caught', 'watch'].includes(push.b.kind);
    const padPose = mousing(t) && S.pointerDevice === 'trackpad' && K.trackpadProp &&
      !pushing && !S.scene && !S.lying && P.lie.x < 0.15;
    if (padPose) {
      // Move the shoulder toward the real contact instead of lengthening the foreleg.
      const contact = K.trackpadProp.top(tmp2);
      shift = clamp((contact.x - cat.home.x + 0.27) * 0.64, -0.78, -0.35);
      hunch = clamp((contact.z - 0.27) * 0.58, 0.24, 0.55);
      squash = 0.18;
    } else if (mousing(t) || pushing) {
      shift = (paws.L.pos.x - cat.home.x + 0.3) * 0.45;
      hunch = 0.1;
      squash = 0.07;
    } else if (striking) {
      const arm = cat.arms[striking.side < 0 ? 0 : 1];
      shift = (keyboard.keyTop(striking.key, tmp2).x - cat.home.x - arm.shoulderLocal.x) * 0.32;
      hunch = 0.16;
    }
    // A burst of typing settles the cat into a rounder, lower loaf over the keys.
    if (!controllerShown && t - S.lastKey < 1.2) { hunch = Math.max(hunch, 0.12 + 0.06 * busyness); squash = Math.max(squash, 0.09 + 0.04 * busyness); }
    hunch += 0.1 * S.sleep;
    squash += 0.08 * S.sleep;
    // Yawning it stretches up tall.
    squash -= 0.07 * yawnOpen;
    // Curled up asleep it sinks lower still.
    if (S.sleepPose === 'curl') squash += 0.06 * S.sleep;
    // Curious: leans in a little towards what it is watching, chest up rather than loafed.
    hunch += 0.06 * curious;
    squash -= 0.04 * curious;
    // Sitting about, it shifts its weight from time to time.
    if (t > S.nextLean) {
      S.nextLean = t + mix(5, 12, Math.random());
      S.lean = Math.random() < 0.3 ? 0 : mix(-0.07, 0.07, Math.random());
    }
    if (!sc && !S.lying && !mousing(t) && t - S.lastKey > 2) shift += S.lean;
    // Patting with the tail, the hips shift a touch towards it.
    shift += 0.06 * smooth(0, 1, tailTap.reach);
    // A cold winter cat sits fluffed up and low.
    const winter = opts.festival && life.winter() && opts.outfit !== 'none';
    if (winter) squash += 0.03;
    if (sc && sc.kind === 'stretch') { hunch += 0.3 * scEnv; squash += 0.12 * scEnv; }
    // 敲键盘: settled on the keys and left alone a while, it has a go at typing itself, both paws
    // pattering on the keys, eyes squeezed shut with glee. Your typing stops it.
    const hogging = !controllerShown && !!(S.nag && S.lying && S.lying.landed && !S.lying.up && S.lieAt === 'board' && P.melt.x > 0.85);
    if (hogging && !S.play && t - S.lastUserKey > 6 && t - S.lying.landed > 8 && t > S.nextPlay) {
      S.play = { t0: t, dur: 2.6, next: t + 0.15, side: 'L', up: null };
      S.nextPlay = t + mix(14, 22, Math.random());
    }
    if (S.play) {
      const pl = S.play;
      if (pl.up && (t > pl.up.at || !hogging)) releasePlayKey(pl);
      if (!hogging || t - pl.t0 > pl.dur) { if (!pl.up) S.play = null; }
      else if (t >= pl.next && !pl.up) {
        const near = lieStage.paws[pl.side === 'L' ? 0 : 1];
        let k = null;
        for (let i = 0; i < 30 && !k; i++) {
          const c = keyboard.randomLetter();
          if (keyboard.keyTop(c, tmp3).distanceTo(near) < 0.32 && !c.down) k = c;
        }
        if (k) {
          // Its own keys do not count as you typing.
          const lastKey = S.lastKey;
          strike(k, pl.side, t);
          S.lastKey = lastKey;
          paws[pl.side].lift = 1.6;
          if (!opts.privacy) popup(k, t, pl.side === 'L' ? -1 : 1);
          pl.up = { k, side: pl.side, at: t + 0.09 };
        }
        pl.side = pl.side === 'L' ? 'R' : 'L';
        pl.next = t + mix(0.15, 0.24, Math.random());
      }
      S.busyUntil = Math.max(S.busyUntil, t + 0.5);
    }
    // Reaching out onto the keys it leans well forward.
    if (S.lying && !S.lying.up && S.lieAt === 'board' && t - S.lying.t0 < FLOP.board + 0.3) hunch += 0.3 * smooth(0, 0.3, t - S.lying.t0);
    // Locked onto the cup it sinks a little and leans in; watching it fall, it peers after it.
    P.hunt.step(push && ['notice', 'reach', 'hover', 'tap', 'shove'].includes(push.b.kind) ? 1 : 0, dt);
    const hunt = clamp(P.hunt.x, 0, 1);
    hunch += 0.06 * hunt;
    squash += 0.04 * hunt;
    if (push && push.b.kind === 'watch') { hunch += 0.16; shift -= 0.12; }
    const caught = push && push.b.kind === 'caught';
    const innocent = push && push.b.kind === 'innocent';
    if (S.purr > 0.6) squash += 0.015 * Math.sin(S.breath * Math.PI * 4);
    P.padLean.step(padPose ? 1 : 0, dt);
    // Keep shoulders quiet while gripping; keyboard/pointer monitoring stays active.
    P.shift.step(controllerShown ? 0 : shift, dt);
    P.hunch.step(controllerShown ? 0.06 : hunch, dt);
    P.squash.damping = (S.asleep || S.sleep > 0.05 || S.lying) ? 1 : 0.55;
    P.squash.step(controllerShown ? 0 : squash, dt);
    P.flinch.step(0, dt);
    // Integrate frequency into phase. Multiplying absolute uptime by a changing
    // frequency causes violent apparent vibration after the app has run a while.
    S.sleepBreathPhase = (S.sleepBreathPhase + dt * mix(2.1, 1.1, S.sleep)) % (2 * Math.PI);
    S.lieBreathPhase = (S.lieBreathPhase + dt * mix(3.2, 2.3, S.sleep)) % (2 * Math.PI);
    const breathe = Math.sin(S.sleepBreathPhase) * mix(0.012, 0.02, S.sleep);
    cat.bend.x = P.shift.x;
    cat.bend.z = P.hunch.x;
    cat.bend.squash = P.squash.x - 0.1 * P.flinch.x;
    // Lying down: the spine itself lies down (chest first, then the hips), so the outline becomes
    // a lying cat's.
    const L = LIE[S.lieAt], melt = clamp(P.melt.x, 0, 1), st = poseNow(L, melt, clamp(P.doze.x, 0, 1), !!(S.lying && S.lying.calm));
    cat.body.position.copy(cat.home);
    // Shift the seat just a little while the chest leans. The paws still target
    // the full physical surface and the rest of the body follows naturally.
    const padWeight = clamp(P.padLean.x, 0, 1) * (1 - clamp(lie, 0, 1));
    cat.body.position.x -= 0.12 * padWeight;
    cat.body.position.z += 0.06 * padWeight;
    cat.body.position.x += (S.purr > 0.3 ? Math.sin(t * 150) * 0.003 * S.purr : 0);
    cat.lying.amount = clamp(lie, 0, 1.08);
    // Cross while lying, the tail comes down off the back onto the desk beside the rump and
    // thumps there, so the slam lands where the tail actually hits.
    if (cross > 0.01 && lie > 0.05) {
      st.tail.forEach((q, i) => {
        const w = (i + 1) / st.tail.length;
        tmp3.copy(THUMP_LIE[i]);
        tmp3.y += S.thumpLift * 0.9 * w ** 1.4;
        tmp3.x -= S.thumpLift * 0.18 * w ** 2;
        q.lerp(tmp3, cross);
      });
    }
    shapeLying(st, L.lead, cat.body.position);
    // Lying, each breath lifts the back and the flank: slow and deep asleep.
    const lieBreath = Math.sin(S.lieBreathPhase) * mix(0.02, 0.035, S.sleep);
    for (const k of [0, 1]) { cat.lying.kF[k] *= 1 + lieBreath; cat.lying.kS[k] *= 1 + lieBreath * 0.4; }
    // A slight sideways lean of the whole body sells the weight shift; most of it is in the
    // spine. No twist about the vertical: the round body would not show it, but the bib, collar
    // and stripes would slide round to the side.
    const up = 1 - clamp(lie, 0, 1);
    cat.body.rotation.set(0.05 * S.sleep * up, 0, -P.shift.x * 0.06 * up);
    cat.body.scale.set(1 + breathe * 0.4 * up, 1 + breathe * up, 1 + breathe * 0.4 * up);
    cat.bendBody();
    cat.placeHead();
    // At the keyboard, keys go down under its paws and its chin.
    const atKeys = S.lying && S.lieAt === 'board';
    const weights = atKeys ? [paws.L, paws.R].filter(p => p.pos.y < 0.32 && !p.key).map(p => p.pos) : [];
    if (atKeys && lie > 0.6) for (const [c, dx] of chinAt.map((c, i) => [c, (i - 1) * 0.13])) weights.push(c.set(st.head.x + dx, 0, st.head.z - 0.08));
    keyboard.weigh(0, 0, weights);

    // Gaze target: the key being pressed, else the pointer; the eyes get there first.
    const headScreen = hs;
    let focus = null;
    const typing = Object.values(paws).find(p => p.key && p.down);
    // 盯着键盘: down on its elbows at the keyboard, it watches the keys.
    const staring = !!(S.lying && !S.lying.up && S.lieAt === 'board' && !S.lying.calm && melt < 0.5);
    if (staring) focus = screen(tmp2.set(0.1, 0.24, 1.05), V());
    else if (push && ['notice', 'reach', 'hover', 'tap', 'shove'].includes(push.b.kind)) focus = screen(cup.group.position, V());
    else if (push && push.b.kind === 'watch') focus = screen(S.cupFall ? cup.group.position : tmp2.copy(cup.group.position).setY(-0.6), V());
    else if (typing && t - S.lastKey < 0.6) focus = screen(keyboard.keyTop(typing.key, tmp2), V());
    else if (tailTap.key && t - tailTap.t0 < 0.6) focus = screen(tailTap.tip, V());
    else if (S.friend && friendNear && t - S.cursorSeen > 4 && !S.nag) focus = V(S.friend.x, S.friend.y, 0);
    else if (S.cursor) focus = V(S.cursor.x, S.cursor.y, 0);
    // Looking at you: straight out of the screen.
    const atYou = (push && ['check', 'caught', 'innocent'].includes(push.b.kind)) || (sc && sc.kind === 'nudge' && t - sc.t0 > 0.7)
      || (S.nag && t - S.lastKey > 0.6 && !staring) || stopping(t);
    if (atYou || S.musicListening) focus = null;
    let lx = 0, ly = 0;
    if (focus) {
      lx = clamp((focus.x - headScreen.x) / 260, -1, 1);
      ly = clamp((focus.y - headScreen.y) / 220, -1, 1);
    }
    if (act && act.kind === 'look') { lx = mix(lx, act.side * 0.8, actEnv); ly = mix(ly, -0.3, actEnv); }
    if (pet || S.sleep > 0.5) { lx *= 0.2; ly *= 0.2; }
    P.gazeX.step(lx, dt);
    P.gazeY.step(ly, dt);

    const wakeAge = t - S.wakeAt;
    const shake = wakeAge >= 0 && wakeAge < 0.65
      ? Math.sin(wakeAge * 10) * 0.045 * Math.sin(Math.PI * wakeAge / 0.65) ** 2
      : 0;
    const rubbing = pet || S.rubCursor;
    S.rub += ((rubbing ? 1 : 0) - S.rub) * approach(8, dt);
    const rubWave = Math.sin(t * 7.5) * 0.09 * S.rub;
    const petSide = clamp(S.rubCursor ? (S.cursor.x - hs.x) / 90 : S.petX, -1, 1);
    // The head follows the gaze, a beat behind. At rest the face tips up towards the viewer, who
    // looks down on the desk; reaching, the cat ducks its head to watch the paw.
    // Cross, it turns its face away from the pointer in a huff and lowers its head a little.
    // Sulking looks much the same without the temper.
    const huffing = Math.max(cross, sulking ? 0.8 : 0);
    const huff = huffing * (lx >= 0 ? -1 : 1) * 0.32;
    // Curious, it turns its whole face to follow the pointer, not just its eyes.
    const follow = mix(0.3, 0.5, curious);
    // Washing, it turns and tips its head down onto the paw.
    const licking = act && act.kind === 'groom' ? actEnv : 0;
    P.yaw.step(mix(lx * follow, huff, huffing) + petSide * 0.18 * S.rub + 0.14 * licking, dt);
    let nod = S.musicListening ? 0.085 * Math.sin(beatPhase(t) * Math.PI * 2) : 0;
    if (act && act.kind === 'nod') nod = Math.sin(clamp(actU, 0, 1) * Math.PI * 2) * 0.22;
    if (sc && sc.kind === 'stretch') nod -= 0.12 * scEnv;
    if (licking) nod += (0.16 + 0.1 * lick(t)) * licking;
    cat.setLick(smooth(0.4, 0.8, licking) * smooth(0.3, 0.9, lick(t)));
    P.pitch.step(ly * mix(0.12, 0.22, curious) * (1 - huffing) - 0.28 + 0.5 * P.hunch.x + (mousing(t) ? 0.06 : 0) + 0.5 * S.sleep + 0.08 * cross
      - 0.5 * yawnOpen + nod, dt);
    // Curious head tilt: towards a key being watched, or a fidget, or a pointer resting nearby.
    let roll2 = 0;
    if (striking) roll2 = clamp(P.shift.x * 1.2, -0.18, 0.18);
    if (act && (act.kind === 'tilt' || act.kind === 'oops')) roll2 += act.side * 0.26 * actEnv;
    if (S.cursor && !striking && !mousing(t) && t - S.cursorSeen > 1.2 && Math.abs(lx) < 0.5 && Math.abs(ly) < 0.6) roll2 += 0.12 * Math.sign(lx || 1);
    // All innocence after the cup has gone: head cocked, looking at you.
    if (innocent) roll2 += 0.16;
    // The classic curious head cock, towards the side the pointer is on.
    roll2 += 0.2 * curious * (lx >= 0 ? -1 : 1);
    // Curled up, it rests its head over to one side.
    if (S.sleepPose === 'curl') roll2 += 0.35 * S.sleep;
    if (S.musicListening) roll2 = 0.13 * Math.sin(beatPhase(t) * Math.PI);
    P.roll.step(roll2 - petSide * 0.12 * S.rub + 0.08 * S.sleep - 0.14 * licking, dt);
    // Lying, the head is put down where the pose rests it, tipped over onto its chin or cheek, its
    // face still turned to you; the neck runs into it from behind. Sitting it stays upright
    // whatever the spine does. The nods and turns of the sitting head are added on top, the nods
    // only a little when lying, since a nod there would turn the face away.
    const lw = cat.lieAt(cat.NECK_S);
    headLie.setFromEuler(headLieEuler.set(st.pitch, 0, st.roll));
    if (lw > 0) cat.headPivot.position.lerp(tmp.copy(cat.head.position).applyQuaternion(headLie).negate().add(st.head).sub(cat.body.position), lw);
    headEuler.set(P.pitch.x * mix(1, 0.3, lw), P.yaw.x + shake, -P.yaw.x * 0.2 + rubWave);
    cat.headPivot.quaternion.identity().slerp(headLie, lw).multiply(headTurn.setFromEuler(headEuler));
    // The head stays level however the body leans, and cocks about its own centre.
    cat.head.rotation.z = P.roll.x - cat.body.rotation.z;
    cat.headPivot.position.x += rubWave * 0.4;
    cat.placeCollar();
    if (cat.outfit.kind === 'cny') cat.swingScarf(Math.sin(t * 2.3) * 0.02 + P.shift.x * 0.2);

    // Ears perk up when excited, stand up and swivel forward when curious, flatten back when
    // rubbed, go out sideways ("airplane ears") when cross; a fidget flicks one of them.
    const earsBack = (act && act.kind === 'oops' ? 0.3 * actEnv : 0) + 0.4 * P.flinch.x + 0.25 * yawnOpen
      + (caught ? 0.28 : 0);
    P.ears.step(0.1 * S.excite * (1 - cross) + 0.12 * Math.max(curious, hunt) - 0.22 * S.rub - 0.55 * cross - earsBack, dt);
    // Now and then one ear flicks at some sound only it can hear, asleep too.
    if (t > S.nextTwitch) {
      S.nextTwitch = t + mix(3, 9, Math.random()) * (S.asleep ? 1.6 : 1);
      if (!cross) {
        S.twitch = { side: Math.random() < 0.5 ? -1 : 1, t0: t, size: mix(0.14, 0.26, Math.random()) };
        S.busyUntil = Math.max(S.busyUntil, t + 0.5);
      }
    }
    // Asleep and melted, now and then a front paw (0, 1) or a hind foot (2, 3) twitches in a dream.
    if (S.dream && (t - S.dream.t0 >= 0.9 || !S.asleep)) S.dream = null;
    if (S.asleep && S.sleep > 0.95 && S.lying && S.lying.landed && melt > 0.95 && t > S.nextDream) {
      S.nextDream = t + mix(6, 14, Math.random());
      S.dream = { part: Math.floor(Math.random() * 4), t0: t };
    }
    const tw = S.twitch, twU = tw ? (t - tw.t0) / 0.3 : 1;
    if (twU >= 1) S.twitch = null;
    for (const e of cat.ears) {
      let flick = act && act.kind === 'ear' && e.s === act.side ? Math.sin(actU * Math.PI * 3) * 0.3 * (1 - actU) : 0;
      if (tw && twU < 1 && e.s === tw.side) flick += Math.sin(twU * Math.PI * 2) * tw.size * (1 - twU);
      cat.turnEar(e, -e.s * (e.tilt - P.ears.x) + flick, -0.12 - 0.35 * cross + 0.12 * curious);
    }

    // Eyes: pupils lead; blink, slow-blink when relaxed, squint when petted, close when asleep.
    // A curious cat stares: no blinking while it watches.
    // Sometimes a double blink.
    if (t > S.nextBlink + 0.15) S.nextBlink = t + (Math.random() < 0.2 ? 0.12 : 2.5 + Math.random() * 4);
    if ((curiousNow || hunt > 0.5 || caught) && t > S.nextBlink - 0.2) S.nextBlink = t + 0.5;
    let blink = t > S.nextBlink ? Math.sin(clamp((t - S.nextBlink) / 0.15, 0, 1) * Math.PI) : 0;
    if (act && act.kind === 'slowBlink' && actU >= 0) blink = Math.max(blink, 0.85 * Math.sin(clamp(actU, 0, 1) * Math.PI));
    const closed = (pet && !S.cross) || S.sleep > 0.5 || yawnOpen > 0.45 || S.purr > 0.5 || !!(act && act.kind === 'groom' && actEnv > 0.5);
    // Sleepy late at night and sulking, the lids hang heavy.
    const lid = night ? 0.72 : sulking ? 0.6 : 1;
    // Excited and curious cats' pupils go wide and round (curious most of all, up to the size set
    // in the 调节 window); cross ones narrow to slits under heavy lids. The pupil never grows past
    // the iris, so it stays a black disc inside a coloured ring.
    // Holding the keyboard it looks up at you round-eyed, as on the sticker.
    const dilate = Math.min(2.6, mix(1 + 0.25 * S.excite, TUNING.pupilSize / 100, Math.max(curious, 0.7 * hunt, caught || innocent ? 0.8 : 0,
      S.nag && S.lying ? 0.85 : 0)) * (1 - 0.5 * cross));
    // Squeezed shut with glee (^ ^) having a go at the keys; just the one eye for the wink as it
    // holds a paw up at you.
    const glee = !!S.play;
    const winkEye = stopping(t) ? 1 : 0;
    for (const e of cat.eyes) {
      const happy = !closed && (glee || e.s === winkEye), shut = closed || happy;
      // Yawning wide, the eyes squeeze shut into arches.
      cat.setLid(e, happy || yawnOpen > 0.45 ? -1 : 1);
      e.iris.visible = e.pupil.visible = e.shine.visible = !shut;
      e.arc.visible = shut;
      e.group.scale.y = (1 - 0.9 * blink) * (1 - 0.42 * cross) * (1 + 0.1 * curious + 0.15 * P.flinch.x + (caught ? 0.12 : innocent ? 0.07 : 0)) * (shut ? 1 : lid);
      e.group.scale.x = 1 + 0.06 * curious;
      let px = P.gazeX.x, py = P.gazeY.x;
      if (focus) {
        const es = screen(e.group.getWorldPosition(tmp2), V());
        px = clamp((focus.x - es.x) / 170, -1, 1);
        py = clamp((focus.y - es.y) / 170, -1, 1);
      }
      // Width grows with `dilate`; very wide, the slit's height shrinks a touch so it reads round.
      e.pupil.scale.x += (0.044 * dilate - e.pupil.scale.x) * approach(10, dt);
      e.pupil.scale.y += (0.11 - 0.012 * Math.max(0, dilate - 1.5) - e.pupil.scale.y) * approach(10, dt);
      // A slight inward, downward resting gaze gives the reference's soft cross-eyed look. The
      // pupil may only travel as far as keeps it inside the iris, so a wide one sits near the
      // centre; the limit applies to where it is now, not only where it is heading.
      const room = Math.max(0, e.iris.scale.x - e.pupil.scale.x - 0.012);
      e.pupil.position.x += (clamp(px * 0.07 - e.s * 0.012, -room, room) - e.pupil.position.x) * approach(22, dt);
      e.pupil.position.x = clamp(e.pupil.position.x, -room, room);
      e.pupil.position.y += (-py * 0.02 - e.pupil.position.y) * approach(22, dt);
    }
    // Rubbing flushes the cheeks; the "blush" look keeps a faint flush all the time, and so do
    // the pale coats, a little.
    cat.blushMat.opacity = Math.max(0.55 * S.rub, cat.look.blush ? 0.4 : cat.coat.cheek, glee ? 0.8 : 0) * (1 - cross);

    // The tail sways faster when the cat is worked up and twitches as irritation builds; a fidget
    // gives it a flick.
    // Curious, the tail goes still apart from a quick twitch at the tip.
    S.tailPhase += dt * (1 + 1.4 * S.excite + 2.5 * S.annoy + 3 * Math.max(curious, hunt));
    const flickTail = act && act.kind === 'tail' ? Math.sin(actU * Math.PI) * 2 : 0;
    // Cross: bursts of three thumps (lift slowly, slam down hard, rest a beat), then a pause.
    let lift = 0, lash = 0;
    if (cross > 0.05) {
      const prev = S.thumpPhase;
      S.thumpPhase += dt * TUNING.thumpRate;
      const beat = Math.floor(S.thumpPhase), u = S.thumpPhase - beat, resting = beat % 4 === 3;
      if (!resting) lift = u < 0.6 ? smooth(0, 0.6, u) : u < 0.72 ? 1 - ((u - 0.6) / 0.12) ** 2 : 0;
      lash = Math.sin(S.thumpPhase * Math.PI * 0.5) * 0.6;
      const slamAt = beat + 0.72;
      if (!resting && S.cross && prev < slamAt && S.thumpPhase >= slamAt) slam(t);
    }
    S.thumpLift += (lift - S.thumpLift) * approach(40, dt);
    // The tip touches the right half of the space bar; the tail is about 0.075 thick there.
    if (tailTap.key) keyboard.keyTop(tailTap.key, tailTap.tip).add(V(0.36, 0.075 + tailTap.hover, -0.02));
    const reach = smooth(0, 1, tailTap.reach);
    // In winter, sitting still, the tail wraps round the paws to keep them warm.
    const wrap = winter && t - S.lastKey > 3 && !mousing(t) ? 0.4 : 0;
    cat.updateTail(S.tailPhase, (1 - S.sleep) * (1 + 0.6 * S.excite + flickTail + 1.5 * S.annoy) * (1 - cross) * (1 - 0.55 * Math.max(curious, hunt)) * (1 - reach), S.sleep,
      cross * (1 - reach) * (1 - lie), S.thumpLift, lash, reach * (1 - lie), tailTap.tip, clamp(P.tailLie.x, 0, 1), wrap * (1 - lie), dt);

    // Asleep a hind paw may twitch in a dream too.
    cat.kickHind([0, 1].map(i => {
      const d = S.dream, du = d && d.part === 2 + i ? (t - d.t0) / 0.8 : 1;
      const twitch = du >= 0 && du < 1 ? Math.sin(du * 12) * Math.sin(Math.PI * du) ** 2 * 0.015 : 0;
      return V(twitch, 0, twitch * 0.5);
    }));

    // The desk hops when the tail lands; the anger mark pulses on each thump.
    P.desk.step(0, dt);
    keyboard.group.position.y = 0.02 + P.desk.x;
    mouseProp.group.position.y += P.desk.x * 1.4;
    angerMark.visible = cross > 0.1 || P.flinch.x > 0.3;
    if (angerMark.visible) {
      cat.headPivot.updateMatrixWorld();
      angerMark.position.set(-0.42, 0.85, 0.2).applyMatrix4(cat.headPivot.matrixWorld);
      const pulse = 1 + 0.25 * Math.max(0, 1 - (t - S.lastSlam) / 0.25);
      const show = Math.max(cross, P.flinch.x);
      angerMark.scale.setScalar(0.27 * show * pulse);
      angerMark.material.opacity = show;
    }
    for (let i = effects.length - 1; i >= 0; i--) {
      const fx = effects[i], age = t - fx.t0, u = age / fx.life;
      if (u >= 1) { scene.remove(fx.sprite); effects.splice(i, 1); continue; }
      fx.sprite.position.copy(fx.from).addScaledVector(fx.vel, age);
      const pop = fx.kind === 'bang' ? 0.5 + 0.7 * smooth(0, 0.3, u) : fx.kind === 'dust' ? 0.6 + 0.9 * u : 0.6 + 0.4 * smooth(0, 0.15, u);
      const s = fx.size * pop;
      fx.sprite.scale.set(s, s, 1);
      fx.sprite.material.opacity = fx.kind === 'bang' ? 1 - smooth(0.5, 1, u) : fx.kind === 'dust' ? 0.9 * (1 - u) : 1 - smooth(0.6, 1, u);
    }
    for (const arm of cat.arms) {
      const p = arm.s < 0 ? paws.L : paws.R;
      const precision = controllerShown && window.DeskCatNintendo.state.pose === 'float' ? 1 : 0;
      p.controllerPrecision = mix(p.controllerPrecision || 0, precision, approach(12,dt));
      const reaching = precision && K.nintendoProp.pawIsActive(p.side) ? 1 : 0;
      p.controllerReach = mix(p.controllerReach || 0,reaching,approach(16,dt));
      cat.updateArm(arm,p.pos,p.limp,p.elbow,p.aim,p.controllerPrecision,p.controllerReach);
    }

    for (let i = popups.length - 1; i >= 0; i--) {
      const p = popups[i], age = t - p.t0;
      if (p.dictation || p.capsLockState) {
        p.upAt = null;
      } else if (!p.key.down && p.upAt === null) {
        p.upAt = t;
      }
      const fade = p.upAt === null ? 1 : clamp(1 - (t - p.upAt - 0.35) / 0.3, 0, 1);
      const pop = 0.6 + 0.4 * Math.min(1, age / 0.12);
      const h = 0.27 * pop;
      p.sprite.scale.set(h * p.sprite.userData.aspect, h, 1);
      p.sprite.position.copy(p.sprite.userData.base).add(V(0, 0.22 + 0.14 * smooth(0, 0.25, age), 0));
      keepPopupInsideViewport(p.sprite);
      p.sprite.material.opacity =
        fade * (p.capsPending ? 0.55 : 1);

      if (fade <= 0) { scene.remove(p.sprite); p.sprite.material.dispose(); popups.splice(i, 1); }
    }

    layoutKeyPopups();

    // The copied card floats up over the head and waits there; pasting drops it onto the key.
    if (S.clip) {
      const c = S.clip, age = t - c.t0;
      cat.head.getWorldPosition(tmp3).add(V(0.62, 0.42, 0.1));
      if (c.pasteAt < 0) {
        c.sprite.position.lerpVectors(c.from, tmp3, smooth(0, 0.5, age));
        c.sprite.position.y += Math.sin(t * 2.5) * 0.02 * smooth(0.5, 0.8, age);
        c.sprite.scale.setScalar(0.24 * smooth(0, 0.15, age));
        c.sprite.material.opacity = 1 - smooth(12, 13, age);
        if (age > 13) { clearClipboardSprite(); }
      } else {
        const u = (t - c.pasteAt) / 0.35;
        c.sprite.position.lerpVectors(c.from, c.to, smooth(0, 1, u));
        c.sprite.position.y += Math.sin(clamp(u, 0, 1) * Math.PI) * 0.2;
        c.sprite.material.opacity = 1 - smooth(0.9, 1.4, u);
        if (u > 1 && !c.landed) { c.landed = true; effect('check', c.to.clone().add(V(0, 0.2, 0)), 0.6, 0.14, V(0, 0.25, 0), 44); }
        if (u > 1.4) { clearClipboardSprite(); }
      }
      S.busyUntil = Math.max(S.busyUntil, t + 0.5);
    }

    if (bubble) {
      const age = t - bubble.t0;
      const maxH = bubble.activity ? 0.60*(bubble.textureHeight || 174)/174 : Math.min(0.36,(window.innerWidth*0.44)/(95*bubble.aspect));
      const h = maxH * (0.7 + 0.3 * smooth(0, 0.15, age));
      cat.head.getWorldPosition(bubble.sprite.position).add(V(0.20 + h * bubble.aspect / 2, bubble.activity ? 0.76+(h-0.60)/2 : 0.65, 0.2));
      bubble.sprite.scale.set(h * bubble.aspect, h, 1);
      // Keep it inside the window: a long line shifts left.
      screen(bubble.sprite.position, tmp2);
      const px=bubble.activity?feedbackPixelsPerWorldUnit():95;
      const halfW=h*bubble.aspect*px/2;
      const over=tmp2.x+halfW-window.innerWidth+6;
      if(over>0)bubble.sprite.position.x-=over/px;
      if(bubble.activity){screen(bubble.sprite.position,tmp2);const under=6-(tmp2.x-halfW);if(under>0)bubble.sprite.position.x+=under/px;const top=6-(tmp2.y-h*px/2);if(top>0)bubble.sprite.position.y-=top/px;}
      bubble.sprite.material.opacity = 1 - smooth(bubble.dur - 0.3, bubble.dur, age);
      if (age > bubble.dur) clearSpeechBubble();
      else S.busyUntil = Math.max(S.busyUntil, t + 0.3);
    }

    updateSystemBubble(t);
    if(clipboardFeedback && t>=clipboardFeedback.expires) clearClipboardFeedback();
    drainActivityBubbles();

    if (S.sleep > 0.7 && t > S.nextZ) {
      S.nextZ = t + 1.3;
      const { tex } = K.labelTexture('Z', 'z');
      const sprite = new THREE.Sprite(new THREE.SpriteMaterial({ map: tex, depthTest: false, transparent: true }));
      sprite.renderOrder = 40;
      cat.head.getWorldPosition(sprite.position).add(V(0.45, 0.55, 0));
      sprite.userData.base = sprite.position.clone();
      scene.add(sprite);
      zs.push({ sprite, t0: t });
    }
    for (let i = zs.length - 1; i >= 0; i--) {
      const z = zs[i], age = t - z.t0;
      const s = 0.16 + age * 0.08;
      z.sprite.scale.set(s, s, 1);
      z.sprite.position.copy(z.sprite.userData.base).add(V(Math.sin(age * 2.2) * 0.08 + age * 0.12, age * 0.32, 0));
      z.sprite.material.opacity = clamp(Math.min(age / 0.3, (2.6 - age) / 0.6), 0, 1);
      if (age > 2.6) { scene.remove(z.sprite); zs.splice(i, 1); }
    }

    if (pet || popups.length || effects.length || cross > 0.02 || S.sleep > 0.02 && S.sleep < 0.98 || t - S.wakeAt < 0.7 || S.scene) {
      S.busyUntil = Math.max(S.busyUntil, t + 0.5);
    }
    if (opts.persist) life.tick();
  }

  function heart(t, size = 0.2) {
    cat.head.getWorldPosition(tmp3);
    effect('heart', tmp3.clone().add(V((Math.random() - 0.5) * 0.4, 0.62, 0.15)), 1.3, size, V(0.05, 0.35, 0), 44);
  }

  function endNag(how, t) {
    S.nag = null;
    if (how === 'rested') {
      life.add('breaks');
      heart(t);
      S.workStart = Date.now();
    } else {
      // Snoozed (petted) or given up on: it asks again in ten minutes.
      S.workStart = Date.now() - Math.max(0, TUNING.breakAfter - 10) * 60e3;
      say(how === 'snooze' ? '那再给你 10 分钟' : '哼，随你吧', 2.6);
    }
  }

  // Raycast the pointer: 'pet' over head/ears, 'drag' over the rest, 'none' elsewhere.
  const dragMeshes = [...cat.dragMeshes, ...keyboard.hitMeshes, ...mouseProp.hitMeshes];
  function hitTest(x, y) {
    ndc.set(x / window.innerWidth * 2 - 1, -(y / window.innerHeight) * 2 + 1);
    ray.setFromCamera(ndc, camera);
    if (ray.intersectObjects(cat.petMeshes, false).length) return 'pet';
    if (ray.intersectObjects(dragMeshes.filter(m => m.parent && visibleTree(m)), false).length) return 'drag';
    return 'none';
  }
  function visibleTree(o) { for (; o; o = o.parent) if (!o.visible) return false; return true; }

  // 拍一张: records a few seconds of what is drawn into an animated GIF on a cream background.
  const REC_FPS = 15;
  function capture(t) {
    const r = S.rec;
    if (t - r.last < 1 / REC_FPS - 0.004) return;
    r.last = t;
    r.ctx.fillStyle = '#f6efe0';
    r.ctx.fillRect(0, 0, r.w, r.h);
    r.ctx.drawImage(renderer.domElement, 0, 0, r.w, r.h);
    r.frames.push(r.ctx.getImageData(0, 0, r.w, r.h).data);
    if (t >= r.until) {
      S.rec = null;
      setTimeout(() => {
        const bytes = K.gif.encode(r.frames, r.w, r.h, Math.round(100 / REC_FPS));
        saveFile(`DeskCat-${stamp()}.gif`, bytes, 'image/gif');
        say('咔嚓！', 1.6);
      }, 0);
    }
  }

  const stamp = () => {
    const d = new Date(), p = n => String(n).padStart(2, '0');
    return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
  };

  // Hands a file to the app to save (it goes in Pictures/DeskCat); in a plain browser, downloads it.
  function saveFile(name, bytes, type) {
    if (window.webkit?.messageHandlers?.cat) {
      let bin = '';
      for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
      post({ saveFile: { name, base64: btoa(bin) } });
    } else {
      const a = document.createElement('a');
      a.href = URL.createObjectURL(new Blob([bytes], { type }));
      a.download = name;
      a.click();
    }
  }

  let last = now(), frameTimer = null, frameRAF = null;
  const animationBusy = t => !!(window.DeskCatNintendo?.showController || controllerWasShown ||
    S.musicListening || (S.sleep > 0.01 && S.sleep < 0.99) ||
    (P.lie.x > 0.01 && P.lie.x < 0.99) || !!(S.lying && S.lying.up) || t - S.wakeAt < 2 || t < S.busyUntil || S.rec || bubble || systemBubble || clipboardFeedback);
  function requestFrame(immediate = false) {
    if (frozen !== null || frameRAF !== null) return;
    if (frameTimer !== null) {
      if (!immediate) return;
      clearTimeout(frameTimer);
      frameTimer = null;
    }
    const t = now();
    const fps = animationBusy(t) ? 60 : 15;
    // Idle: avoid waking JavaScript on every display refresh just to discard a frame.
    const delay = immediate || fps === 60 ? 0 : Math.max(0, (1 / fps - (t - last)) * 1000 - 10);
    const queue = () => {
      frameTimer = null;
      frameRAF = requestAnimationFrame(() => { frameRAF = null; loop(); });
    };
    if (delay > 0) frameTimer = setTimeout(queue, delay);
    else queue();
  }
  function loop() {
    if (frozen !== null) return;
    const t = now();
    // Do not double the rendering load on 120 Hz displays.
    if (t - last < 1 / 60 - 0.002) { requestFrame(); return; }
    const dt = Math.min(0.1, t - last);

    last = t;
    S.ticks = (S.ticks || 0) + 1;
    update(t, dt);
    renderer.render(scene, camera);
    reportFeedbackGeometry();
    if (S.rec) capture(t);
    if (S.cursor) {
      const { x, y } = S.cursor;
      // Never raycast a pointer outside the panel; still publish the transition to none.
      const hit = x >= 0 && y >= 0 && x < window.innerWidth && y < window.innerHeight ? hitTest(x, y) : 'none';
      if (hit !== S.hit) {
        S.hit = hit;
        post({ hit });
      }
    }
    requestFrame();
  }

  // Runs a test from the 调节 window, or a check in dev.
  const TESTS = {
    annoy: () => window.cat.annoyNow(),
    curious: () => window.cat.curiousNow(3),
    push: t => {
      wake(t); S.cupFall = null; S.cupBackAt = 0; S.cupV = 0; cup.group.position.copy(cup.home); cup.group.rotation.set(0, 0, 0); opts.cup = true;
      startScene('push', t);
    },
    board: t => { S.lieAt = P.lie.x < 0.05 ? 'board' : S.lieAt; window.cat.sleepNow(); S.sleepPose = 'board'; },
    yawn: t => { S.yawnAt = t; },
    nag: t => { wake(t); S.workStart = Date.now() - TUNING.breakAfter * 60e3 - 1000; S.lastInputWall = Date.now(); },
    nudge: t => { wake(t); startScene('nudge', t); },
    knead: t => { wake(t); window.cat.pet(true, 180); S.petStart = t - TUNING.purrAfter - 1; setTimeout(() => window.cat.pet(false), 5000); },
  };

  const mousePopupKey = { down: false };


  // Persistent scrolling indicator.
  let stableScrollPopup = null;
  let stableScrollKind = null;

  function showMousePopup(kind, label, symbol) {
    deskActivity();
    if (S.musicListening) return;
    if (window.DeskCatNintendo?.showController) return;
    const isScroll =
      /^(?:Pad)?Scroll(?:Up|Down|Left|Right)$/.test(kind);

    if (!isScroll || opts.privacy || opts.role === 'keys') {
      stableScrollPopup = null;
      stableScrollKind = null;
      return createMousePopup(kind, label, symbol);
    }

    const t = now();

    const active =
      stableScrollPopup &&
      popups.includes(stableScrollPopup);

    // Same direction: extend its lifetime only.
    // Never recreate the sprite or restart the animation.
    if (active && stableScrollKind === kind) {
      stableScrollPopup.upAt = t;

      S.pointerDevice = kind.startsWith('Pad')
        ? 'trackpad' : 'mouse';

      S.lastMouse = t;
      S.lastInput = t;
      S.busyUntil = Math.max(S.busyUntil, t + 0.7);

      return;
    }

    // Preserve animation age when changing direction
    // on the same physical device.
    const sameDevice =
      active &&
      stableScrollKind.startsWith('Pad') ===
        kind.startsWith('Pad');

    const previousStart = sameDevice
      ? stableScrollPopup.t0 : null;

    const existing = new Set(popups);

    createMousePopup(kind, label, symbol);

    const fresh = popups.find(p => !existing.has(p));

    stableScrollPopup = fresh || null;
    stableScrollKind = fresh ? kind : null;

    if (fresh) {
      fresh.upAt = t;

      if (previousStart !== null) {
        fresh.t0 = previousStart;
        fresh.sprite.material.opacity = 1;
      }
    }
  }

  function createMousePopup(kind, label, symbol) {
    const isPad = kind.startsWith('Pad');
    S.pointerDevice = isPad ? 'trackpad' : 'mouse';
    if (opts.role === 'keys') return;

    const t = now();
    S.lastMouse = t;
    wake(t);

    if (!isPad && !kind.startsWith('Scroll') && !S.mouseDown) {
      mouseProp.click();
    }

    if (opts.privacy) return;

    for (let i = popups.length - 1; i >= 0; i--) {
      if (popups[i].key === mousePopupKey) {
        scene.remove(popups[i].sprite);
        popups[i].sprite.material.dispose();
        popups.splice(i, 1);
      }
    }

    const { tex, aspect } = K.labelTexture(
      symbol?.fallback || label, 'cap', symbol
    );

    const sprite = new THREE.Sprite(
      new THREE.SpriteMaterial({
        map: tex,
        depthTest: false,
        transparent: true
      })
    );

    sprite.renderOrder = 40;

    const device = isPad && K.trackpadProp
      ? K.trackpadProp : mouseProp;
    device.group.getWorldPosition(sprite.position);
    sprite.position.add(V(0.15, 0.25, 0));

    sprite.userData.base = sprite.position.clone();
    sprite.userData.aspect = aspect;

    scene.add(sprite);

    popups.push({
      key: mousePopupKey,
      sprite,
      t0: t,
      upAt: t
    });

    S.busyUntil = Math.max(S.busyUntil, t + 1);
  }

  function setDictation(on, symbol = null, siri = false, silent = false) {
    for (let i = popups.length - 1; i >= 0; i--) {
      const p = popups[i];
      if (p.dictation || p.code === 'F5') {
        scene.remove(p.sprite);
        p.sprite.material.dispose();
        popups.splice(i, 1);
      }
    }
    const previous = voiceFeedback;
    voiceFeedback = on && !opts.privacy && opts.persist
      ? (siri ? '正在使用 Siri' : '正在听写') : null;
    if (voiceFeedback && voiceFeedback !== previous) {
      showSystemBubble(voiceFeedback, 'voice', true);
      wake(now());
    } else if (!voiceFeedback && previous) {
      if (systemBubble?.family === 'voice') clearSystemBubble();
      if (!silent && !opts.privacy) showSystemBubble(previous === '正在使用 Siri' ? 'Siri 语音输入已结束' : '已停止听写', previous === '正在使用 Siri' ? 'siriEnded' : 'voiceEnded');
    } else if (!voiceFeedback && silent && ['voicePending','siriPending'].includes(systemBubble?.kind)) {
      clearSystemBubble();
    }
  }


  const capsLockVisual = {
    locked: false,
    longHold: false,
    symbol: null
  };

  function renderCapsLockState() {

    const wanted =
      !window.DeskCatNintendo?.showController &&
      !S.musicListening && !opts.privacy &&
      opts.role !== 'mouse' &&
      (
        capsLockVisual.locked ||
        capsLockVisual.longHold
      );

    const pending =
      !capsLockVisual.locked;

    const existing = popups.find(
      p => p.capsLockState
    );

    // Avoid recreating textures or restarting animation
    // when the state has not actually changed.
    if (
      wanted &&
      existing &&
      existing.capsPending === pending
    ) {
      return;
    }

    for (let i = popups.length - 1; i >= 0; i--) {

      const p = popups[i];

      if (!p.capsLockState) continue;

      scene.remove(p.sprite);
      p.sprite.material.dispose();

      popups.splice(i, 1);
    }

    if (!wanted) return;

    const k = keyboard.resolve('CapsLock');

    if (!k) return;

    popup(
      k,
      now(),
      1,
      '⇪',
      capsLockVisual.symbol,
      'CapsLockState'
    );

    const p = popups[popups.length - 1];

    if (p && p.code === 'CapsLockState') {

      p.capsLockState = true;
      p.capsPending = pending;
      p.upAt = null;
    }

    wake(now());
  }

  function setCapsLockState(
    locked,
    longHold = false,
    symbol = null
  ) {

    capsLockVisual.locked = Boolean(locked);
    capsLockVisual.longHold = Boolean(longHold);
    capsLockVisual.symbol = symbol;

    renderCapsLockState();
  }

  window.cat = {
    feedbackSymbols(catalog) { installFeedbackSymbols(catalog); },
    clipboardActivity(message,kind) { showClipboardFeedback(message,kind); },
    spotlightActivity(visible, closed = false) {
      spotlightFeedback = Boolean(visible) && !opts.privacy && opts.persist;
      if (spotlightFeedback) {
        if (!voiceFeedback) showSystemBubble('聚焦搜索', 'spotlight', true);
      } else {
        if (systemBubble?.family === 'spotlight') clearSystemBubble();
        if (closed && !voiceFeedback) showSystemBubble('已关闭聚焦', 'spotlight');
      }
    },
    systemActivity(message, kind, value = null, detail = null) {
      showSystemBubble(message, kind, false, value, detail);
    },

    activityBubble(message, priority = false) {

      enqueueActivityBubble(
        message,
        Boolean(priority)
      );
    },


    capsLockState(
      locked,
      longHold = false,
      symbol = null
    ) {

      setCapsLockState(
        locked,
        longHold,
        symbol
      );
    },


    characterModifiers(
      shift,
      caps,
      chinese = false,
      shortcut = false
    ) {
      shortcutLetterMode = Boolean(shortcut);
      keyboard.setCharacterModifiers(
        shift,
        caps,
        chinese
      );

      S.busyUntil = Math.max(
        S.busyUntil,
        now() + 0.3
      );
    },
    dictation(on, symbol = null, siri = false, silent = false) {
      setDictation(on, symbol, siri, silent);
    },
    clipboardCopy(kind) { clipboardCopy(kind); },
    clipboardPaste() { clipboardPaste(); },
    clipboardClear() { clearClipboardSprite(); },
    pointerDevice(source) {
      S.pointerDevice = source === 'trackpad' ? 'trackpad' : 'mouse';
    },
    mousePopup(kind, label, symbol = null) {
      if (window.DeskCatNintendo?.showController) return;
      showMousePopup(kind, label, symbol);
    },
    key(code, down, symbol = null, systemFunction = false) { key(code, down, symbol, systemFunction); },
    physicalMouseMove(dxMM, dyMM) {
      if (!Number.isFinite(dxMM) || !Number.isFinite(dyMM)) return;
      if (Math.abs(dxMM) + Math.abs(dyMM) > 0) deskActivity();
      if (S.musicListening) return;
      mouseProp.physicalMove(dxMM, dyMM);
      if (S.pointerDevice !== 'mouse') return;
      const t = now();
      S.lastMouse = t;
      S.busyUntil = Math.max(S.busyUntil, t + 0.3);
      wake(t);
    },
    rawTrackpadPosition(x, y, active) {
      if (!K.trackpadProp || !Number.isFinite(x) || !Number.isFinite(y)) return;
      const was = S.rawPadActive;
      S.rawPadActive = !!active;
      S.rawPadSeen = true;
      if (S.musicListening) return;
      if (!active) { if (was) { S.lastMouse = now() - 1.4; deskActivity(); } return; }
      const oldX = K.trackpadProp.offset.x, oldZ = K.trackpadProp.offset.z;
      K.trackpadProp.setContact(x, y);
      if (S.pointerDevice !== 'trackpad') return;
      const t = now();
      if (!was || Math.abs(oldX - K.trackpadProp.offset.x) + Math.abs(oldZ - K.trackpadProp.offset.z) > 0.003) {
        S.lastMouse = t;
        S.busyUntil = Math.max(S.busyUntil, t + 0.3);
        noteInput('mouse');
        wake(t);
      }
    },
    mouseMove(dx, dy, nativePhysical = false) {
      const t = now();
      if (Math.abs(dx) + Math.abs(dy) === 0) return;
      deskActivity(t);
      if (Math.abs(dx) + Math.abs(dy) < 0.5) return;
      if (S.musicListening) { noteInput('mouse'); return; }
      S.lastMouse = t;
      // Distance travelled, for the pointer speed that makes the cat curious.
      S.moves.push([t, Math.hypot(dx, dy)]);
      if (!nativePhysical && S.pointerDevice === 'trackpad' && K.trackpadProp) {
        const offset = K.trackpadProp.offset;
        offset.x = clamp(offset.x - dx * 0.002, -0.18, 0.18);
        offset.z = clamp(offset.z + dy * 0.002, -0.13, 0.13);
      } else if (!nativePhysical) {
        mouseProp.kick.x = clamp(mouseProp.kick.x - dx * 0.004, -0.16, 0.16);
        mouseProp.kick.z = clamp(mouseProp.kick.z - dy * 0.004, -0.12, 0.12);
      }
      noteInput('mouse');
      wake(t);
    },
    mouseButton(down) {
      const t = now();
      S.deskMouseDown = !!down;
      deskActivity(t);
      if (S.musicListening) { if (down) noteInput('mouse'); return; }
      S.mouseDown = down && opts.role !== 'keys';
      S.lastMouse = t;
      if (S.mouseDown && S.pointerDevice !== 'trackpad') {
        mouseProp.click();
      }
      if (down) noteInput('mouse');
      wake(t);
    },
    // Canvas CSS pixels; may lie outside the canvas so the eyes keep following the pointer.
    cursor(x, y) {
      if (!S.cursor || Math.abs(S.cursor.x - x) + Math.abs(S.cursor.y - y) > 3) S.cursorSeen = now();
      S.cursor = { x, y };
      S.busyUntil = Math.max(S.busyUntil, now() + 0.6);
    },
    // Called again while held as the pointer moves (the download page does), so only a fresh
    // press counts as one.
    pet(down, x) {
      const t = now();
      const pressed = down && !S.petting;
      S.petting = down;
      S.petStart = down ? (S.petStart < 0 ? t : S.petStart) : -1;
      if (!down) return;
      S.petUntil = t + 0.9;
      const hs = screen(cat.head.getWorldPosition(tmp2), V());
      S.petX = (x - hs.x) / 120;
      if (!pressed) { wake(t); return; }
      life.add('pets');
      noteInput('pet');
      // Two quick presses on the head are a slow blink at it; it may blink back.
      if (t - S.lastPetDown < 0.45) S.blinkAskAt = t + 1.0;
      S.lastPetDown = t;
      if (S.nag) endNag('snooze', t);
      wake(t);
    },
    musicTempo(bpm, beat = false) {
      if (!Number.isFinite(bpm) || bpm < 40 || bpm > 220) return;
      const t = now(), phase = beatPhase(t);
      // Retain phase when the tempo changes. Correct gradually toward the closest beat.
      S.musicPhase = beat ? phase + 0.45 * (Math.round(phase) - phase) : phase;
      S.musicPhaseAt = t; S.musicBPM = bpm;
    },
    musicEnterNow() {
      if (opts.privacy) return;
      S.musicPlaying = true;
      S.musicForcedUntil = now() + 0.8;
      updateMusicPose(now());
    },
    musicIdle(seconds, held, menuInput = false) {
      const t = now();
      if (!Number.isFinite(seconds)) return;
      S.nativeMusicIdle = Math.max(0, seconds);
      S.nativeMusicHeld = Boolean(held);
      S.nativeMusicAt = t;
      if (!menuInput && (held || seconds < 0.35)) {
        S.lastDeskInput = t;
        if (t >= S.musicForcedUntil || held) S.musicForcedUntil = -100;
      }
      updateMusicPose(t);
    },
    musicPlaying(on, locked = false) {
      const playing = Boolean(on) && !opts.privacy;
      const modeChanged = S.musicLocked !== Boolean(locked);
      S.musicLocked = Boolean(locked);
      if (S.musicPlaying === playing && !modeChanged) return;
      S.musicPlaying = playing;
      if (!playing) {
        S.musicForcedUntil = -100;
        setListening(false);
        S.lastInput = now();
      } else { updateMusicPose(now()); }
      S.busyUntil = Math.max(S.busyUntil, now() + 1);
    },
    options(o) {
      const wasPomo = opts.pomodoro;
      Object.assign(opts, o);

      if (opts.privacy) {

        activityBubbleQueue.length = 0;
        clearClipboardFeedback();
        voiceFeedback = null;
        spotlightFeedback = false;
        clearSystemBubble();

        if (bubble?.activity) {

          clearSpeechBubble();
        }
      }

      renderCapsLockState();
      if (opts.privacy) {
        clearClipboardSprite();
        setDictation(false);
      }
      // `tune` holds only the settings that differ from the defaults, so start from those.
      if (o.tune) {
        for (const g of TUNING_SCHEMA) for (const it of g.items) TUNING[it.key] = it.key in o.tune ? o.tune[it.key] : it.def;
      }
      cat.setLook(Object.fromEntries(Object.entries(o).filter(([k]) => k in cat.look)));
      if (opts.privacy) { S.musicPlaying = false; S.musicForcedUntil = -100; setListening(false); }
      applyDeskVisibility();
      life.setPersist(opts.persist);
      if (opts.pomodoro && !wasPomo) S.pomo = { phase: 'focus', until: Date.now() + TUNING.pomoFocus * 60e3 };
      if (!opts.pomodoro) S.pomo = null;
      applyOutfit();
      S.busyUntil = now() + 1;
    },
    // What the app saved last time (see life.js).
    memory(saved) {
      const m = life.load(saved);
      const away = Date.now() - m.lastSeen;
      // Back after days away it sulks a while; after some hours it says hello.
      if (away > 2 * 86400e3) { S.sulkUntil = now() + 40; S.sulkPet = 0; setTimeout(() => say('哼', 2), 1200); }
      else if (away > 3 * 3600e3) S.greetPending = true;
      applyOutfit();
    },
    // Asks for the memory to be saved now (the 今日小结 window wants it fresh).
    saveMemory() { life.tick(true); },
    archiveMemory() { life.tick(true); return life.mem; },
    restoreArchiveMemory(saved) { return life.mergeArchive(saved); },
    // A transparent PNG of the cat as it is right now, for the 今日小结 card.
    portrait() {
      renderer.render(scene, camera);
      post({ portrait: renderer.domElement.toDataURL('image/png') });
    },
    record(seconds = 3) {
      if (S.rec) return;
      const w = Math.round(window.innerWidth), h = Math.round(window.innerHeight);
      const c = document.createElement('canvas');
      c.width = w; c.height = h;
      S.rec = { until: now() + seconds, frames: [], last: -1, w, h, ctx: c.getContext('2d', { willReadFrequently: true }) };
      S.busyUntil = now() + seconds + 1;
    },
    // The other cat: where its head is in this page's pixels, or null when it is gone.
    friend(x, y) { S.friend = x === null || x === undefined ? null : { x, y }; },
    // Something the other cat did to this one.
    friendEvent(kind) {
      const t = now();
      if (S.asleep) return;
      if (kind === 'swat') {
        P.flinch.kick(6);
        P.squash.kick(0.4);
        // Half the time it swats back.
        if (Math.random() < 0.5 && !S.scene && S.friend) setTimeout(() => { if (!S.scene) swatFriend(now()); }, 700);
      } else if (kind === 'blink' && Math.random() < 0.7) {
        setTimeout(() => { S.act = { kind: 'slowBlink', t0: now(), dur: 1.6, side: 1 }; }, 600);
      }
      S.busyUntil = Math.max(S.busyUntil, t + 2);
    },
    test(name) { const run = TESTS[name]; if (run) { run(now()); S.busyUntil = now() + 3; } },
    sleepNow() { S.asleep = true; S.lastInput = now() - opts.sleepAfter; },
    // Makes the cat cross right away (for checking the tail thump).
    annoyNow() { poke(1, now(), true); S.busyUntil = now() + 3; },
    // Makes the cat curious for a few seconds (the 调节 window's 试试 button).
    curiousNow(seconds = 3) { const t = now(); S.curiousUntil = t + seconds; S.busyUntil = t + seconds + 1; wake(t); },
    reset() {
      S.deskKeys.clear(); S.deskMouseDown = false; S.musicForcedUntil = -100; deskActivity();
      S.mouseDown = false; S.rawPadActive = false; S.lastMouse = -100; S.lastKey = -100; S.petting = false; S.petUntil = 0;
      S.asleep = false; S.sleep = 0; S.lastInput = now(); S.busyUntil = now() + 2;
      S.strokes = []; S.excite = 0; S.act = null; S.nextAct = now() + 4;
      S.annoy = 0; S.cross = false; S.petStart = -1; S.thumpLift = 0;
      S.moves = []; S.mouseSpeed = 0; S.curiousUntil = -100;
      S.scene = null; S.yawn = null; S.yawnAt = 0; S.stretchUntil = 0; S.sleepPose = 'loaf';
      S.purr = 0; S.blinkAskAt = 0; S.nag = null; S.sulkUntil = 0; S.cupFall = null; S.cupBackAt = 0; S.cupV = 0;
      S.workStart = Date.now(); S.keysQuietSince = now();
      if (S.clip) { scene.remove(S.clip.sprite); S.clip = null; }
      clearSpeechBubble();
      clearClipboardFeedback();
      voiceFeedback = null;
      spotlightFeedback = false;
      clearSystemBubble();
      cup.group.position.copy(cup.home); cup.group.rotation.set(0, 0, 0);
      P.cross.set(0); P.desk.set(0); P.curious.set(0); P.lie.set(0); P.tailLie.set(0); S.stop = null; S.play = null; S.nextPlay = 0; P.melt.set(0); P.doze.set(0); S.lying = null; S.dream = null; P.purr.set(0); P.flinch.set(0);
      for (const fx of [...effects, ...zs, ...popups]) scene.remove(fx.sprite);
      effects.length = 0;
      zs.length = 0;
      popups.length = 0;
      keyboard.releaseAll();

      renderCapsLockState();
      for (const k of ['padLean', 'shift', 'hunch', 'squash', 'yaw', 'roll', 'gazeX', 'gazeY', 'ears', 'hunt']) P[k].set(0);
      P.pitch.set(-0.28);
      for (const p of Object.values(paws)) { p.key = null; p.down = false; p.t0 = -100; }
      Object.assign(tailTap, { key: null, t0: -100, down: false, landAt: -100, reach: 0, hover: 0.12 });
    },
    hitTest,
    state: S,
  };

  // Native input can wake an idle render immediately. Keep a single pending frame.
  for (const name of Object.keys(window.cat)) {
    const handler = window.cat[name];
    if (typeof handler !== 'function' || name === 'hitTest') continue;
    window.cat[name] = function (...args) {
      const result = handler.apply(this, args);
      if (animationBusy(now())) requestFrame(true);
      return result;
    };
  }

  // Holiday outfit from today's date, unless switched off (`festival: false`) or forced (`outfit`).
  function applyOutfit() {
    const kind = opts.outfit && opts.outfit !== 'none' ? opts.outfit : opts.festival && opts.outfit !== 'none' ? life.festival() : null;
    if (cat.outfit.kind !== kind) cat.setOutfit(kind);
  }
  setInterval(applyOutfit, 60e3);

  if (K.dev) {
    window.cat.freeze = () => { frozen = performance.now() / 1000; last = frozen; };
    window.cat.step = seconds => {
      for (let i = 0; i < Math.round(seconds * 60); i++) {
        frozen += 1 / 60; update(frozen, 1 / 60); last = frozen;
        if (S.rec) { renderer.render(scene, camera); capture(frozen); }
      }
      renderer.render(scene, camera);
      if (S.cursor) S.hit = hitTest(S.cursor.x, S.cursor.y);
      return 1;
    };
  }

  if (K.dev) {
    window.addEventListener('keydown', e => {
      shortcutLetterMode =
        e.ctrlKey || e.altKey || e.metaKey;
      keyboard.setCharacterModifiers(
        e.shiftKey,
        e.getModifierState('CapsLock')
      );

      if (!e.repeat) key(e.code, true);
    });
    window.addEventListener('keyup', e => {
      shortcutLetterMode =
        e.ctrlKey || e.altKey || e.metaKey;
      keyboard.setCharacterModifiers(
        e.shiftKey,
        e.getModifierState('CapsLock')
      );

      key(e.code, false);
    });
  }
  if (K.devPointer) {
    window.addEventListener('mousemove', e => { window.cat.cursor(e.clientX, e.clientY); window.cat.mouseMove(e.movementX, e.movementY); });
    window.addEventListener('mousedown', e => hitTest(e.clientX, e.clientY) === 'pet' ? window.cat.pet(true, e.clientX) : window.cat.mouseButton(true));
    window.addEventListener('mouseup', () => { window.cat.pet(false); window.cat.mouseButton(false); });
  }
  loop();
})();
