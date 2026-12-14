// Runs in the page's own world: Media Session handlers and detached Audio (Spotify) can only be
// seen from there. The page can post to its channel too, so the app doesn't take an iframe's word
// alone. Reports on media changes or when WebKit starts or stops hearing the page, never on a timer.
(() => {
  const key = Symbol.for('lithium.nowPlaying');
  if (globalThis[key]) return;
  // Taken now, before the page can replace them.
  const channel = globalThis.webkit?.messageHandlers?.lithiumNowPlaying;
  if (!channel) return;
  const post = channel.postMessage.bind(channel);
  let frame = Math.random().toString(36).slice(2);
  const send = (media) => post({ frame, media });
  // A page that wraps its timers (or breaks them) would delay or lose a report.
  const later = setTimeout.bind(globalThis);
  const cancel = clearTimeout.bind(globalThis);
  const session = navigator.mediaSession;
  const handlers = {};
  // A page may remove its video without resetting Media Session. Keep the clock for a
  // player it reuses, without retaining a discarded video or its detached DOM subtree.
  let position = null;
  // null means the clock has no owner yet. A collected owner returns undefined, so the
  // next track can't inherit that clock as if it were set before the first play.
  const positionOwner = () => position?.media && position.media.deref();
  // Drawn small here, so the app never fetches what the page names.
  let art = { src: null, data: null };
  let active = null;
  // Each media seen playing, the first started first.
  const playing = new Set();
  let reported = null;
  let reportedAt = 0;
  let positionOnly = false;
  let restored = false;
  let timer = 0;
  let navTimer = 0;
  // 'heard' or 'silent', as the app tells it, for a frame that never played a media element.
  let sound = null;
  let hadMedia = false;
  // Which sound a report is about, so the app tells a second ping from the first one played on: each
  // media element its own, Web Audio a new one each time WebKit starts hearing the page.
  let sources = 0;
  const ids = new WeakMap();
  const source = (media) => { if (!ids.has(media)) ids.set(media, ++sources); return ids.get(media); };
  let heard = 0;

  const isAudible = (media) => !media.muted && media.volume > 0;
  const isPlaying = (media) => !!media && !media.paused && !media.ended;
  const isRunning = (media) => media === null ? sound === 'heard' : isPlaying(media);

  const positionNow = () => position.time + (position.running ? (performance.now() - position.at) / 1000 * position.rate : 0);
  const anchor = () => {
    if (position) position = { ...position, time: positionNow(), at: performance.now(), running: isRunning(positionOwner()) };
  };

  const report = () => {
    timer = 0;
    const media = active;
    if (!media && (hadMedia || !sound)) {
      if (reported) send(null);
      reported = null;
      restored = false;
      return;
    }
    const metadata = session?.metadata;
    const paused = !isRunning(media);
    // A page that sets the position knows it better than its media element (a streamed
    // element's time and duration may span several tracks).
    const own = positionOwner() === media;
    const time = own ? positionNow() : media?.currentTime ?? 0;
    const duration = own ? position.duration : media?.duration;
    // The page can replace what drawing the picture uses: without it, the player still shows the media.
    let picture = null;
    try { picture = draw(artwork(metadata?.artwork)); } catch {}
    const next = {
      title: metadata?.title || null,
      artist: metadata?.artist || null,
      artwork: picture,
      paused,
      // Muted while it plays, it keeps its own card but takes no player from another tab.
      audible: media ? isAudible(media) : true,
      time: Number.isFinite(time) ? time : 0,
      duration: Number.isFinite(duration) && duration > 0 ? duration : null,
      live: duration === Infinity,
      source: media ? source(media) : heard,
      rate: own ? position.rate : media?.playbackRate || 1,
      previous: !!handlers.previoustrack || !!youTubeButton('prev'),
      next: !!handlers.nexttrack || !!youTubeButton('next'),
      restored,
    };
    // The sidebar advances its own clock. Compare against the last report actually sent so
    // small errors cannot accumulate. Never suppress a media event or a reply to WebKit.
    const now = performance.now();
    if (positionOnly && reported && own && !paused && duration > 0) {
      const predicted = reported.time + (now - reportedAt) / 1000 * reported.rate;
      if (Math.abs(next.time - predicted) < 0.25
        && Object.keys(next).every(key => key === 'time' || next[key] === reported[key])) return;
    }
    send(next);
    reported = next;
    reportedAt = now;
    restored = false;
  };

  const schedule = (onlyPosition = false) => {
    positionOnly = onlyPosition && (!timer || positionOnly);
    timer ||= later(report, 100);
  };

  // The smallest picture still sharp at the player's size, else the largest there is.
  const artwork = (images) => {
    const sized = [...(images ?? [])].map((image) => {
      const sizes = String(image.sizes ?? '').split(/\s+/).map((size) => parseInt(size, 10) || 0);
      try {
        const url = new URL(image.src, location.href);
        return /^(https?|data|blob):$/.test(url.protocol) ? { url: url.href, size: Math.max(0, ...sizes) } : null;
      } catch { return null; }
    }).filter(Boolean).sort((a, b) => a.size - b.size);
    return (sized.find((image) => image.size >= 96) ?? sized.at(-1))?.url ?? null;
  };

  // Loaded by the page, under its content blocking and without credentials. Without CORS the
  // player shows the tab's icon.
  const draw = (src) => {
    if (src === art.src) return art.data;
    art = { src, data: null };
    if (!src) return null;
    const image = new Image();
    image.crossOrigin = 'anonymous';
    image.onload = () => {
      const side = Math.min(image.naturalWidth, image.naturalHeight);
      if (art.src !== src || !side) return;
      try {
        const canvas = document.createElement('canvas');
        canvas.width = canvas.height = 96;
        canvas.getContext('2d').drawImage(image, (image.naturalWidth - side) / 2, (image.naturalHeight - side) / 2, side, side, 0, 0, 96, 96);
        const data = canvas.toDataURL('image/jpeg', 0.85);
        if (data.length > 64 * 1024) return;
        art.data = data;
        schedule();
      } catch {}
    };
    image.src = src;
    return null;
  };

  const youTubeButton = (which) => {
    if (!/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) return null;
    const button = document.querySelector(`.ytp-${which}-button`);
    return button && button.offsetParent && button.getAttribute('aria-disabled') !== 'true' ? button : null;
  };

  // Media taken out of the document are paused by WebKit but kept loaded, and Play would sound from
  // nothing on screen. A sound never in it (Spotify) stays.
  const attached = new WeakSet();
  const isGone = (media) => attached.has(media) && !media.isConnected && media.paused;
  // A video hidden in the DOM (YouTube SPA navigation leaving /watch) keeps `isConnected` true even
  // though its player is gone; audio elements are legitimately unrendered, so only attached videos count.
  const isHiddenVideo = (media) => {
    if (!media || media.localName !== 'video' || !attached.has(media)) return false;
    if (!media.isConnected || media.hidden) return true;
    const rect = media.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) return true;
    const style = getComputedStyle(media);
    return style.display === 'none' || style.visibility === 'hidden';
  };
  const dropIfInactive = () => {
    navTimer = 0;
    if (!active || !active.paused) return;
    if (isGone(active) || isHiddenVideo(active) || active.readyState === 0) {
      const before = active;
      active = null;
      follow(before, null);
    }
  };
  // Sees a media removed already paused, which fires no event.
  const removals = new MutationObserver(() => {
    if (isGone(active)) follow(active, null);
  });

  // Follows the media heard playing: the one followed while it plays, else the last started. With
  // none, the one followed stays, paused or muted.
  const follow = (before, media) => {
    for (const each of playing) if (!isPlaying(each)) playing.delete(each);
    const audible = [...playing].filter(isAudible);
    const kept = isGone(active) ? null : active;
    active = audible.includes(kept) ? kept : audible.at(-1) ?? kept;
    if (position && !position.media && active) position.media = new WeakRef(active);
    anchor();
    if (media !== active && active === before) return;
    hadMedia ||= !!active;
    if (active !== before) {
      removals.disconnect();
      if (active && attached.has(active)) {
        removals.observe(document, { childList: true, subtree: true });
        // The document's subtree stops at shadow roots: one in the root that holds the media.
        removals.observe(active.getRootNode(), { childList: true, subtree: true });
      }
    }
    schedule();
  };

  const watched = new WeakSet();
  const onMedia = (event) => {
    const media = event.target;
    if (media.isConnected) attached.add(media);
    // Rewound or given another file, it plays another sound (a second ping); a loop plays on the same.
    if (event.type === 'seeked' && !media.loop || event.type === 'emptied') ids.delete(media);
    // Playlists reuse the element. The old file's position must not override the next one's clock.
    if (event.type === 'emptied' && positionOwner() === media) position = null;
    if (isPlaying(media)) playing.add(media);
    // Native playback (media keys, PiP, native controls) bypasses prototype.play(); end any stale hold.
    if (event.type === 'playing' && held && isPlaying(media)) {
      playAgain();
      post({ frame, released: true });
    }
    const before = active;
    if (media === active && event.type === 'emptied' && (!media.currentSrc || (media.paused && media.readyState === 0))) active = null;
    follow(before, media);
  };
  const watch = (media) => {
    if (!(media instanceof HTMLMediaElement) || watched.has(media)) return;
    watched.add(media);
    for (const type of ['play', 'playing', 'pause', 'ended', 'emptied', 'loadedmetadata', 'durationchange', 'seeked', 'ratechange', 'volumechange']) {
      media.addEventListener(type, onMedia);
    }
  };

  // Detached media are seen only through play(). A media event stops at its shadow root, which
  // gets a listener of its own. Capture `playing` too for elements that started before watch ran.
  const onPlay = (event) => {
    if (watched.has(event.target)) return;
    watch(event.target);
    onMedia(event);
  };
  addEventListener('play', onPlay, true);
  addEventListener('playing', onPlay, true);
  const attachShadow = Element.prototype.attachShadow;
  Element.prototype.attachShadow = function () {
    const root = attachShadow.apply(this, arguments);
    root.addEventListener('play', onPlay, true);
    root.addEventListener('playing', onPlay, true);
    return root;
  };
  // Only called when WebKit hears audio while `active` is absent or paused (e.g. declarative Shadow DOM).
  const findPlaying = (root = document) => {
    for (const el of root.querySelectorAll('video, audio')) {
      if (isPlaying(el) && isAudible(el)) return el;
    }
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
    let node;
    while ((node = walker.nextNode())) {
      if (node.shadowRoot) {
        const found = findPlaying(node.shadowRoot);
        if (found) return found;
      }
    }
    return null;
  };
  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () {
    // Held (`hold`), played on its own it would take the sound back from the tab that took it.
    if (held) return Promise.reject(new DOMException('Paused for another tab', 'NotAllowedError'));
    watch(this);
    return play.apply(this, arguments);
  };

  if (session) {
    const proto = Object.getPrototypeOf(session);
    const setActionHandler = proto.setActionHandler;
    proto.setActionHandler = function (action, handler) {
      handlers[action] = typeof handler === 'function' ? handler : null;
      schedule();
      // WebKit calls it itself for a media key, AirPods or Control Center: played again, no longer held.
      const page = handlers[action];
      if (action === 'play' && page) {
        return setActionHandler.call(this, action, function () { playAgain(); return page.apply(this, arguments); });
      }
      return setActionHandler.apply(this, arguments);
    };
    const setPositionState = proto.setPositionState;
    // Kept only once WebKit took it: it throws on a position past the end or a negative one.
    proto.setPositionState = function (state) {
      const result = setPositionState.apply(this, arguments);
      position = state && Number.isFinite(state.position)
        ? { time: state.position, duration: state.duration, rate: state.playbackRate || 1, at: performance.now(), running: isRunning(active), media: active && new WeakRef(active) }
        : null;
      schedule(true);
      return result;
    };
    for (const name of ['metadata', 'playbackState']) {
      const property = Object.getOwnPropertyDescriptor(proto, name);
      if (!property?.set) continue;
      Object.defineProperty(proto, name, {
        ...property,
        set(value) {
          property.set.call(this, value);
          // A site explicitly ending its session while media is paused (YouTube/Spotify closing its
          // player) clears the stale paused card.
          if (name === 'playbackState' && value === 'none' && active?.paused) {
            const before = active;
            active = null;
            follow(before, null);
            return;
          }
          schedule();
        },
      });
    }
  }

  // Coming back from the back-forward cache puts it back paused, if no other tab holds the player.
  addEventListener('pagehide', () => {
    cancel(timer);
    cancel(navTimer);
    timer = navTimer = 0;
    if (reported) send(null);
    reported = null;
    sound = null;
  });
  addEventListener('pageshow', (event) => {
    if (!event.persisted || !(active?.readyState >= HTMLMediaElement.HAVE_METADATA)) return;
    // Rotate frame id so BFCache restores are distinguished from stale messages of the outgoing document.
    frame = Math.random().toString(36).slice(2);
    restored = true;
    schedule();
  });

  // Paused for another tab's sound: WebKit then suspends the page's Web Audio, which a player may
  // resume on its own, unaware why it stopped. Kept suspended until the page is played again.
  let held = false;
  const listen = addEventListener.bind(globalThis);
  const unlisten = removeEventListener.bind(globalThis);
  // The tab's other frames held with it are freed too (`free`): a page's button may drive its iframe's player.
  const release = (event) => {
    if (!event.isTrusted) return;
    hold(false);
    post({ frame, released: true });
  };
  // Each context the page tried to resume while held, with its own resume: it won't ask again.
  const refused = new Map();
  // Kept through a second hold: a context still suspended won't ask again.
  const hold = (on) => {
    held = on;
    for (const type of ['pointerdown', 'keydown']) (on ? listen : unlisten)(type, release, true);
  };
  // Played again (the app, a media key): the page's refused resumes go through. A click leaves them to the page.
  const playAgain = () => {
    hold(false);
    for (const [context, resume] of refused) resume.call(context).catch(() => {});
    refused.clear();
  };
  // Track live Web Audio contexts weakly so a running context can override an old paused media
  // element when WebKit hears audio, without overriding speaker-state lag when no context runs.
  const audioContexts = new Set();
  const trackContext = (ctx) => {
    if (!ctx || typeof ctx.state !== 'string') return;
    for (const ref of audioContexts) {
      const existing = ref.deref();
      if (!existing || existing.state === 'closed') audioContexts.delete(ref);
      else if (existing === ctx) return;
    }
    audioContexts.add(new WeakRef(ctx));
  };
  const hasRunningWebAudio = () => {
    for (const ref of audioContexts) {
      const ctx = ref.deref();
      if (!ctx || ctx.state === 'closed') { audioContexts.delete(ref); continue; }
      if (ctx.state === 'running') return true;
    }
    return false;
  };
  for (const proto of new Set([globalThis.AudioContext?.prototype, globalThis.webkitAudioContext?.prototype])) {
    const resume = proto?.resume;
    if (resume) {
      proto.resume = function () {
        trackContext(this);
        if (!held) return resume.apply(this, arguments);
        refused.set(this, resume);
        return Promise.resolve();
      };
    }
  }
  // WebKit tells only the page what it hears, so an iframe's Web Audio is never reported: the app
  // is told of it once, to hold it too. Any sound it makes goes to its destination.
  const audio = globalThis.BaseAudioContext?.prototype;
  const destination = audio && Object.getOwnPropertyDescriptor(audio, 'destination');
  if (destination?.get) {
    let told = false;
    Object.defineProperty(audio, 'destination', {
      ...destination,
      get() {
        trackContext(this);
        if (globalThis !== globalThis.top && !told) {
          post({ frame, audio: true });
          told = true;
        }
        return destination.get.call(this);
      },
    });
  }

  const call = (action) => {
    const handler = handlers[action];
    if (!handler) return false;
    try { handler({ action }); return true; } catch { return false; }
  };

  // The media's own events report the outcome: a page that pauses later would still say it plays
  // if asked right away.
  Object.defineProperty(globalThis, key, {
    value: (command) => {
      switch (command) {
        // Asked of the page first: a pause it hasn't made yet would otherwise win over the play.
        case 'play': playAgain(); if (!call('play')) active?.play().catch(() => {}); break;
        case 'pause': if (!call('pause')) active?.pause(); break;
        case 'hush': hold(true); if (!call('pause')) active?.pause(); break;
        // Its tab played again from the app: an iframe held with it, which is not the one that plays.
        case 'release': playAgain(); break;
        // Clicked in another frame of its tab: may play again, its Web Audio still left to the page.
        case 'free': hold(false); break;
        case 'previous': if (!call('previoustrack')) youTubeButton('prev')?.click(); break;
        case 'next': if (!call('nexttrack')) youTubeButton('next')?.click(); break;
        // WebKit started or stopped hearing the page.
        case 'heard': case 'silent':
          if (sound || command === 'heard') sound = command;
          if (command === 'heard') {
            heard = ++sources;
            if (!isPlaying(active)) {
              const live = findPlaying();
              if (live) {
                if (live.isConnected) attached.add(live);
                watch(live);
                playing.add(live);
                const before = active;
                active = live;
                follow(before, live);
                return;
              }
              if (active && hasRunningWebAudio()) {
                const before = active;
                active = null;
                hadMedia = false;
                follow(before, null);
                return;
              }
            }
          }
          anchor();
          schedule();
          break;
        // Same-document (SPA) navigation: re-check after the site finishes hiding/pausing its player.
        case 'navigated':
          cancel(navTimer);
          dropIfInactive();
          if (active) navTimer = later(dropIfInactive, 250);
          break;
      }
    },
  });
})();
