// Per-input channel mixer for lesson audio.
//
// Takes the raw (unprocessed) capture track of a multi-input audio interface,
// splits it into its input channels and lets each channel have its own
// RNNoise noise suppression and pan, then sums them into one stereo track
// that is sent on the call. Typical use: input 1 = voice mic (suppressed),
// input 2 = guitar (left clean), both centred.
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

  async function createMixer(rawTrack) {
    if (!isSupported()) throw new Error('Web Audio worklets are not supported');

    const settings = rawTrack.getSettings ? rawTrack.getSettings() : {};
    const channels = Math.max(1, Math.min(2, settings.channelCount || 2));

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

      const source = ctx.createMediaStreamSource(new MediaStream([rawTrack]));
      const splitter = ctx.createChannelSplitter(channels);
      source.connect(splitter);

      const destination = ctx.createMediaStreamDestination();
      destination.channelCount = 2;
      destination.channelCountMode = 'explicit';

      const strips = [];
      for (let i = 0; i < channels; i++) {
        const dry = ctx.createGain();
        const wet = ctx.createGain();
        wet.gain.value = 0;
        const denoiser = new AudioWorkletNode(ctx, RNNOISE_PROCESSOR, {
          numberOfInputs: 1,
          numberOfOutputs: 1,
          channelCount: 1,
          channelCountMode: 'explicit',
          outputChannelCount: [1],
          processorOptions: { maxChannels: 1, wasmBinary: wasm },
        });
        const panner = ctx.createStereoPanner();

        splitter.connect(dry, i);
        splitter.connect(denoiser, i);
        denoiser.connect(wet);
        dry.connect(panner);
        wet.connect(panner);
        panner.connect(destination);

        strips.push({ dry, wet, denoiser, panner });
      }

      const outTrack = destination.stream.getAudioTracks()[0];

      return {
        track: outTrack,
        channelCount: channels,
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
          source.disconnect();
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
