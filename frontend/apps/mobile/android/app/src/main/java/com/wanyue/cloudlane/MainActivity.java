package com.wanyue.cloudlane;

import android.os.Build;
import android.view.WindowManager;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.TextView;
import android.view.Gravity;
import com.getcapacitor.BridgeActivity;

public class MainActivity extends BridgeActivity {
    private FrameLayout cover;
    private boolean active;
    private boolean wasBackgrounded;
    private boolean protectedBackground() { return getPreferences(MODE_PRIVATE).getBoolean("backgroundProtection", true); }

    @Override public void onCreate(android.os.Bundle savedInstanceState) {
        registerPlugin(FileExportPlugin.class);
        super.onCreate(savedInstanceState);
        applyProtection();
    }

    public void setPrivacyProtection(boolean enabled) {
        getPreferences(MODE_PRIVATE).edit().putBoolean("backgroundProtection", enabled).apply();
        applyProtection();
    }

    private void applyProtection() {
        if (Build.VERSION.SDK_INT >= 33) {
            setRecentsScreenshotEnabled(!protectedBackground());
        } else if (protectedBackground()) {
            // Older Android has no separate Recents control; secure the entire window.
            getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        } else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
    }

    private void coverWindow() {
        if (!protectedBackground() || cover != null) return;
        cover = new FrameLayout(this);
        cover.setBackgroundColor(android.graphics.Color.rgb(24, 29, 38));
        cover.setClickable(true);
        TextView label = new TextView(this);
        label.setText("Cloudlane");
        label.setTextSize(26);
        label.setTextColor(android.graphics.Color.WHITE);
        FrameLayout.LayoutParams textParams = new FrameLayout.LayoutParams(-2, -2, Gravity.CENTER);
        cover.addView(label, textParams);
        ((ViewGroup)getWindow().getDecorView()).addView(cover, new ViewGroup.LayoutParams(-1, -1));
    }

    @Override public void onPause() {
        active = false;
        coverWindow();
        super.onPause();
    }

    @Override public void onStop() {
        wasBackgrounded = true;
        if (getBridge() != null && getBridge().getWebView() != null) getBridge().getWebView().evaluateJavascript("window.dispatchEvent(new Event('cloudlane-native-background'))", null);
        super.onStop();
    }

    @Override public void onResume() {
        super.onResume();
        active = true;
        if (getBridge() != null && getBridge().getWebView() != null) {
            getBridge().getWebView().evaluateJavascript("window.dispatchEvent(new CustomEvent('cloudlane-native-active',{detail:{backgrounded:" + wasBackgrounded + "}}))", null);
            wasBackgrounded = false;
        }
    }

    public void acknowledgePrivacyReady() {
        if (!active || cover == null) return;
        ((ViewGroup)cover.getParent()).removeView(cover);
        cover = null;
    }
}
