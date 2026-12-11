// Run before an extension's background (ExtensionCompatibility). Chrome Web Store builds use
// Chrome APIs WebKit doesn't have yet without checking for them: 1Password's background stopped at
// chrome.notifications.onClicked. These are inert stand-ins, added only where missing, so WebKit's
// own APIs win once it has them.

(() => {
  const event = () => ({ addListener() {}, removeListener() {}, hasListener() { return false; }, hasListeners() { return false; } });
  // Chrome's functions take a callback or return a promise.
  const answer = (value) => (...args) => {
    const callback = args.findLast((arg) => typeof arg === 'function');
    if (!callback) return Promise.resolve(value);
    setTimeout(() => callback(value));
  };

  // WebKit makes a namespace's object again once nothing holds it, without what was added to it.
  const held = [];
  const fill = (object, members) => {
    if (!object) return;
    held.push(object);
    for (const [key, value] of Object.entries(members)) {
      if (object[key] === undefined) Object.defineProperty(object, key, { value, configurable: true, writable: true });
    }
  };

  // A `types.ChromeSetting` the extension can set, which changes nothing.
  const setting = (value) => ({
    get: answer({ value, levelOfControl: 'controllable_by_this_extension' }), set: answer(undefined), clear: answer(undefined), onChange: event(),
  });
  // Chrome has these only for an extension that asks for them.
  const byPermission = {
    notifications: () => ({
      onClicked: event(), onButtonClicked: event(), onClosed: event(), onPermissionLevelChanged: event(), onShowSettings: event(),
      create: answer(''), update: answer(false), clear: answer(false), getAll: answer({}), getPermissionLevel: answer('denied'),
    }),
    privacy: () => ({
      services: { passwordSavingEnabled: setting(false), autofillAddressEnabled: setting(false), autofillCreditCardEnabled: setting(false) },
      network: { networkPredictionEnabled: setting(false), webRTCIPHandlingPolicy: setting('default') },
      websites: { thirdPartyCookiesAllowed: setting(false), hyperlinkAuditingEnabled: setting(false), doNotTrackEnabled: setting(false) },
    }),
    // Lithium tells `locked` and `active` through a port (Extensions.listenForIdle); `idle` is never
    // told. Without native messaging the state stays `active`.
    idle: (api) => {
      const listeners = new Set();
      let state = 'active';
      let connected;
      const connect = () => connected ??= new Promise((resolve) => {
        let port;
        try { port = api.runtime.connectNative('lithium.idle'); } catch { return resolve(); }
        port.onMessage.addListener((message) => {
          if (typeof message?.state !== 'string') return;
          const changed = message.state !== state;
          state = message.state;
          resolve();
          if (changed) for (const listener of [...listeners]) listener(state);
        });
        port.onDisconnect.addListener(() => {
          connected = undefined;
          resolve();
        });
      });
      return {
        onStateChanged: {
          addListener(listener) { listeners.add(listener); connect(); },
          removeListener(listener) { listeners.delete(listener); },
          hasListener(listener) { return listeners.has(listener); },
          hasListeners() { return listeners.size > 0; },
        },
        queryState: (...args) => {
          const result = connect().then(() => state);
          const callback = args.findLast((arg) => typeof arg === 'function');
          if (!callback) return result;
          result.then(callback);
        },
        setDetectionInterval() {}, getAutoLockDelay: answer(0),
      };
    },
    management: (api) => {
      const manifest = api.runtime.getManifest();
      const self = { id: api.runtime.id, name: manifest.name, shortName: manifest.short_name ?? manifest.name, version: manifest.version, enabled: true, type: 'extension', installType: 'normal', mayDisable: true };
      return { onInstalled: event(), onUninstalled: event(), onEnabled: event(), onDisabled: event(), getSelf: answer(self), getAll: answer([self]) };
    },
    sidePanel: () => ({
      open: answer(undefined), setOptions: answer(undefined), getOptions: answer({ enabled: false }),
      setPanelBehavior: answer(undefined), getPanelBehavior: answer({ openPanelOnActionClick: false }),
    }),
    offscreen: () => ({
      createDocument: answer(undefined), closeDocument: answer(undefined), hasDocument: answer(false),
      Reason: { TESTING: 'TESTING', AUDIO_PLAYBACK: 'AUDIO_PLAYBACK', IFRAME_SCRIPTING: 'IFRAME_SCRIPTING', DOM_SCRAPING: 'DOM_SCRAPING', BLOBS: 'BLOBS', DOM_PARSER: 'DOM_PARSER', USER_MEDIA: 'USER_MEDIA', DISPLAY_MEDIA: 'DISPLAY_MEDIA', WEB_RTC: 'WEB_RTC', CLIPBOARD: 'CLIPBOARD', LOCAL_STORAGE: 'LOCAL_STORAGE', WORKERS: 'WORKERS', BATTERY_STATUS: 'BATTERY_STATUS', MATCH_MEDIA: 'MATCH_MEDIA', GEOLOCATION: 'GEOLOCATION' },
    }),
    browsingData: () => ({
      settings: answer({ options: {}, dataToRemove: {}, dataRemovalPermitted: {} }),
      remove: answer(undefined), removeCache: answer(undefined), removeCookies: answer(undefined),
      removeDownloads: answer(undefined), removeFormData: answer(undefined), removeHistory: answer(undefined),
      removeLocalStorage: answer(undefined), removePasswords: answer(undefined),
    }),
    fontSettings: () => ({
      getFontList: answer([]), getFont: answer({ fontId: '', levelOfControl: 'not_controllable' }),
      setFont: answer(undefined), clearFont: answer(undefined), onFontChanged: event(),
      getDefaultFontSize: answer({ pixelSize: 16, levelOfControl: 'not_controllable' }),
      getDefaultFixedFontSize: answer({ pixelSize: 13, levelOfControl: 'not_controllable' }),
      getMinimumFontSize: answer({ pixelSize: 0, levelOfControl: 'not_controllable' }),
    }),
    sessions: () => ({
      MAX_SESSION_RESULTS: 25, getRecentlyClosed: answer([]), getDevices: answer([]),
      restore: answer(undefined), onChanged: event(),
    }),
    tabGroups: () => ({
      TAB_GROUP_ID_NONE: -1,
      Color: { GREY: 'grey', BLUE: 'blue', RED: 'red', YELLOW: 'yellow', GREEN: 'green', PINK: 'pink', PURPLE: 'purple', CYAN: 'cyan', ORANGE: 'orange' },
      get: answer(undefined), query: answer([]), update: answer(undefined), move: answer(undefined),
      onCreated: event(), onUpdated: event(), onMoved: event(), onRemoved: event(),
    }),
    power: () => ({ requestKeepAwake() {}, releaseKeepAwake() {} }),
    tts: () => ({ speak() {}, stop() {}, pause() {}, resume() {}, isSpeaking: answer(false), getVoices: answer([]) }),
  };

  for (const api of new Set([globalThis.browser, globalThis.chrome])) {
    if (!api) continue;
    const manifest = api.runtime?.getManifest?.() ?? {};
    const permissions = manifest.permissions ?? [];
    for (const [name, make] of Object.entries(byPermission)) {
      if (permissions.includes(name)) fill(api, { [name]: make(api) });
    }
    if (manifest.omnibox) {
      fill(api, {
        omnibox: {
          setDefaultSuggestion: answer(undefined),
          onInputStarted: event(), onInputChanged: event(), onInputEntered: event(), onInputCancelled: event(), onDeleteSuggestion: event(),
        },
      });
    }
    fill(api.runtime, {
      setUninstallURL: answer(undefined),
      getPlatformInfo: answer({ os: 'mac', arch: 'arm64', nacl_arch: 'arm64' }),
      getBrowserInfo: answer({ name: 'Lithium', vendor: 'Lithium', version: '1.0', buildID: '' }),
    });
    fill(api.action, { getUserSettings: answer({ isOnToolbar: true }) });
    fill(api.tabs, { group: answer(-1), ungroup: answer(undefined) });
    fill(api.webNavigation, { onCreatedNavigationTarget: event() });
    fill(api.storage, { managed: { get: answer({}), getBytesInUse: answer(0), onChanged: event() } });
  }
  Object.defineProperty(globalThis, Symbol('lithium.compat'), { value: held });
})();
