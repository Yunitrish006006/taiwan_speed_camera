package tw.taiwanbrawl.camera;

import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.speech.tts.TextToSpeech;
import android.speech.tts.UtteranceProgressListener;

import java.util.ArrayDeque;
import java.util.Locale;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** Separate engine for Android routes that cannot be reset through flutter_tts. */
public final class CameraSpeechPlugin implements FlutterPlugin, MethodChannel.MethodCallHandler {
    private final Handler main = new Handler(Looper.getMainLooper());
    private final AudioManager.OnAudioFocusChangeListener listener = change -> {};
    private final ArrayDeque<String> alternatives = new ArrayDeque<>();
    private MethodChannel channel;
    private Context context;
    private AudioManager audio;
    private AudioFocusRequest request;
    private boolean focused;
    private TextToSpeech engine;
    private boolean ready;
    private MethodChannel.Result pending;
    private int sequence;
    private final Runnable timeout = () -> close(0);

    @Override public void onAttachedToEngine(FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        audio = (AudioManager) context.getSystemService(Context.AUDIO_SERVICE);
        channel = new MethodChannel(binding.getBinaryMessenger(), "taiwan_speed_camera/speech");
        channel.setMethodCallHandler(this);
    }

    @Override public void onDetachedFromEngine(FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
        close(0);
    }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        if ("stop".equals(call.method)) {
            close(0);
            result.success(null);
        } else if ("speak".equals(call.method) && pending == null) {
            pending = result;
            int token = ++sequence;
            main.postDelayed(timeout, 20000);
            if (ready) play(call, token);
            else initialize(call, token, null);
        } else if ("speak".equals(call.method)) {
            result.success(0);
        } else {
            result.notImplemented();
        }
    }

    private void initialize(MethodCall call, int token, String name) {
        try {
            engine = new TextToSpeech(context, status -> main.post(() -> {
                if (pending == null || sequence != token) return;
                if (status == TextToSpeech.SUCCESS && engine.setLanguage(Locale.TAIWAN) >= 0) {
                    ready = true;
                    engine.setSpeechRate(0.94f);
                    play(call, token);
                    return;
                }
                if (name == null) {
                    for (TextToSpeech.EngineInfo info : engine.getEngines()) alternatives.add(info.name);
                }
                if (alternatives.isEmpty()) {
                    close(0);
                } else {
                    engine.shutdown();
                    initialize(call, token, alternatives.remove());
                }
            }), name);
        } catch (RuntimeException unavailable) {
            close(0);
        }
    }

    private void play(MethodCall call, int token) {
        boolean notification = "notification".equals(call.argument("mode"));
        AudioAttributes attributes = new AudioAttributes.Builder()
                .setUsage(notification ? AudioAttributes.USAGE_NOTIFICATION
                        : AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build();
        if (engine.setAudioAttributes(attributes) != TextToSpeech.SUCCESS) {
            close(0);
            return;
        }
        if (Boolean.TRUE.equals(call.argument("duck"))) {
            int gain = AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK;
            int status;
            if (Build.VERSION.SDK_INT >= 26) {
                request = new AudioFocusRequest.Builder(gain).setAudioAttributes(attributes)
                        .setOnAudioFocusChangeListener(listener).build();
                status = audio.requestAudioFocus(request);
            } else {
                status = audio.requestAudioFocus(listener, notification
                        ? AudioManager.STREAM_NOTIFICATION : AudioManager.STREAM_MUSIC, gain);
            }
            focused = status == AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
        }
        engine.setOnUtteranceProgressListener(new UtteranceProgressListener() {
            private void complete(String id, int result) {
                main.post(() -> {
                    if (pending != null && sequence == token && String.valueOf(token).equals(id)) {
                        if (result == 1) finish(1);
                        else close(0);
                    }
                });
            }
            @Override public void onStart(String id) {}
            @Override public void onDone(String id) { complete(id, 1); }
            @Override public void onError(String id) { complete(id, 0); }
            @Override public void onStop(String id, boolean interrupted) { complete(id, 0); }
        });
        String text = call.argument("text");
        if (engine.speak(text, TextToSpeech.QUEUE_FLUSH, new Bundle(), String.valueOf(token))
                != TextToSpeech.SUCCESS) close(0);
    }

    private void finish(int result) {
        main.removeCallbacks(timeout);
        if (focused) {
            if (Build.VERSION.SDK_INT >= 26) audio.abandonAudioFocusRequest(request);
            else audio.abandonAudioFocus(listener);
        }
        focused = false;
        request = null;
        MethodChannel.Result callback = pending;
        pending = null;
        if (callback != null) callback.success(result);
    }

    private void close(int result) {
        ready = false;
        alternatives.clear();
        if (engine != null) {
            engine.stop();
            engine.shutdown();
            engine = null;
        }
        finish(result);
    }
}
