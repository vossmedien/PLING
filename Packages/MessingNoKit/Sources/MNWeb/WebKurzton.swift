import Foundation

extension WebScripts {
    /// Longest audio that counts as a signal (a message ping) and not as something the user listens to.
    static let kurztonSekunden = 5

    /// Gives the keyboard's play key back after a short sound of a page.
    ///
    /// WebKit registers every audible `<audio>` as the system's current playback and keeps it registered, paused,
    /// after it ended. A message ping therefore took the play key from the music app, and the key replayed the ping.
    /// `navigator.audioSession` has no effect on that on macOS, but a muted element is not eligible. So a short sound
    /// is muted once it stopped and unmuted right before it plays again; the page keeps reading its own `muted`.
    ///
    /// Runs in the page's world: `new Audio()` is usually never attached to the document, so its events reach no
    /// document listener and only the page's own `play()` can be wrapped. Videos and longer audio stay untouched.
    /// Known limit: while the short sound is playing, the key still belongs to it.
    static let kurztonHook = """
    (() => {
      if (window.__plingKurzton) { return; }
      window.__plingKurzton = true;
      const proto = HTMLMediaElement.prototype;
      const play = proto.play;
      const pause = proto.pause;
      const muted = Object.getOwnPropertyDescriptor(proto, 'muted');
      if (!play || !muted || !muted.get || !muted.set) { return; }
      // A resting sound maps to the `muted` value the page wants; the element itself stays muted meanwhile.
      const still = new WeakMap();
      const bekannt = new WeakSet();
      const wecken = (el) => {
        if (!still.has(el)) { return; }
        const wunsch = still.get(el);
        still.delete(el);
        muted.set.call(el, wunsch);
      };
      const ruhe = (event) => {
        const el = event.currentTarget;
        // A pause event can arrive after the page already started the sound again.
        if (!el.paused || !(el.duration <= \(kurztonSekunden)) || muted.get.call(el)) { return; }
        // Clears WebKit's autoplay flag first: muting an ended `autoplay` element would otherwise play it once more.
        pause.call(el);
        still.set(el, false);
        muted.set.call(el, true);
      };
      const merken = (el) => {
        if (!(el instanceof HTMLAudioElement)) { return; }
        wecken(el);
        if (bekannt.has(el)) { return; }
        bekannt.add(el);
        el.addEventListener('pause', ruhe);
        // A new source with `autoplay` starts a detached element without `play()`.
        el.addEventListener('play', () => wecken(el));
      };
      Object.defineProperty(proto, 'muted', {
        configurable: true, enumerable: muted.enumerable,
        get() { return still.has(this) ? still.get(this) : muted.get.call(this); },
        set(wert) {
          if (still.has(this)) { still.set(this, !!wert); } else { muted.set.call(this, wert); }
        }
      });
      proto.play = function () {
        merken(this);
        return play.apply(this, arguments);
      };
      // Autoplay and the built-in controls start an element of the document without `play()`.
      document.addEventListener('play', (event) => merken(event.target), true);
    })();
    """
}
