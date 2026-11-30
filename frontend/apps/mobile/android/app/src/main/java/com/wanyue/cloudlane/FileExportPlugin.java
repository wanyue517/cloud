package com.wanyue.cloudlane;

import android.app.Activity;
import android.content.Intent;
import androidx.activity.result.ActivityResult;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.ActivityCallback;
import com.getcapacitor.annotation.CapacitorPlugin;
import java.io.File;
import java.io.FileInputStream;
import java.io.OutputStream;
import java.util.UUID;

@CapacitorPlugin(name = "FileExport")
public class FileExportPlugin extends Plugin {
    @PluginMethod public void setPrivacyProtection(PluginCall call) {
        getActivity().runOnUiThread(() -> {
            ((MainActivity)getActivity()).setPrivacyProtection(call.getBoolean("enabled", true));
            call.resolve();
        });
    }

    @PluginMethod public void privacyReady(PluginCall call) {
        getActivity().runOnUiThread(() -> {
            ((MainActivity)getActivity()).acknowledgePrivacyReady();
            call.resolve();
        });
    }

    private File source(PluginCall call) throws Exception {
        String session = call.getString("sessionId");
        String name = call.getString("filename");
        if (session == null || name == null || name.isEmpty() || name.equals(".") || name.equals("..")
                || !new File(name).getName().equals(name)) throw new IllegalArgumentException("文件路径无效");
        UUID.fromString(session);
        File root = new File(getContext().getCacheDir(), "cloudlane-export/" + session).getCanonicalFile();
        File file = new File(root, name).getCanonicalFile();
        if (!root.equals(file.getParentFile()) || !file.isFile()) throw new IllegalArgumentException("待保存文件不存在");
        return file;
    }

    @PluginMethod public void exportFile(PluginCall call) {
        try {
            File file = source(call);
            Intent intent = new Intent(Intent.ACTION_CREATE_DOCUMENT);
            intent.addCategory(Intent.CATEGORY_OPENABLE);
            intent.setType(call.getString("mimeType", "application/octet-stream"));
            intent.putExtra(Intent.EXTRA_TITLE, file.getName());
            startActivityForResult(call, intent, "exportResult");
        } catch (Exception e) { call.reject("无法打开文件保存面板", e); }
    }

    @ActivityCallback private void exportResult(PluginCall call, ActivityResult result) {
        if (call == null) return;
        if (result.getResultCode() != Activity.RESULT_OK || result.getData() == null || result.getData().getData() == null) {
            JSObject data = new JSObject(); data.put("saved", false); call.resolve(data); return;
        }
        android.net.Uri uri = result.getData().getData();
        new Thread(() -> {
            try (FileInputStream in = new FileInputStream(source(call));
                 OutputStream out = getContext().getContentResolver().openOutputStream(uri, "w")) {
                if (out == null) throw new java.io.IOException("无法写入文件");
                byte[] buffer = new byte[65536]; int n;
                while ((n = in.read(buffer)) != -1) out.write(buffer, 0, n);
                out.flush();
                JSObject data = new JSObject(); data.put("saved", true); call.resolve(data);
            } catch (Exception e) {
                try { getContext().getContentResolver().delete(uri, null, null); } catch (Exception ignored) {}
                call.reject("文件保存失败", e);
            }
        }).start();
    }
}
