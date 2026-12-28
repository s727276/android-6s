package org.sightless.bootcue;

import android.app.Activity;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioTrack;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;
import android.util.Log;
import android.view.View;

import java.util.Locale;

/**
 * Sightless OS boot cue. A two-tone chime plays first. Then TalkBack's TTS
 * engine (eSpeak NG) speaks "Sightless OS is ready" if it starts. The activity
 * finishes as soon as the speech ends, or after a short watchdog.
 */
public class CueActivity extends Activity {
    private static final String TAG = "N71BootCue";
    private static final String ESPEAK = "com.reecedunn.espeak";
    private static final String LINE = "Sightless OS is ready";

    private final Handler handler = new Handler(Looper.getMainLooper());
    private TextToSpeech tts;
    private AudioTrack track;
    private boolean finished;
    private boolean triedFallback;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(new View(this));
        setVolumeControlStream(AudioManager.STREAM_MUSIC);

        // Make sure the media stream is loud enough, even on a fresh image.
        try {
            AudioManager am = (AudioManager) getSystemService(AUDIO_SERVICE);
            int max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC);
            int cur = am.getStreamVolume(AudioManager.STREAM_MUSIC);
            int want = (int) Math.ceil(max * 0.8);
            if (cur < want) {
                am.setStreamVolume(AudioManager.STREAM_MUSIC, want, 0);
            }
        } catch (Throwable t) {
            Log.w(TAG, "volume: " + t);
        }

        handler.postDelayed(new Runnable() {
            public void run() {
                Log.w(TAG, "watchdog");
                finishCue();
            }
        }, 25000);

        boolean chime = playChime();
        Log.i(TAG, "chime=" + chime);
        handler.postDelayed(new Runnable() {
            public void run() {
                startSpeech();
            }
        }, chime ? 950 : 100);
    }

    private static void tone(short[] pcm, int start, int n, double hz, int sr) {
        final double twoPi = Math.PI * 2.0;
        final int fade = Math.min(n / 4, sr / 50); // 20 ms fade
        for (int i = 0; i < n; i++) {
            double env = 1.0;
            if (i < fade) {
                env = (double) i / fade;
            } else if (i >= n - fade) {
                env = (double) (n - 1 - i) / fade;
            }
            pcm[start + i] = (short) (Math.sin(twoPi * hz * i / sr) * env * 0.45 * 32767);
        }
    }

    private boolean playChime() {
        try {
            int sr = 44100;
            int n1 = (int) (sr * 0.28);
            int gap = (int) (sr * 0.03);
            int n2 = (int) (sr * 0.42);
            short[] pcm = new short[n1 + gap + n2];
            tone(pcm, 0, n1, 880.0, sr);
            tone(pcm, n1 + gap, n2, 1174.66, sr);
            AudioTrack t = new AudioTrack.Builder()
                    .setAudioAttributes(new AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build())
                    .setAudioFormat(new AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(sr)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .build())
                    .setBufferSizeInBytes(pcm.length * 2)
                    .setTransferMode(AudioTrack.MODE_STATIC)
                    .build();
            t.write(pcm, 0, pcm.length);
            t.play();
            track = t;
            return true;
        } catch (Throwable t) {
            Log.w(TAG, "chime: " + t);
            return false;
        }
    }

    private void startSpeech() {
        try {
            tts = new TextToSpeech(this, new TextToSpeech.OnInitListener() {
                public void onInit(int status) {
                    onTtsInit(status);
                }
            }, ESPEAK);
        } catch (Throwable t) {
            Log.w(TAG, "tts create: " + t);
            finishCue();
        }
    }

    private void onTtsInit(int status) {
        if (status != TextToSpeech.SUCCESS) {
            Log.w(TAG, "tts init status=" + status + " fallback=" + triedFallback);
            if (!triedFallback) {
                triedFallback = true;
                try {
                    if (tts != null) {
                        tts.shutdown();
                    }
                    tts = new TextToSpeech(this, new TextToSpeech.OnInitListener() {
                        public void onInit(int s) {
                            onTtsInit(s);
                        }
                    });
                    return;
                } catch (Throwable t) {
                    Log.w(TAG, "tts fallback: " + t);
                }
            }
            finishCue();
            return;
        }
        try {
            int lang = tts.setLanguage(Locale.US);
            Log.i(TAG, "tts ready lang=" + lang);
            tts.setOnUtteranceProgressListener(new UtteranceProgressListener() {
                @Override
                public void onStart(String id) {
                    Log.i(TAG, "speak start " + id);
                }

                @Override
                public void onDone(String id) {
                    Log.i(TAG, "speak done " + id);
                    handler.postDelayed(new Runnable() {
                        public void run() {
                            finishCue();
                        }
                    }, 500);
                }

                @Override
                public void onError(String id) {
                    Log.w(TAG, "speak error " + id);
                    finishCue();
                }
            });
            int r = tts.speak(LINE, TextToSpeech.QUEUE_FLUSH, null, "bootcue");
            Log.i(TAG, "speak queued rc=" + r);
            if (r != TextToSpeech.SUCCESS) {
                finishCue();
            }
        } catch (Throwable t) {
            Log.w(TAG, "speak: " + t);
            finishCue();
        }
    }

    private void finishCue() {
        if (finished) {
            return;
        }
        finished = true;
        handler.removeCallbacksAndMessages(null);
        if (tts != null) {
            try {
                tts.stop();
                tts.shutdown();
            } catch (Throwable t) {
                // ignore
            }
            tts = null;
        }
        if (track != null) {
            try {
                track.stop();
                track.release();
            } catch (Throwable t) {
                // ignore
            }
            track = null;
        }
        finish();
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        if (track != null) {
            try {
                track.stop();
                track.release();
            } catch (Throwable t) {
                // ignore
            }
            track = null;
        }
        if (tts != null) {
            try {
                tts.stop();
                tts.shutdown();
            } catch (Throwable t) {
                // ignore
            }
            tts = null;
        }
    }
}
