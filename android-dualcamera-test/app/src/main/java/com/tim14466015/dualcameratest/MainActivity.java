package com.tim14466015.dualcameratest;

import android.Manifest;
import android.app.Activity;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.SurfaceTexture;
import android.hardware.camera2.*;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Size;
import android.view.Gravity;
import android.view.Surface;
import android.view.TextureView;
import android.view.ViewGroup;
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
    private boolean rearOk = false, frontOk = false;
    private String rearId, frontId;
    private StringBuilder report = new StringBuilder();

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        rearView = new TextureView(this);
        root.addView(rearView, new FrameLayout.LayoutParams(-1, -1));
        frontView = new TextureView(this);
        FrameLayout.LayoutParams fp = new FrameLayout.LayoutParams(480, 360, Gravity.TOP | Gravity.END);
        fp.setMargins(0, 24, 24, 0);
        root.addView(frontView, fp);
        info = new TextView(this);
        info.setTextColor(Color.WHITE);
        info.setBackgroundColor(0xAA000000);
        info.setTextSize(15);
        info.setPadding(24, 16, 24, 16);
        FrameLayout.LayoutParams ip = new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.START);
        root.addView(info, ip);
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
        report.append(s).append("\n");
        runOnUiThread(() -> info.setText(report.toString().trim()));
    }

    private void verdict() {
        if (rearOk && frontOk) log("✅ 成功：前後鏡頭同時出畫面！");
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
        if (view.isAvailable()) openCamera(view, id, isRear);
        else view.setSurfaceTextureListener(new TextureView.SurfaceTextureListener() {
            public void onSurfaceTextureAvailable(SurfaceTexture s, int w, int h) { openCamera(view, id, isRear); }
            public void onSurfaceTextureSizeChanged(SurfaceTexture s, int w, int h) {}
            public boolean onSurfaceTextureDestroyed(SurfaceTexture s) { return true; }
            public void onSurfaceTextureUpdated(SurfaceTexture s) {}
        });
    }

    private void openCamera(TextureView view, String id, boolean isRear) {
        try {
            if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) return;
            manager.openCamera(id, new CameraDevice.StateCallback() {
                public void onOpened(CameraDevice cam) {
                    devices.add(cam);
                    try {
                        SurfaceTexture st = view.getSurfaceTexture();
                        st.setDefaultBufferSize(1280, 720);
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
