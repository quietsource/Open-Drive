package com.opendrive.notes;

import android.annotation.SuppressLint;
import android.content.ContentValues;
import android.content.Intent;
import android.graphics.Bitmap;
import android.net.Uri;
import android.os.Bundle;
import android.os.Environment;
import android.provider.MediaStore;
import android.net.http.SslError;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.*;
import android.widget.FrameLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;
import androidx.activity.OnBackPressedCallback;
import androidx.appcompat.app.AppCompatActivity;
import com.google.android.material.button.MaterialButton;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;
import java.io.ByteArrayInputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;

/**
 * Open Drive itself: the full web interface (files, sharing, trash, settings, administration), inside the app.
 * It only ever talks to the configured host, over TLS 1.3, trusting only that host's own certificate authority.
 */
public final class DriveActivity extends AppCompatActivity {
    private WebView web; private ProgressBar progress; private View offline; private TextView offMsg;
    private ValueCallback<Uri[]> chooser; private String host, base; private X509Certificate ca; private boolean failed;

    @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        App.prefs.product("drive");
        try { ca = (X509Certificate) CertificateFactory.getInstance("X.509").generateCertificate(new ByteArrayInputStream(App.prefs.caPem().getBytes("UTF-8"))); } catch (Exception e) { ca = null; }
        FrameLayout root = new FrameLayout(this);
        web = new WebView(this);
        WebSettings s = web.getSettings(); s.setJavaScriptEnabled(true); s.setDomStorageEnabled(true); s.setAllowFileAccess(false); s.setAllowContentAccess(false);
        s.setMediaPlaybackRequiresUserGesture(true); s.setUserAgentString(s.getUserAgentString() + " OpenDriveAndroid/1.0"); s.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        CookieManager.getInstance().setAcceptCookie(true); CookieManager.getInstance().setAcceptThirdPartyCookies(web, false);
        web.addJavascriptInterface(new Object() {
            @JavascriptInterface public void openNotes() { runOnUiThread(() -> { App.prefs.product("notes"); startActivity(new Intent(DriveActivity.this, NotesActivity.class).addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)); }); }
        }, "OpenDriveApp");
        web.setWebViewClient(new WebViewClient() {
            @Override public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) {
                Uri u = r.getUrl();
                if (ours(u)) return false;
                if ("http".equals(u.getScheme()) || "https".equals(u.getScheme()) || "mailto".equals(u.getScheme())) { try { startActivity(new Intent(Intent.ACTION_VIEW, u)); } catch (Exception ignored) { } }
                return true;
            }
            @Override public void onPageStarted(WebView v, String url, Bitmap f) { failed = false; progress.setVisibility(View.VISIBLE); }
            @Override public void onPageFinished(WebView v, String url) { progress.setVisibility(View.GONE); if (!failed) offline.setVisibility(View.GONE); }
            @Override public void onReceivedError(WebView v, WebResourceRequest r, WebResourceError e) { if (r.isForMainFrame()) { failed = true; showOffline("Can't reach your Open Drive host.\nAre you on your home network?"); } }
            @Override public void onReceivedSslError(WebView v, SslErrorHandler h, SslError e) {
                // Accept only a certificate issued by the pinned host CA, for the configured host. Everything else is refused.
                try {
                    X509Certificate leaf = e.getCertificate().getX509Certificate();
                    leaf.checkValidity(); leaf.verify(ca.getPublicKey());
                    if (ca != null && Uri.parse(e.getUrl()).getHost().equals(host) && e.getPrimaryError() != SslError.SSL_EXPIRED) { h.proceed(); return; }
                } catch (Exception ignored) { }
                h.cancel(); failed = true; showOffline("The host's certificate is not the one you trusted.\nOpen Drive refused to connect.");
            }
        });
        web.setWebChromeClient(new WebChromeClient() {
            @Override public void onProgressChanged(WebView v, int p) { progress.setProgress(p); }
            @Override public boolean onShowFileChooser(WebView v, ValueCallback<Uri[]> cb, FileChooserParams p) {
                if (chooser != null) chooser.onReceiveValue(null); chooser = cb;
                try { startActivityForResult(p.createIntent(), 41); } catch (Exception e) { chooser = null; return false; }
                return true;
            }
        });
        web.setDownloadListener((url, ua, cd, mime, len) -> download(url, ua, cd, mime));
        root.addView(web, new FrameLayout.LayoutParams(-1, -1));
        progress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal); progress.setMax(100); progress.setVisibility(View.GONE);
        root.addView(progress, new FrameLayout.LayoutParams(-1, dp(3), Gravity.TOP));

        FrameLayout off = new FrameLayout(this); off.setVisibility(View.GONE); off.setClickable(true); off.setBackgroundColor(com.google.android.material.color.MaterialColors.getColor(this, com.google.android.material.R.attr.colorSurface, 0xFFFFFFFF));
        offMsg = new TextView(this); offMsg.setGravity(Gravity.CENTER); offMsg.setTextSize(16); offMsg.setPadding(dp(32), 0, dp(32), dp(120));
        off.addView(offMsg, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
        android.widget.LinearLayout btns = new android.widget.LinearLayout(this); btns.setOrientation(android.widget.LinearLayout.VERTICAL); btns.setGravity(Gravity.CENTER_HORIZONTAL);
        MaterialButton retry = new MaterialButton(this); retry.setText("Try again"); retry.setOnClickListener(v -> load());
        MaterialButton notes = new MaterialButton(this, null, com.google.android.material.R.attr.materialButtonOutlinedStyle); notes.setText("Open Notes (works offline)"); notes.setOnClickListener(v -> AppSwitcher.show(this, "drive"));
        MaterialButton cfg = new MaterialButton(this, null, com.google.android.material.R.attr.borderlessButtonStyle); cfg.setText("Connection settings"); cfg.setOnClickListener(v -> startActivity(new Intent(this, SetupActivity.class)));
        btns.addView(retry); btns.addView(notes); btns.addView(cfg);
        off.addView(btns, new FrameLayout.LayoutParams(-2, -2, Gravity.CENTER | Gravity.BOTTOM)); ((FrameLayout.LayoutParams) btns.getLayoutParams()).bottomMargin = dp(80);
        root.addView(off, new FrameLayout.LayoutParams(-1, -1)); offline = off;
        setContentView(root);
        androidx.core.view.ViewCompat.setOnApplyWindowInsetsListener(root, (v, in) -> { androidx.core.graphics.Insets i = in.getInsets(androidx.core.view.WindowInsetsCompat.Type.systemBars() | androidx.core.view.WindowInsetsCompat.Type.ime()); v.setPadding(i.left, i.top, i.right, i.bottom); return in; });
        getOnBackPressedDispatcher().addCallback(this, new OnBackPressedCallback(true) { public void handleOnBackPressed() { if (web.canGoBack() && !failed) web.goBack(); else moveTaskToBack(true); } });
        load();
    }

    private void load() {
        String a = App.prefs.addr();
        if (ca == null || a.isEmpty()) { startActivity(new Intent(this, SetupActivity.class)); return; }
        host = a.contains(":") ? a.substring(0, a.lastIndexOf(':')) : a; base = "https://" + a + "/";
        if (!Net.isPrivate(host)) { showOffline("Open Drive only connects to hosts on your home network."); return; }
        offline.setVisibility(View.GONE); web.loadUrl(base);
    }
    private void showOffline(String m) { offMsg.setText(m); offline.setVisibility(View.VISIBLE); progress.setVisibility(View.GONE); }
    private boolean ours(Uri u) { return "https".equals(u.getScheme()) && host != null && host.equals(u.getHost()) && (u.getPort() == -1 ? 443 : u.getPort()) == portOf(); }
    private int portOf() { String a = App.prefs.addr(); try { return Integer.parseInt(a.substring(a.lastIndexOf(':') + 1)); } catch (Exception e) { return 443; } }

    /** Downloads go through the app (cookies from the signed-in page, pinned certificate) into the phone's Downloads folder. */
    private void download(String url, String ua, String cd, String mime) {
        Uri u = Uri.parse(url);
        if (!ours(u)) { Toast.makeText(this, "Download blocked: not from your Open Drive host", Toast.LENGTH_LONG).show(); return; }
        String name = URLUtil.guessFileName(url, cd, mime); String cookie = CookieManager.getInstance().getCookie(url);
        Toast.makeText(this, "Downloading " + name + "…", Toast.LENGTH_SHORT).show();
        new Thread(() -> {
            try {
                OkHttpClient c = Net.pinned(App.prefs.caPem()).newBuilder().readTimeout(120, java.util.concurrent.TimeUnit.SECONDS).build();
                Request.Builder rq = new Request.Builder().url(url).header("User-Agent", ua); if (cookie != null) rq.header("Cookie", cookie);
                try (Response r = c.newCall(rq.build()).execute()) {
                    if (!r.isSuccessful()) throw new Exception("host answered " + r.code());
                    ContentValues v = new ContentValues(); v.put(MediaStore.Downloads.DISPLAY_NAME, name); v.put(MediaStore.Downloads.MIME_TYPE, mime == null || mime.isEmpty() ? "application/octet-stream" : mime);
                    v.put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Open Drive"); v.put(MediaStore.Downloads.IS_PENDING, 1);
                    Uri out = getContentResolver().insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v);
                    try (InputStream in = r.body().byteStream(); OutputStream os = getContentResolver().openOutputStream(out)) { byte[] buf = new byte[64 * 1024]; int n; while ((n = in.read(buf)) > 0) os.write(buf, 0, n); }
                    v.clear(); v.put(MediaStore.Downloads.IS_PENDING, 0); getContentResolver().update(out, v, null, null);
                }
                runOnUiThread(() -> Toast.makeText(this, "Saved to Downloads/Open Drive: " + name, Toast.LENGTH_LONG).show());
            } catch (Exception e) { runOnUiThread(() -> Toast.makeText(this, "Download failed: " + e.getMessage(), Toast.LENGTH_LONG).show()); }
        }).start();
    }

    @Override protected void onActivityResult(int req, int res, Intent data) {
        if (req == 41 && chooser != null) { chooser.onReceiveValue(WebChromeClient.FileChooserParams.parseResult(res, data)); chooser = null; }
        else super.onActivityResult(req, res, data);
    }
    @Override protected void onStart() { super.onStart(); App.prefs.product("drive"); App.sync.setForeground(false); }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); }
    @Override protected void onDestroy() { super.onDestroy(); web.destroy(); }
    private int dp(int v) { return (int) (v * getResources().getDisplayMetrics().density); }
}
