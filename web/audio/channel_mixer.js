// Per-input channel mixer for lesson audio.
//
// Takes raw (unprocessed) capture tracks, either the two inputs of one audio
// interface or two different devices (e.g. headset mic + audio interface),
// gives each its own RNNoise noise suppression and pan, then sums them into
// one stereo track that is sent on the call. Typical use: voice mic
// (suppressed) + guitar (left clean), both centred.
//
// Exposed as window.guitarEadAudio for the Dart side (channel_mixer_web.dart).
(function () {
  'use strict';

  const BASE = new URL('audio/', document.baseURI).toString();
  const RNNOISE_PROCESSOR = '@sapphi-red/web-noise-suppressor/rnnoise';
  const RAMP_SECONDS = 0.015;

  let wasmPromise = null;

  function supportsSimd() {
    return WebAssembly.validate(new Uint8Array([
      0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 123, 3, 2, 1, 0, 10, 10,
      1, 8, 0, 65, 0, 253, 15, 253, 98, 11,
    ]));
  }

  function loadWasm() {
    if (!wasmPromise) {
      const file = supportsSimd() ? 'rnnoise_simd.wasm' : 'rnnoise.wasm';
      wasmPromise = fetch(BASE + file).then((r) => {
        if (!r.ok) throw new Error('Failed to load ' + file + ': ' + r.status);
        return r.arrayBuffer();
      });
      wasmPromise.catch(() => { wasmPromise = null; });
    }
    return wasmPromise;
  }

  function isSupported() {
    return typeof AudioContext !== 'undefined' &&
      typeof AudioWorkletNode !== 'undefined' &&
      typeof WebAssembly !== 'undefined';
  }

  function ramp(param, value, ctx) {
    param.cancelScheduledValues(ctx.currentTime);
    param.setTargetAtTime(value, ctx.currentTime, RAMP_SECONDS / 3);
  }

  // Builds one strip per input. inputs[i] = { track, channel } where channel
  // is 0 or 1 to take one channel of a multi-input device (input 1 / input 2
  // of an audio interface), or -1 to take the whole device as-is (mono or
  // stereo, e.g. a headset mic or an interface's stereo loopback pair).
  // Two strips can come from one track (split mode) or from two different
  // devices (e.g. headset mic for voice + audio interface for the guitar).
  async function createMixer(tracks, channels) {
    if (!isSupported()) throw new Error('Web Audio worklets are not supported');
    const inputs = tracks.map((track, i) => ({
      track,
      channel: channels && channels[i] !== undefined ? channels[i] : -1,
    }));
    if (inputs.length === 0) throw new Error('No input tracks');

    // RNNoise assumes 48 kHz.
    const ctx = new AudioContext({ sampleRate: 48000, latencyHint: 'interactive' });
    try {
      const [wasm] = await Promise.all([
        loadWasm(),
        ctx.audioWorklet.addModule(BASE + 'rnnoise_worklet.js'),
      ]);
      if (ctx.state === 'suspended') {
        await ctx.resume().catch(() => {});
      }

      const destination = ctx.createMediaStreamDestination();
      destination.channelCount = 2;
      destination.channelCountMode = 'explicit';

      // One MediaStreamSource per distinct track.
      const sources = new Map();
      function sourceFor(track) {
        let src = sources.get(track.id);
        if (!src) {
          src = ctx.createMediaStreamSource(new MediaStream([track]));
          sources.set(track.id, src);
        }
        return src;
      }

      const strips = [];
      for (const input of inputs) {
        const src = sourceFor(input.track);
        const settings = input.track.getSettings ? input.track.getSettings() : {};
        const trackChannels = Math.max(1, Math.min(2, settings.channelCount || 1));

        // head: the strip's input at a fixed width (1 for one picked
        // channel, else the device's own width). post: sums dry/wet and sets
        // the width fed to the panner. A mono device is up-mixed to dual mono
        // there so it is sent at full level in both ears, like the raw track.
        const split = input.channel >= 0;
        const width = split ? 1 : trackChannels;
        const head = ctx.createGain();
        head.channelCount = width;
        head.channelCountMode = 'explicit';
        head.channelInterpretation = 'speakers';
        if (split) {
          const splitter = ctx.createChannelSplitter(2);
          src.connect(splitter);
          splitter.connect(head, Math.min(input.channel, 1));
        } else {
          src.connect(head);
        }

        const dry = ctx.createGain();
        const wet = ctx.createGain();
        wet.gain.value = 0;
        const denoiser = new AudioWorkletNode(ctx, RNNOISE_PROCESSOR, {
          numberOfInputs: 1,
          numberOfOutputs: 1,
          channelCount: width,
          channelCountMode: 'explicit',
          outputChannelCount: [width],
          processorOptions: { maxChannels: width, wasmBinary: wasm },
        });
        const post = ctx.createGain();
        post.channelCount = split ? 1 : 2;
        post.channelCountMode = 'explicit';
        post.channelInterpretation = 'speakers';
        const panner = ctx.createStereoPanner();

        head.connect(dry);
        head.connect(denoiser);
        denoiser.connect(wet);
        dry.connect(post);
        wet.connect(post);
        post.connect(panner);
        panner.connect(destination);

        strips.push({ dry, wet, denoiser, panner });
      }

      const outTrack = destination.stream.getAudioTracks()[0];

      return {
        track: outTrack,
        channelCount: strips.length,
        setChannel(index, noiseSuppression, pan) {
          const s = strips[index];
          if (!s) return;
          ramp(s.dry.gain, noiseSuppression ? 0 : 1, ctx);
          ramp(s.wet.gain, noiseSuppression ? 1 : 0, ctx);
          ramp(s.panner.pan, Math.max(-1, Math.min(1, pan)), ctx);
        },
        close() {
          for (const s of strips) {
            s.denoiser.port.postMessage('destroy');
          }
          outTrack.stop();
          for (const src of sources.values()) src.disconnect();
          ctx.close().catch(() => {});
        },
      };
    } catch (e) {
      ctx.close().catch(() => {});
      throw e;
    }
  }

  window.guitarEadAudio = { isSupported, createMixer };
})();
