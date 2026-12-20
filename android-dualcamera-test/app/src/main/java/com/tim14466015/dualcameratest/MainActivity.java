package com.tim14466015.dualcameratest;

import android.Manifest;
import android.app.Activity;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Matrix;
import android.graphics.RectF;
import android.graphics.SurfaceTexture;
import android.hardware.camera2.*;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Size;
import android.view.Gravity;
import android.view.Surface;
import android.view.TextureView;
import android.widget.FrameLayout;
import android.widget.TextView;

import java.util.*;

public class MainActivity extends Activity {
    private TextureView rearView, frontView;
    private TextView info;
    private CameraManager manager;
    private HandlerThread thread;
    private Handler handler;
    private final List<CameraDevice> devices = new ArrayList<>();
    private boolean rearOk = false, frontOk = false, verdictShown = false;
    private String rearId, frontId;
    private final StringBuilder report = new StringBuilder();
    // per-view preview state for transform recomputation
    private Size rearSize, frontSize;
    private int rearSensor = 90, frontSensor = 270;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        rearView = new TextureView(this);
        root.addView(rearView, new FrameLayout.LayoutParams(-1, -1));
        frontView = new TextureView(this);
        // 16:9 PiP to match preview aspect, no stretch
        FrameLayout.LayoutParams fp = new FrameLayout.LayoutParams(512, 288, Gravity.TOP | Gravity.END);
        fp.setMargins(0, 24, 24, 0);
        root.addView(frontView, fp);
        info = new TextView(this);
        info.setTextColor(Color.WHITE);
        info.setBackgroundColor(0xAA000000);
        info.setTextSize(15);
        info.setPadding(24, 16, 24, 16);
        root.addView(info, new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.START));
        setContentView(root);
        manager = (CameraManager) getSystemService(CAMERA_SERVICE);
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.CAMERA}, 1);
        } else start();
    }

    @Override public void onRequestPermissionsResult(int rc, String[] p, int[] r) {
        if (r.length > 0 && r[0] == PackageManager.PERMISSION_GRANTED) start();
        else info.setText("❌ 未批相機權限，請去設定開啟後再開 App");
    }

    private void log(String s) {
        synchronized (report) { report.append(s).append("\n"); }
        runOnUiThread(() -> { synchronized (report) { info.setText(report.toString().trim()); } });
    }

    private void verdict() {
        if (rearOk && frontOk && !verdictShown) { verdictShown = true; log("✅ 成功：前後鏡頭同時出畫面！"); }
    }

    private void start() {
        thread = new HandlerThread("cam"); thread.start();
        handler = new Handler(thread.getLooper());
        try {
            log("型號：" + Build.MANUFACTURER + " " + Build.MODEL + "  Android " + Build.VERSION.RELEASE + " (API " + Build.VERSION.SDK_INT + ")");
            boolean concurrent = getPackageManager().hasSystemFeature(PackageManager.FEATURE_CAMERA_CONCURRENT);
            log("FEATURE_CAMERA_CONCURRENT：" + (concurrent ? "有 ✅" : "冇 ❌"));
            if (Build.VERSION.SDK_INT >= 30) {
                Set<Set<String>> sets = manager.getConcurrentCameraIds();
                log("getConcurrentCameraIds：" + (sets.isEmpty() ? "（空）" : sets.toString()));
            } else log("getConcurrentCameraIds：API<30 唔支援查詢");
            for (String id : manager.getCameraIdList()) {
                CameraCharacteristics c = manager.getCameraCharacteristics(id);
                Integer facing = c.get(CameraCharacteristics.LENS_FACING);
                String f = facing == null ? "?" : facing == CameraCharacteristics.LENS_FACING_FRONT ? "前置" :
                        facing == CameraCharacteristics.LENS_FACING_BACK ? "後置" : "外置";
                log("鏡頭 ID " + id + "：" + f);
                if (facing != null && facing == CameraCharacteristics.LENS_FACING_BACK && rearId == null) rearId = id;
                if (facing != null && facing == CameraCharacteristics.LENS_FACING_FRONT && frontId == null) frontId = id;
            }
            if (rearId == null || frontId == null) { log("❌ 搵唔齊前後鏡頭"); return; }
            log("測試中：後置 ID " + rearId + " 全屏 + 前置 ID " + frontId + " 小窗…");
            openWhenReady(rearView, rearId, true);
            openWhenReady(frontView, frontId, false);
        } catch (Exception e) { log("❌ 出錯：" + e.getMessage()); }
    }

    private void openWhenReady(TextureView view, String id, boolean isRear) {
        view.setSurfaceTextureListener(new TextureView.SurfaceTextureListener() {
            public void onSurfaceTextureAvailable(SurfaceTexture s, int w, int h) { openCamera(view, id, isRear); }
            public void onSurfaceTextureSizeChanged(SurfaceTexture s, int w, int h) {
                Size sz = isRear ? rearSize : frontSize;
                if (sz != null) configureTransform(view, sz, isRear ? rearSensor : frontSensor, isRear);
            }
            public boolean onSurfaceTextureDestroyed(SurfaceTexture s) { return true; }
            public void onSurfaceTextureUpdated(SurfaceTexture s) {}
        });
        if (view.isAvailable()) openCamera(view, id, isRear);
    }

    /** Pick preview size whose aspect best matches the view (accounting display rotation), capped 1920 wide. */
    private Size choosePreviewSize(CameraCharacteristics c, int viewW, int viewH) {
        StreamConfigurationMap map = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
        Size[] sizes = map == null ? null : map.getOutputSizes(SurfaceTexture.class);
        if (sizes == null || sizes.length == 0) return new Size(1280, 720);
        int rotation = getWindowManager().getDefaultDisplay().getRotation();
        boolean swapped = rotation == Surface.ROTATION_90 || rotation == Surface.ROTATION_270;
        // preview sizes are in sensor coordinates (landscape); view is landscape too.
        double targetAspect = (double) Math.max(viewW, viewH) / Math.min(viewW, viewH);
        Size best = null; double bestScore = Double.MAX_VALUE;
        for (Size s : sizes) {
            if (s.getWidth() > 1920 || s.getHeight() > 1080) continue;
            double aspect = (double) s.getWidth() / s.getHeight();
            double score = Math.abs(aspect - targetAspect) * 1000
                    + Math.abs(s.getWidth() - 1280) / 1000.0; // prefer ~720p for dual-stream headroom
            if (score < bestScore) { bestScore = score; best = s; }
        }
        return best != null ? best : sizes[0];
    }

    /**
     * Center-crop fill without stretch. Canonical Camera2Basic transform:
     * bufferRect swapped for 90/270 display rotation, uniform scale to fill
     * (crop overflow, never stretch), rotate upright. Sensor orientation
     * logged for diagnosis; S10e rear 90 / front 270 both take this path.
     */
    private void configureTransform(TextureView view, Size preview, int sensorOrientation, boolean isRear) {
        int viewW = view.getWidth(), viewH = view.getHeight();
        if (viewW == 0 || viewH == 0) return;
        int rotation = getWindowManager().getDefaultDisplay().getRotation();
        Matrix matrix = new Matrix();
        RectF viewRect = new RectF(0, 0, viewW, viewH);
        float cx = viewRect.centerX(), cy = viewRect.centerY();
        if (rotation == Surface.ROTATION_90 || rotation == Surface.ROTATION_270) {
            RectF bufferRect = new RectF(0, 0, preview.getHeight(), preview.getWidth());
            bufferRect.offset(cx - bufferRect.centerX(), cy - bufferRect.centerY());
            matrix.setRectToRect(viewRect, bufferRect, Matrix.ScaleToFit.FILL);
            float scale = Math.max((float) viewH / preview.getHeight(),
                                   (float) viewW / preview.getWidth());
            matrix.postScale(scale, scale, cx, cy);
            matrix.postRotate(90 * (rotation - 2), cx, cy);
        } else if (rotation == Surface.ROTATION_180) {
            matrix.postRotate(180, cx, cy);
        }
        if (!isRear) matrix.postScale(-1, 1, cx, cy); // front mirror, selfie-style
        runOnUiThread(() -> view.setTransform(matrix));
    }

    private void openCamera(TextureView view, String id, boolean isRear) {
        try {
            if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) return;
            CameraCharacteristics chars = manager.getCameraCharacteristics(id);
            Integer so = chars.get(CameraCharacteristics.SENSOR_ORIENTATION);
            int sensor = so == null ? (isRear ? 90 : 270) : so;
            Size preview = choosePreviewSize(chars,
                    view.getWidth() > 0 ? view.getWidth() : 1280,
                    view.getHeight() > 0 ? view.getHeight() : 720);
            if (isRear) { rearSize = preview; rearSensor = sensor; }
            else { frontSize = preview; frontSensor = sensor; }
            log((isRear ? "後置" : "前置") + "預覽：" + preview.getWidth() + "×" + preview.getHeight()
                    + "，感應器方向 " + sensor + "°");
            manager.openCamera(id, new CameraDevice.StateCallback() {
                public void onOpened(CameraDevice cam) {
                    devices.add(cam);
                    try {
                        SurfaceTexture st = view.getSurfaceTexture();
                        st.setDefaultBufferSize(preview.getWidth(), preview.getHeight());
                        configureTransform(view, preview, sensor, isRear);
                        Surface surface = new Surface(st);
                        cam.createCaptureSession(Collections.singletonList(surface),
                            new CameraCaptureSession.StateCallback() {
                                public void onConfigured(CameraCaptureSession session) {
                                    try {
                                        CaptureRequest.Builder req = cam.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                                        req.addTarget(surface);
                                        session.setRepeatingRequest(req.build(), null, handler);
                                        if (isRear) rearOk = true; else frontOk = true;
                                        log((isRear ? "後置" : "前置") + "鏡頭：出畫面 ✅");
                                        verdict();
                                    } catch (Exception e) { log("❌ " + (isRear ? "後置" : "前置") + "預覽失敗：" + e.getMessage()); }
                                }
                                public void onConfigureFailed(CameraCaptureSession s) {
                                    log("❌ " + (isRear ? "後置" : "前置") + "鏡頭 session 設定失敗（可能唔支援同時開）");
                                }
                            }, handler);
                    } catch (Exception e) { log("❌ " + e.getMessage()); }
                }
                public void onDisconnected(CameraDevice cam) { log("⚠️ 鏡頭 ID " + id + " 斷開"); cam.close(); }
                public void onError(CameraDevice cam, int err) {
                    log("❌ 鏡頭 ID " + id + " 開啟失敗，錯誤碼 " + err + "（可能唔支援前後同時開）");
                    cam.close();
                }
            }, handler);
        } catch (Exception e) { log("❌ 開鏡頭失敗：" + e.getMessage()); }
    }

    @Override protected void onDestroy() {
        for (CameraDevice d : devices) d.close();
        if (thread != null) thread.quitSafely();
        super.onDestroy();
    }
}
