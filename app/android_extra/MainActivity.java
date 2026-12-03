package com.anipixstream.anipix_stream;

import android.app.DownloadManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.res.Configuration;
import android.app.PictureInPictureParams;
import android.util.Rational;
import android.content.IntentFilter;
import android.net.Uri;
import android.os.Bundle;
import android.os.Environment;
import android.view.View;

import androidx.annotation.NonNull;

import com.startapp.sdk.ads.banner.Banner;
import com.startapp.sdk.adsbase.Ad;
import com.startapp.sdk.adsbase.StartAppAd;
import com.startapp.sdk.adsbase.StartAppSDK;
import com.startapp.sdk.adsbase.adlisteners.AdEventListener;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;
import android.content.Intent;
import android.os.Build;
import android.provider.MediaStore;
import android.database.Cursor;
import android.content.pm.PackageManager;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import io.flutter.plugin.common.StandardMessageCodec;
import io.flutter.plugin.platform.PlatformView;
import io.flutter.plugin.platform.PlatformViewFactory;

/**
 * Start.io (app id 210377175, set in AndroidManifest.xml).
 *   interstitial -> playlist opened
 *   rewarded     -> episode opened
 *   banner       -> native view, used on the home screen
 */
public class MainActivity extends FlutterActivity {

    /* ads are switched off in the app right now; flip to true to bring Start.io back */
    static final boolean ADS_ON = false;

    private static final String CHANNEL = "anipix/ads";

    private MethodChannel adsChannel;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        /* Skip Start.io's GDPR consent popup: we report consent ourselves. */
        try {
            if (ADS_ON) {
                StartAppSDK.setUserConsent(this, "pas", System.currentTimeMillis(), true);
            }
        } catch (Throwable ignored) {
        }
        super.onCreate(savedInstanceState);
    }

    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine engine) {
        super.configureFlutterEngine(engine);

        adsChannel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), CHANNEL);
        adsChannel
                .setMethodCallHandler((call, result) -> {
                    if ("interstitial".equals(call.method)) {
                        showFullScreen(StartAppAd.AdMode.AUTOMATIC, result);
                    } else if ("rewarded".equals(call.method)) {
                        showFullScreen(StartAppAd.AdMode.REWARDED_VIDEO, result);
                    } else if ("pip".equals(call.method)) {
                        try {
                            boolean ok = enterPipMode();
                            result.success(ok);
                        } catch (Throwable t) {
                            result.success(false);
                        }
                    } else if ("listVideos".equals(call.method)) {
                        try {
                            result.success(listVideos());
                        } catch (Throwable t) {
                            result.success(new ArrayList<>());
                        }
                    } else if ("storagePermission".equals(call.method)) {
                        requestStoragePermission(result);
                    } else if ("videoThumb".equals(call.method)) {
                        final String uri = call.argument("uri");
                        final int id = call.argument("id") == null ? 0
                                : ((Number) call.argument("id")).intValue();
                        try {
                            result.success(makeThumb(uri, id));
                        } catch (Throwable t) {
                            result.success(null);
                        }
                    } else if ("mediaPermission".equals(call.method)) {
                        requestMediaPermission(result);
                    } else if ("setPlaying".equals(call.method)) {
                        videoPlaying = Boolean.TRUE.equals(call.argument("playing"));
                        updateAutoPip();
                        result.success(true);
                    } else if ("share".equals(call.method)) {
                        final String text = call.argument("text");
                        try {
                            Intent send = new Intent(Intent.ACTION_SEND);
                            send.setType("text/plain");
                            send.putExtra(Intent.EXTRA_TEXT, text);
                            startActivity(Intent.createChooser(send, "Share AniPix Stream"));
                            result.success(true);
                        } catch (Throwable t) {
                            result.success(false);
                        }
                    } else if ("installApk".equals(call.method)) {
                        final String url = call.argument("url");
                        try {
                            downloadAndInstall(url);
                            result.success(true);
                        } catch (Throwable t) {
                            android.util.Log.e("AniPix", "install failed", t);
                            result.success(false);
                        }
                    } else {
                        result.notImplemented();
                    }
                });

        engine.getPlatformViewsController()
                .getRegistry()
                .registerViewFactory("anipix/banner", new BannerFactory());

        /* uploads run in a foreground service so they survive backgrounding */
        final MethodChannel uploadChannel =
                new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), "anipix/upload");
        UploadService.channel = uploadChannel;
        uploadChannel.setMethodCallHandler((call, result) -> {
            if ("cancel".equals(call.method)) {
                UploadService.requestCancel();
                result.success(true);
            } else if ("start".equals(call.method)) {
                Intent i = new Intent(this, UploadService.class);
                i.putExtra("path", (String) call.argument("path"));
                i.putExtra("key", (String) call.argument("key"));
                i.putExtra("name", (String) call.argument("name"));
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    startForegroundService(i);
                } else {
                    startService(i);
                }
                result.success(true);
            } else {
                result.notImplemented();
            }
        });
    }

    private void showFullScreen(final StartAppAd.AdMode mode, final MethodChannel.Result result) {
        if (!ADS_ON) {
            result.success(false);
            return;
        }
        try {
            final StartAppAd ad = new StartAppAd(this);
            ad.loadAd(mode, new AdEventListener() {
                @Override
                public void onReceiveAd(Ad received) {
                    try {
                        ad.showAd();
                        result.success(true);
                    } catch (Throwable t) {
                        result.success(false);
                    }
                }

                @Override
                public void onFailedToReceiveAd(Ad failed) {
                    result.success(false);
                }
            });
        } catch (Throwable t) {
            result.success(false);
        }
    }

    /* ---------------- picture in picture ---------------- */

    /* true while the Dart side has a video on screen */
    private volatile boolean videoPlaying = false;

    @Override
    public void onUserLeaveHint() {
        super.onUserLeaveHint();
        /* YouTube style: leaving the app with a video playing drops into PiP */
        if (videoPlaying) enterPipMode();
    }

    @Override
    protected void onStop() {
        super.onStop();
        /* fallback for launchers that skip onUserLeaveHint */
        if (videoPlaying && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                && !isInPictureInPictureMode()) {
            enterPipMode();
        }
    }

    /* ---------------- local videos ---------------- */

    private String[] mediaPermissions() {
        if (Build.VERSION.SDK_INT >= 33) {
            return new String[]{"android.permission.READ_MEDIA_VIDEO"};
        }
        return new String[]{"android.permission.READ_EXTERNAL_STORAGE"};
    }

    private boolean hasMediaPermission() {
        for (String p : mediaPermissions()) {
            if (checkSelfPermission(p) != PackageManager.PERMISSION_GRANTED) return false;
        }
        return true;
    }

    private MethodChannel.Result pendingPermission;
    private MethodChannel.Result pendingStorage;

    private boolean hasStoragePermission() {
        if (Build.VERSION.SDK_INT >= 33) return true;   /* downloads use app storage */
        if (Build.VERSION.SDK_INT >= 29) return true;   /* scoped storage, no prompt */
        return checkSelfPermission("android.permission.WRITE_EXTERNAL_STORAGE")
                == PackageManager.PERMISSION_GRANTED;
    }

    private void requestStoragePermission(MethodChannel.Result result) {
        if (hasStoragePermission()) {
            result.success(true);
            return;
        }
        pendingStorage = result;
        requestPermissions(
                new String[]{"android.permission.WRITE_EXTERNAL_STORAGE"}, 4343);
    }

    private void requestMediaPermission(MethodChannel.Result result) {
        if (hasMediaPermission()) {
            result.success(true);
            return;
        }
        pendingPermission = result;
        requestPermissions(mediaPermissions(), 4242);
    }

    @Override
    public void onRequestPermissionsResult(int code, @NonNull String[] perms, @NonNull int[] res) {
        super.onRequestPermissionsResult(code, perms, res);
        if (code == 4343 && pendingStorage != null) {
            try {
                pendingStorage.success(hasStoragePermission());
            } catch (Throwable ignored) {
            }
            pendingStorage = null;
        }
        if (code == 4242 && pendingPermission != null) {
            try {
                pendingPermission.success(hasMediaPermission());
            } catch (Throwable ignored) {
            }
            pendingPermission = null;
        }
    }

    /** Writes a small jpeg for one video into the cache dir and returns its path. */
    private String makeThumb(String uri, int id) {
        try {
            java.io.File dir = new java.io.File(getCacheDir(), "vthumbs");
            if (!dir.exists()) dir.mkdirs();
            java.io.File out = new java.io.File(dir, "v" + id + ".jpg");
            if (out.exists() && out.length() > 0) return out.getAbsolutePath();

            android.graphics.Bitmap bmp = null;
            if (Build.VERSION.SDK_INT >= 29) {
                try {
                    bmp = getContentResolver().loadThumbnail(
                            Uri.parse(uri), new android.util.Size(320, 180), null);
                } catch (Throwable ignored) {
                }
            }
            if (bmp == null) {
                android.media.MediaMetadataRetriever r = new android.media.MediaMetadataRetriever();
                try {
                    r.setDataSource(this, Uri.parse(uri));
                    bmp = r.getFrameAtTime(1_000_000, android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC);
                } finally {
                    try {
                        r.release();
                    } catch (Throwable ignored) {
                    }
                }
            }
            if (bmp == null) return null;

            java.io.FileOutputStream fos = new java.io.FileOutputStream(out);
            bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 80, fos);
            fos.close();
            bmp.recycle();
            return out.getAbsolutePath();
        } catch (Throwable t) {
            return null;
        }
    }

    private List<Map<String, Object>> listVideos() {
        List<Map<String, Object>> out = new ArrayList<>();
        String[] cols = {
                MediaStore.Video.Media._ID,
                MediaStore.Video.Media.DISPLAY_NAME,
                MediaStore.Video.Media.SIZE,
                MediaStore.Video.Media.DURATION,
                MediaStore.Video.Media.DATA,
                MediaStore.Video.Media.BUCKET_DISPLAY_NAME,
                MediaStore.Video.Media.DATE_ADDED
        };
        Cursor c = getContentResolver().query(
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI, cols, null, null,
                MediaStore.Video.Media.DATE_ADDED + " DESC");
        if (c == null) return out;
        try {
            int iId = c.getColumnIndexOrThrow(MediaStore.Video.Media._ID);
            int iName = c.getColumnIndexOrThrow(MediaStore.Video.Media.DISPLAY_NAME);
            int iSize = c.getColumnIndexOrThrow(MediaStore.Video.Media.SIZE);
            int iDur = c.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION);
            int iData = c.getColumnIndexOrThrow(MediaStore.Video.Media.DATA);
            int iBucket = c.getColumnIndexOrThrow(MediaStore.Video.Media.BUCKET_DISPLAY_NAME);
            while (c.moveToNext() && out.size() < 500) {
                Map<String, Object> m = new HashMap<>();
                long id = c.getLong(iId);
                m.put("id", id);
                m.put("name", c.getString(iName));
                m.put("size", c.getLong(iSize));
                m.put("duration", c.getLong(iDur));
                m.put("path", c.getString(iData));
                String bucket = c.getString(iBucket);
                m.put("folder", bucket == null ? "Videos" : bucket);
                m.put("uri", Uri.withAppendedPath(
                        MediaStore.Video.Media.EXTERNAL_CONTENT_URI, String.valueOf(id)).toString());
                out.add(m);
            }
        } finally {
            c.close();
        }
        return out;
    }

    /** Android 12+: the system drops into PiP by itself when you leave. */
    private void updateAutoPip() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return;
        try {
            PictureInPictureParams.Builder b = new PictureInPictureParams.Builder();
            b.setAspectRatio(new Rational(16, 9));
            b.setAutoEnterEnabled(videoPlaying);
            setPictureInPictureParams(b.build());
        } catch (Throwable ignored) {
        }
    }

    private boolean enterPipMode() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false;
        try {
            PictureInPictureParams.Builder b = new PictureInPictureParams.Builder();
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                b.setAspectRatio(new Rational(16, 9));
            }
            enterPictureInPictureMode(b.build());
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    @Override
    public void onPictureInPictureModeChanged(boolean isInPip, Configuration config) {
        super.onPictureInPictureModeChanged(isInPip, config);
        try {
            final MethodChannel ch = adsChannel;
            if (ch != null) ch.invokeMethod(isInPip ? "pipOn" : "pipOff", null);
        } catch (Throwable ignored) {
        }
    }

    /* ---------------- in-app update: download + install ---------------- */

    private long pendingDownloadId = -1;

    private void downloadAndInstall(final String url) {
        final DownloadManager dm = (DownloadManager) getSystemService(Context.DOWNLOAD_SERVICE);
        if (dm == null) throw new RuntimeException("no download manager");

        DownloadManager.Request req = new DownloadManager.Request(Uri.parse(url));
        req.setTitle("AniPix Stream update");
        req.setMimeType("application/vnd.android.package-archive");
        req.setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED);
        req.setDestinationInExternalFilesDir(this, Environment.DIRECTORY_DOWNLOADS, "anipix-update.apk");

        pendingDownloadId = dm.enqueue(req);

        BroadcastReceiver receiver = new BroadcastReceiver() {
            @Override
            public void onReceive(Context context, Intent intent) {
                long id = intent.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1);
                if (id != pendingDownloadId) return;
                try {
                    unregisterReceiver(this);
                } catch (Throwable ignored) {
                }
                Uri apk = dm.getUriForDownloadedFile(id);
                if (apk == null) return;
                Intent install = new Intent(Intent.ACTION_VIEW);
                install.setDataAndType(apk, "application/vnd.android.package-archive");
                install.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                install.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                startActivity(install);
            }
        };
        IntentFilter filter = new IntentFilter(DownloadManager.ACTION_DOWNLOAD_COMPLETE);
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED);
        } else {
            registerReceiver(receiver, filter);
        }
    }

    /* ---------------- banner ---------------- */

    static class BannerFactory extends PlatformViewFactory {
        BannerFactory() {
            super(StandardMessageCodec.INSTANCE);
        }

        @NonNull
        @Override
        public PlatformView create(@NonNull Context context, int id, Object args) {
            if (!ADS_ON) {
                return new PlatformView() {
                    @NonNull
                    @Override
                    public android.view.View getView() {
                        return new android.view.View(context);
                    }
                    @Override
                    public void dispose() {
                    }
                };
            }
            return new BannerView(context);
        }
    }

    static class BannerView implements PlatformView {
        private final Banner banner;

        BannerView(Context context) {
            banner = new Banner(context);
            try {
                banner.loadAd(320, 50);
            } catch (Throwable ignored) {
            }
        }

        @NonNull
        @Override
        public View getView() {
            return banner;
        }

        @Override
        public void dispose() {
            try {
                banner.hideBanner();
            } catch (Throwable ignored) {
            }
        }
    }
}
