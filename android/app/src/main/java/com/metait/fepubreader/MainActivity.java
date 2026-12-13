package com.metait.fepubreader;

import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.Intent;
import android.media.MediaMetadata;
import android.media.session.MediaSession;
import android.media.session.PlaybackState;
import android.os.PowerManager;
import android.provider.Settings;
import android.speech.tts.TextToSpeech;
import android.view.WindowManager;
import androidx.annotation.NonNull;
import io.flutter.embedding.android.FlutterFragmentActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;

public class MainActivity extends FlutterFragmentActivity {
  private static final String SCREEN_CHANNEL = "com.metait.fepubreader/screen";
  private static final String PDF_METADATA_CHANNEL = "com.metait.fepubreader/pdf_metadata";
  private static final String TTS_SETTINGS_CHANNEL = "com.metait.fepubreader/tts_settings";
  private static final String TTS_MEDIA_CHANNEL = "com.metait.fepubreader/tts_media";
  private static final String TEXT_ACTIONS_CHANNEL = "com.metait.fepubreader/text_actions";

  private SafStorageHandler safStorageHandler;
  private MethodChannel ttsMediaChannel;
  private MediaSession ttsMediaSession;
  private PowerManager.WakeLock ttsWakeLock;

  @Override
  public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
    super.configureFlutterEngine(flutterEngine);

    safStorageHandler = new SafStorageHandler(this, flutterEngine.getDartExecutor().getBinaryMessenger());

    new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), SCREEN_CHANNEL)
        .setMethodCallHandler(
            (call, result) -> {
              if ("setKeepScreenOn".equals(call.method)) {
                Boolean keepOn = call.argument("keepOn");
                if (Boolean.TRUE.equals(keepOn)) {
                  getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                } else {
                  getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                }
                result.success(null);
              } else {
                result.notImplemented();
              }
            });

    new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), PDF_METADATA_CHANNEL)
        .setMethodCallHandler(
            (call, result) -> {
              if ("extractPdfMetadata".equals(call.method)) {
                String filePath = call.argument("filePath");
                Boolean saveBack = call.argument("saveBackToPdf");
                boolean save = saveBack != null && saveBack;
                if (filePath == null || filePath.isEmpty()) {
                  result.error("INVALID_PATH", "Tiedostopolku puuttuu", null);
                  return;
                }
                new Thread(() -> {
                  try {
                    java.util.Map<String, Object> res = PdfMetadataFixer.INSTANCE.suoritaMetaErikoiskysely(
                        getApplicationContext(),
                        filePath,
                        save
                    );
                    runOnUiThread(() -> result.success(res));
                  } catch (Exception e) {
                    runOnUiThread(() -> result.error("PDFBOX_ERROR", e.getMessage(), null));
                  }
                }).start();
              } else {
                result.notImplemented();
              }
            });

    new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), TTS_SETTINGS_CHANNEL)
        .setMethodCallHandler(
            (call, result) -> {
              if ("openInstallTtsData".equals(call.method)) {
                boolean ok = tryStartFirstAvailableIntent(
                    new Intent(TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA),
                    new Intent("com.android.settings.TTS_SETTINGS"),
                    new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                );
                result.success(ok);
              } else if ("openTtsSettings".equals(call.method)) {
                boolean ok = tryStartFirstAvailableIntent(
                    new Intent("com.android.settings.TTS_SETTINGS"),
                    new Intent(TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA),
                    new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                );
                result.success(ok);
              } else {
                result.notImplemented();
              }
            });

    ttsMediaChannel = new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), TTS_MEDIA_CHANNEL);
    ttsMediaChannel.setMethodCallHandler(
        (call, result) -> {
          if ("updateMediaState".equals(call.method)) {
            String state = call.argument("state");
            String title = call.argument("title");
            updateTtsMediaSession(state != null ? state : "idle", title != null ? title : "fepubreader");
            result.success(true);
          } else {
            result.notImplemented();
          }
        });

    new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), TEXT_ACTIONS_CHANNEL)
        .setMethodCallHandler(
            (call, result) -> {
              if ("openTranslator".equals(call.method)) {
                String text = call.argument("text");
                if (text == null || text.trim().isEmpty()) {
                  result.success(false);
                  return;
                }
                final String translatePkg = "com.google.android.apps.translate";
                Intent processTextIntent = new Intent(Intent.ACTION_PROCESS_TEXT)
                    .setType("text/plain")
                    .putExtra(Intent.EXTRA_PROCESS_TEXT, text)
                    .putExtra(Intent.EXTRA_PROCESS_TEXT_READONLY, true)
                    .setPackage(translatePkg);
                Intent sendIntent = new Intent(Intent.ACTION_SEND)
                    .setType("text/plain")
                    .putExtra(Intent.EXTRA_TEXT, text)
                    .setPackage(translatePkg);
                boolean ok = tryStartFirstAvailableIntent(processTextIntent, sendIntent);
                result.success(ok);
              } else {
                result.notImplemented();
              }
            });
  }

  private void ensureMediaSession() {
    if (ttsMediaSession != null) return;
    try {
      ttsMediaSession = new MediaSession(this, "fepubreader_tts");
      ttsMediaSession.setFlags(
          MediaSession.FLAG_HANDLES_MEDIA_BUTTONS | MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS
      );
      ttsMediaSession.setCallback(new MediaSession.Callback() {
        @Override
        public void onPlay() {
          sendMediaCommand("play");
        }

        @Override
        public void onPause() {
          sendMediaCommand("pause");
        }

        @Override
        public void onStop() {
          sendMediaCommand("stop");
        }

        @Override
        public void onSkipToNext() {
          sendMediaCommand("next");
        }

        @Override
        public void onSkipToPrevious() {
          sendMediaCommand("prev");
        }
      });
    } catch (Exception ignored) {
    }
  }

  private void sendMediaCommand(String command) {
    if (ttsMediaChannel == null) return;
    runOnUiThread(() -> {
      try {
        ttsMediaChannel.invokeMethod("mediaCommand", command);
      } catch (Exception ignored) {
      }
    });
  }

  private void updateTtsMediaSession(String state, String title) {
    try {
      if ("idle".equals(state)) {
        releaseTtsWakeLock();
        if (ttsMediaSession != null) {
          PlaybackState stopped = new PlaybackState.Builder()
              .setActions(PlaybackState.ACTION_PLAY)
              .setState(PlaybackState.STATE_STOPPED, 0, 1.0f)
              .build();
          ttsMediaSession.setPlaybackState(stopped);
          ttsMediaSession.setActive(false);
        }
        return;
      }

      ensureMediaSession();
      if (ttsMediaSession == null) return;

      boolean playing = "playing".equals(state);
      if (playing) {
        acquireTtsWakeLock();
      } else {
        releaseTtsWakeLock();
      }

      MediaMetadata metadata = new MediaMetadata.Builder()
          .putString(MediaMetadata.METADATA_KEY_TITLE, title)
          .putString(MediaMetadata.METADATA_KEY_ARTIST, "fepubreader TTS")
          .build();
      ttsMediaSession.setMetadata(metadata);

      long actions = PlaybackState.ACTION_PLAY
          | PlaybackState.ACTION_PAUSE
          | PlaybackState.ACTION_PLAY_PAUSE
          | PlaybackState.ACTION_STOP
          | PlaybackState.ACTION_SKIP_TO_NEXT
          | PlaybackState.ACTION_SKIP_TO_PREVIOUS;
      PlaybackState playbackState = new PlaybackState.Builder()
          .setActions(actions)
          .setState(
              playing ? PlaybackState.STATE_PLAYING : PlaybackState.STATE_PAUSED,
              PlaybackState.PLAYBACK_POSITION_UNKNOWN,
              playing ? 1.0f : 0.0f
          )
          .build();
      ttsMediaSession.setPlaybackState(playbackState);
      ttsMediaSession.setActive(true);
    } catch (Exception ignored) {
    }
  }

  private void acquireTtsWakeLock() {
    try {
      if (ttsWakeLock == null) {
        PowerManager pm = (PowerManager) getSystemService(Context.POWER_SERVICE);
        if (pm != null) {
          ttsWakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "fepubreader:tts_bg");
          ttsWakeLock.setReferenceCounted(false);
        }
      }
      if (ttsWakeLock != null && !ttsWakeLock.isHeld()) {
        // Enintään 4 tuntia kerrallaan turvarajana
        ttsWakeLock.acquire(4L * 60L * 60L * 1000L);
      }
    } catch (Exception ignored) {
    }
  }

  private void releaseTtsWakeLock() {
    try {
      if (ttsWakeLock != null && ttsWakeLock.isHeld()) {
        ttsWakeLock.release();
      }
    } catch (Exception ignored) {
    }
  }

  private boolean tryStartFirstAvailableIntent(Intent... intents) {
    for (Intent intent : intents) {
      try {
        // Käynnistetään saman Activity-pinon päälle ilman FLAG_ACTIVITY_NEW_TASK-lippua,
        // jotta puhelimen Takaisin-painike palauttaa käyttäjän suoraan takaisin kirjan lukijaan.
        startActivity(intent);
        return true;
      } catch (ActivityNotFoundException | SecurityException ignored) {
      } catch (Exception firstError) {
        try {
          intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
          startActivity(intent);
          return true;
        } catch (Exception ignored) {
        }
      }
    }
    return false;
  }

  @Override
  protected void onActivityResult(int requestCode, int resultCode, Intent data) {
    if (safStorageHandler != null && safStorageHandler.handleActivityResult(requestCode, resultCode, data)) {
      return;
    }
    super.onActivityResult(requestCode, resultCode, data);
  }

  @Override
  protected void onDestroy() {
    releaseTtsWakeLock();
    if (ttsMediaSession != null) {
      try {
        ttsMediaSession.setActive(false);
        ttsMediaSession.release();
      } catch (Exception ignored) {
      }
      ttsMediaSession = null;
    }
    if (safStorageHandler != null) {
      safStorageHandler.dispose();
      safStorageHandler = null;
    }
    super.onDestroy();
  }
}
