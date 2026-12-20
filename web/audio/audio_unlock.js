// Makes sure remote call audio actually plays on iPhone/iPad Safari.
//
// flutter_webrtc plays each remote audio track through a hidden <audio
// autoplay> element inside #html_webrtc_audio_manager_list. iOS Safari often
// refuses to start such an element when it is created outside a user gesture
// (the remote track arrives over the network, not from a tap), so the other
// person stays silent while video works. Desktop Chrome lets it play.
//
// This script:
//  - tries play() on every remote audio element as soon as it appears or its
//    stream changes;
//  - retries all of them on every tap/click/key press (a user gesture);
//  - if Safari still blocks playback, shows a "Tap to turn on sound" button,
//    whose tap is the gesture Safari needs.
(function () {
  'use strict';

  var LIST_ID = 'html_webrtc_audio_manager_list';
  var BUTTON_ID = 'chordchat-audio-unlock';
  var blocked = false;

  function audioElements() {
    var list = document.getElementById(LIST_ID);
    return list ? Array.prototype.slice.call(list.getElementsByTagName('audio')) : [];
  }

  function needsPlay(el) {
    return el.srcObject && (el.paused || el.ended);
  }

  function tryPlay(el) {
    if (!needsPlay(el)) return;
    var p;
    try {
      p = el.play();
    } catch (e) {
      onBlocked(e);
      return;
    }
    if (p && typeof p.then === 'function') {
      p.then(onPlaying, onBlocked);
    }
  }

  function playAll() {
    audioElements().forEach(tryPlay);
  }

  function onPlaying() {
    if (!audioElements().some(needsPlay)) {
      blocked = false;
      hideButton();
    }
  }

  function onBlocked(err) {
    // AbortError just means the source changed mid-start; the next
    // attempt handles it. NotAllowedError is the autoplay block.
    if (err && err.name === 'AbortError') return;
    blocked = true;
    showButton();
  }

  function showButton() {
    if (document.getElementById(BUTTON_ID) || !document.body) return;
    var b = document.createElement('button');
    b.id = BUTTON_ID;
    b.type = 'button';
    b.textContent = '\uD83D\uDD0A Tap to turn on sound';
    b.setAttribute('aria-label', 'Turn on call sound');
    b.style.cssText = [
      'position:fixed', 'left:50%', 'top:16px', 'transform:translateX(-50%)',
      'z-index:2147483647', 'padding:12px 20px', 'border:0',
      'border-radius:999px', 'background:#7C5CFF', 'color:#fff',
      'font:600 15px/1.2 -apple-system,BlinkMacSystemFont,sans-serif',
      'box-shadow:0 4px 16px rgba(0,0,0,.4)', 'cursor:pointer'
    ].join(';');
    b.addEventListener('click', function () {
      hideButton();
      playAll();
    });
    document.body.appendChild(b);
  }

  function hideButton() {
    var b = document.getElementById(BUTTON_ID);
    if (b) b.remove();
  }

  // Every user gesture is a chance to start blocked audio.
  ['pointerdown', 'touchend', 'click', 'keydown'].forEach(function (type) {
    document.addEventListener(type, playAll, true);
  });

  // Watch for new remote audio elements and source changes.
  var observer = new MutationObserver(function (mutations) {
    for (var i = 0; i < mutations.length; i++) {
      var added = mutations[i].addedNodes;
      for (var j = 0; j < added.length; j++) {
        var n = added[j];
        if (n.tagName === 'AUDIO') watch(n);
        else if (n.id === LIST_ID) audioElements().forEach(watch);
      }
    }
  });

  function watch(el) {
    if (el.__chordchatWatched) return;
    el.__chordchatWatched = true;
    // srcObject is a property, not an attribute, so listen for media events.
    ['loadedmetadata', 'emptied', 'pause'].forEach(function (type) {
      el.addEventListener(type, function () {
        setTimeout(function () { tryPlay(el); }, 0);
      });
    });
    setTimeout(function () { tryPlay(el); }, 0);
  }

  function start() {
    observer.observe(document.body, { childList: true, subtree: true });
    audioElements().forEach(watch);
  }

  if (document.body) start();
  else document.addEventListener('DOMContentLoaded', start);

  // Exposed for tests.
  window.chordchatAudioUnlock = {
    playAll: playAll,
    isBlocked: function () { return blocked; }
  };
})();
