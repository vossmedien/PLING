import Foundation
import WebKit

enum WebScripts {
    static let messageHandler = "messingno"

    /// Replaces the Web Notification API so page notifications reach the native app instead of WebKit.
    /// Pages see permission "granted"; the native side decides whether to show anything.
    static let notificationHook = """
    (() => {
      if (window.__messingnoHook) { return; }
      window.__messingnoHook = true;
      const post = (m) => { try { window.webkit.messageHandlers.\(messageHandler).postMessage(m); } catch (e) {} };
      const text = (v) => (typeof v === 'string' ? v : '');
      class MNNotification extends EventTarget {
        constructor(title, options) {
          super();
          this.title = text(title);
          this.body = text(options && options.body);
          this.tag = text(options && options.tag);
          this.onclick = null; this.onclose = null; this.onerror = null; this.onshow = null;
          post({ kind: 'notification', title: this.title, body: this.body, tag: this.tag });
          setTimeout(() => { const e = new Event('show'); this.dispatchEvent(e); if (this.onshow) this.onshow(e); }, 0);
        }
        close() {}
        static get permission() { return 'granted'; }
        static requestPermission(cb) { if (cb) cb('granted'); return Promise.resolve('granted'); }
      }
      window.Notification = MNNotification;
      if (window.ServiceWorkerRegistration) {
        ServiceWorkerRegistration.prototype.showNotification = function (title, options) {
          post({ kind: 'notification', title: text(title), body: text(options && options.body), tag: text(options && options.tag) });
          return Promise.resolve();
        };
      }
      if (navigator.permissions && navigator.permissions.query) {
        const query = navigator.permissions.query.bind(navigator.permissions);
        navigator.permissions.query = (d) => (d && d.name === 'notifications')
          ? Promise.resolve({ state: 'granted', onchange: null, addEventListener() {}, removeEventListener() {} })
          : query(d);
      }
    })();
    """

    /// Reports a failed WebAuthn call to the app. WKWebView can only use passkeys for relying parties that are
    /// the app's associated domains; for a service's own login the platform rejects the request. The app then
    /// offers the documented way: open the page in the system browser, where the platform authenticator works.
    static let passkeyHook = """
    (() => {
      if (window.__messingnoPasskey) { return; }
      window.__messingnoPasskey = true;
      const post = (m) => {
        window.__messingnoPasskeySent = (window.__messingnoPasskeySent || 0) + 1;
        try { window.webkit.messageHandlers.\(messageHandler).postMessage(m); } catch (e) {}
      };
      const failed = (error) => post({ kind: 'passkey', outcome: 'failed',
                                       error: (error && error.name) ? String(error.name) : 'unknown' });
      const umhuellen = (c) => {
        if (!c) { window.__messingnoPasskeyMissing = true; return null; }
        if (c.__messingnoWrapped) { return c; }
        Object.defineProperty(c, '__messingnoWrapped', { value: true, configurable: true });
        for (const name of ['create', 'get']) {
          const original = c[name];
          if (typeof original !== 'function') { continue; }
          c[name] = function (...args) {
            window.__messingnoPasskeyCalls = (window.__messingnoPasskeyCalls || 0) + 1;
            const publicKey = !!(args[0] && args[0].publicKey);
            let result;
            try {
              result = original.apply(this, args);
            } catch (error) {
              // A relying party the platform does not know is refused synchronously, without a promise. The
              // message goes out on the next task: inside the throwing call WebKit drops a pending post.
              if (publicKey) { setTimeout(() => failed(error), 0); }
              throw error;
            }
            if (!publicKey) { return result; }
            return Promise.resolve(result).then((value) => {
              post({ kind: 'passkey', outcome: 'ok' });
              return value;
            }, (error) => {
              failed(error);
              throw error;
            });
          };
        }
        return c;
      };
      // WebKit does not expose `navigator.credentials` in every document at document start, and a page may call
      // it before any timer runs. The getter installs the wrapper on every access, so the call can never slip by;
      // the direct attempt and the timers stay as the fallback for engines without that getter.
      window.__messingnoPasskeyReady = !!umhuellen(navigator.credentials);
      try {
        const proto = Object.getPrototypeOf(navigator);
        const desc = Object.getOwnPropertyDescriptor(proto, 'credentials');
        if (desc && typeof desc.get === 'function') {
          Object.defineProperty(proto, 'credentials', {
            configurable: true,
            get() {
              const c = desc.get.call(this);
              if (c) { window.__messingnoPasskeyReady = true; }
              return umhuellen(c) || c;
            }
          });
          window.__messingnoPasskeyGetter = true;
        }
      } catch (e) {}
      for (const ereignis of ['DOMContentLoaded', 'load', 'pageshow']) {
        window.addEventListener(ereignis, () => { window.__messingnoPasskeyReady = !!umhuellen(navigator.credentials); });
      }
      for (const ms of [0, 50, 250, 1000, 3000]) {
        setTimeout(() => { window.__messingnoPasskeyReady = !!umhuellen(navigator.credentials); }, ms);
      }
    })();
    """

    static let videoTonHandler = "plingVideoTon"

    /// Script and handler live in their own content world: the page and its third-party frames can neither call the
    /// handler nor see the script's state. DOM events and `volume`/`muted` are the same in every world.
    @MainActor static var videoTonWelt: WKContentWorld { .world(name: "pling-videoton") }

    /// Gives every video of the page the sound the user last chose in any player of the app, and reports a change
    /// the user makes here. Each film asks the app for the current value when it starts, so the next film follows
    /// a change made elsewhere.
    ///
    /// A change counts only after a real input of the user (`isTrusted` pointer or key) that came after the film
    /// started, or while a pointer is held: a player that restores its own value right after a click on play, or a
    /// feed that mutes its autoplay, must not overwrite the user's choice. Mute is lifted only for a film the user
    /// started (play within a second after an input); an autoplay keeps the page's mute and only takes the volume.
    /// Values the script set itself are recognised per element and never reported back.
    static let videoTonHook = """
    (() => {
      if (window.__plingVideoTon) { return; }
      window.__plingVideoTon = true;
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(videoTonHandler);
      if (!handler) { return; }
      const zustand = { ton: null, meldung: 0, eingabe: 0, gedrueckt: false, gesetzt: 0, gemeldet: 0 };
      window.__plingVideoTonZustand = zustand;
      const soll = new WeakMap();
      const gestartet = new WeakMap();
      const eingabe = (event) => { if (event.isTrusted) { zustand.eingabe = performance.now(); } };
      for (const art of ['pointerdown', 'pointerup', 'keydown', 'click']) { window.addEventListener(art, eingabe, true); }
      window.addEventListener('pointerdown', (e) => { if (e.isTrusted) { zustand.gedrueckt = true; } }, true);
      window.addEventListener('pointerup', () => { zustand.gedrueckt = false; }, true);
      window.addEventListener('pointercancel', () => { zustand.gedrueckt = false; }, true);
      window.addEventListener('pointermove', (e) => { if (e.isTrusted && e.buttons) { zustand.eingabe = performance.now(); } }, true);
      const gueltig = (a) => a && typeof a.volume === 'number' && typeof a.muted === 'boolean';
      const frage = (bericht) => {
        const stand = zustand.meldung;
        try {
          return Promise.resolve(handler.postMessage(bericht || {})).then((antwort) => {
            // An answer to a question asked before the user's latest change is stale.
            if (gueltig(antwort) && stand === zustand.meldung) { zustand.ton = antwort; }
            return zustand.ton;
          }, () => zustand.ton);
        } catch (e) { return Promise.resolve(zustand.ton); }
      };
      const setzen = (el) => {
        const ton = zustand.ton;
        if (!ton || !(el instanceof HTMLVideoElement)) { return; }
        const start = gestartet.get(el);
        const vomNutzer = !!(start && start.vomNutzer);
        const stumm = ton.muted ? true : (vomNutzer ? false : el.muted);
        soll.set(el, { volume: ton.volume, muted: stumm });
        try {
          if (el.volume !== ton.volume) { el.volume = ton.volume; }
          if (el.muted !== stumm) { el.muted = stumm; }
        } catch (e) {}
        zustand.gesetzt += 1;
      };
      const start = (event) => {
        const el = event.target;
        if (!(el instanceof HTMLVideoElement)) { return; }
        const jetzt = performance.now();
        if (event.type === 'play') {
          gestartet.set(el, { zeit: jetzt, vomNutzer: zustand.eingabe > 0 && jetzt - zustand.eingabe < 1000 });
        } else if (!gestartet.has(el)) {
          gestartet.set(el, { zeit: jetzt, vomNutzer: false });
        }
        setzen(el);
        frage().then(() => { const s = soll.get(el); if (!s || (s.volume === el.volume && s.muted === el.muted)) { setzen(el); } });
      };
      const geaendert = (event) => {
        const el = event.target;
        if (!(el instanceof HTMLVideoElement)) { return; }
        const s = soll.get(el);
        if (s && s.volume === el.volume && s.muted === el.muted) { return; }
        const jetzt = performance.now();
        const seit = gestartet.get(el);
        const nachStart = !seit || zustand.eingabe > seit.zeit;
        const nutzer = zustand.gedrueckt || (zustand.eingabe > 0 && jetzt - zustand.eingabe < 1000 && nachStart);
        if (!nutzer) { return; }
        soll.set(el, { volume: el.volume, muted: el.muted });
        zustand.ton = { volume: el.volume, muted: el.muted };
        zustand.meldung += 1;
        zustand.gemeldet += 1;
        frage({ volume: el.volume, muted: el.muted });
      };
      document.addEventListener('loadedmetadata', start, true);
      document.addEventListener('play', start, true);
      document.addEventListener('volumechange', geaendert, true);
      frage();
    })();
    """
}
