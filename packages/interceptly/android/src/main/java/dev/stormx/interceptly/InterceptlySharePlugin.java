package dev.stormx.interceptly;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;

import androidx.annotation.NonNull;
import androidx.core.content.FileProvider;

import java.io.File;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

public final class InterceptlySharePlugin
        implements FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
    private MethodChannel channel;
    private Activity activity;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        channel = new MethodChannel(binding.getBinaryMessenger(), "dev.stormx.interceptly/share");
        channel.setMethodCallHandler(this);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
        channel = null;
    }

    @Override
    public void onAttachedToActivity(@NonNull ActivityPluginBinding binding) {
        activity = binding.getActivity();
    }

    @Override
    public void onReattachedToActivityForConfigChanges(@NonNull ActivityPluginBinding binding) {
        onAttachedToActivity(binding);
    }

    @Override
    public void onDetachedFromActivityForConfigChanges() {
        onDetachedFromActivity();
    }

    @Override
    public void onDetachedFromActivity() {
        activity = null;
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        if (!"shareFile".equals(call.method)) {
            result.notImplemented();
            return;
        }
        String path = call.argument("path");
        if (path == null || path.isEmpty()) {
            result.error("INVALID_ARGS", "Missing file path", null);
            return;
        }
        File file = new File(path);
        if (!file.exists()) {
            result.error("FILE_NOT_FOUND", "File does not exist: " + path, null);
            return;
        }
        Activity host = activity;
        if (host == null) {
            result.error("NO_ACTIVITY", "No attached activity", null);
            return;
        }
        try {
            String authority = host.getPackageName() + ".interceptly.fileprovider";
            Uri uri = FileProvider.getUriForFile(host, authority, file);
            String mimeType = call.argument("mimeType");
            String subject = call.argument("subject");
            String text = call.argument("text");

            Intent send = new Intent(Intent.ACTION_SEND);
            send.setType(mimeType == null ? "*/*" : mimeType);
            send.putExtra(Intent.EXTRA_STREAM, uri);
            if (subject != null) {
                send.putExtra(Intent.EXTRA_SUBJECT, subject);
            }
            if (text != null) {
                send.putExtra(Intent.EXTRA_TEXT, text);
            }
            send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            host.startActivity(Intent.createChooser(send, subject));
            result.success(true);
        } catch (Exception e) {
            result.error("SHARE_FAILED", e.getMessage(), null);
        }
    }
}
