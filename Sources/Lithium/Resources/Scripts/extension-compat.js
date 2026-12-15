// Run before an extension's background (ExtensionCompatibility). Chrome Web Store builds use
// Chrome APIs WebKit doesn't have yet without checking for them: 1Password's background stopped at
// chrome.notifications.onClicked. Fill in missing APIs and adapt simple alternatives in session
// rules to WebKit's smaller regular expression language.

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

  // WebKit accepts simple groups but rejects alternatives. Expand only flat, unquantified
  // choices. Repeating (a|b)+ as a+ or b+ would miss mixed matches.
  const filtersFor = (pattern) => {
    if (typeof pattern !== 'string' || !pattern.includes('|') || pattern.length > 2000) return;
    // Optional prefixes like (?:www.)? are independent of the choices. Skip escapes,
    // character classes and nested groups, where a separator can have another meaning.
    const simple = text => !/[\\[\]()|]/.test(text.replace(/\(\?:[a-zA-Z0-9._/-]+\)\?/g, ''));
    const group = /\(\?:([a-zA-Z0-9._/-]+(?:\|[a-zA-Z0-9._/-]+)+)\)/g;
    let filters = [''], start = 0;
    for (const match of pattern.matchAll(group)) {
      if ('?*+{'.includes(pattern[match.index + match[0].length] ?? ' ')) return;
      const prefix = pattern.slice(start, match.index);
      if (!simple(prefix)) return;
      const options = match[1].split('|');
      if (filters.length * options.length > 16) return;
      filters = filters.flatMap(filter => options.map(option => filter + prefix + option));
      start = match.index + match[0].length;
    }
    const tail = pattern.slice(start);
    if (!start || !simple(tail)) return;
    return filters.map(filter => filter + tail);
  };

  // A worker can stop between adding and removing a rule. Keep the original ID and filter
  // with the session rules in WebKit so another worker can remove all branches together.
  // Both API names share the session. Serialize allocation with the update that uses it.
  // The options page can load this file through both a user script and its HTML.
  const adapted = Symbol.for('lithium.sessionRules');
  const firstSpare = 2 ** 30;
  let pending;
  const adaptSessionRules = dnr => {
    if (!dnr?.updateSessionRules || !dnr.getSessionRules || dnr[adapted]) return;
    const get = dnr.getSessionRules.bind(dnr);
    const update = dnr.updateSessionRules.bind(dnr);
    const visibleRules = rules => rules.flatMap(rule => {
      const { _lithiumGroup: group, ...original } = rule;
      if (!group) return [rule];
      if (group.id !== rule.id) return [];
      return [{ ...original, condition: { ...rule.condition, regexFilter: group.pattern } }];
    });

    // WebKit's rule store uses signed 32-bit IDs. Borrow unused IDs from the top of that
    // range. If the extension later requests one, move its branch in the same update.
    const prepare = async options => {
      const existing = await get();
      const removing = new Set(options.removeRuleIds);
      const adding = new Set(options.addRules?.map(rule => rule.id));
      const used = new Set([...adding, ...existing.map(rule => rule.id)]);
      let spare = 2 ** 31 - 1;
      const nextID = () => {
        while (used.has(spare)) spare--;
        if (spare < firstSpare) throw new Error('No spare session rule ID');
        return spare--;
      };
      const addRules = (options.addRules ?? []).flatMap(rule => {
        // A request can match more than one alternative. Never apply a header change twice.
        if (!['block', 'redirect'].includes(rule.action?.type) || rule.action.redirect?.regexSubstitution) return [rule];
        const pattern = rule.condition?.regexFilter;
        const filters = filtersFor(pattern);
        if (!filters) return [rule];
        return filters.map((regexFilter, index) => ({
          ...rule, id: index ? nextID() : rule.id, condition: { ...rule.condition, regexFilter },
          _lithiumGroup: { id: rule.id, pattern },
        }));
      });
      const removeRuleIds = [];
      for (const rule of existing) {
        const owner = rule._lithiumGroup?.id ?? rule.id;
        if (removing.has(owner)) removeRuleIds.push(rule.id);
        else if (owner !== rule.id && adding.has(rule.id)) {
          removeRuleIds.push(rule.id);
          addRules.push({ ...rule, id: nextID() });
        }
      }
      return { ...options, removeRuleIds, addRules };
    };

    Object.defineProperties(dnr, {
      [adapted]: { value: true },
      updateSessionRules: { configurable: true, writable: true, value(options, callback) {
        // Ordinary additions use native validation synchronously. Only removals, potential
        // collisions and filters we can split require a read before the write.
        if (!pending && !options?.removeRuleIds?.length && Array.isArray(options?.addRules)
            && options.addRules.every(rule => rule?.id < firstSpare && !filtersFor(rule.condition?.regexFilter))) {
          return callback ? update(options, callback) : update(options);
        }
        // A caller can reuse its arrays as soon as the API returns, before the read resolves.
        const batch = structuredClone(options);
        const result = Promise.resolve(pending).then(() => prepare(batch)).then(change => {
          if (!callback) return update(change);
          return new Promise(resolve => update(change, () => { resolve(); callback(); }));
        });
        const done = result.catch(() => {}).then(() => { if (pending === done) pending = undefined; });
        pending = done;
        return result;
      } },
      getSessionRules: { configurable: true, writable: true, value(...args) {
        const callback = typeof args.at(-1) === 'function' ? args.pop() : null;
        if (!callback) return Promise.resolve(pending).then(() => get(...args)).then(visibleRules);
        Promise.resolve(pending).then(() => get(...args, rules => callback(rules && visibleRules(rules))));
      } },
    });
    held.push(dnr);
  };

  for (const api of new Set([globalThis.browser, globalThis.chrome])) {
    if (!api) continue;
    const manifest = api.runtime?.getManifest?.() ?? {};
    const permissions = manifest.permissions ?? [];
    if (permissions.includes('declarativeNetRequest') || permissions.includes('declarativeNetRequestWithHostAccess')) {
      adaptSessionRules(api.declarativeNetRequest);
    }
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
