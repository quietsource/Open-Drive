package com.opendrive.notes;

import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.text.Editable;
import android.text.InputType;
import android.text.TextWatcher;
import android.view.Gravity;
import android.view.Menu;
import android.view.MenuItem;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.JavascriptInterface;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.EditText;
import android.widget.HorizontalScrollView;
import android.widget.LinearLayout;
import android.widget.TextView;
import androidx.appcompat.app.AppCompatActivity;
import com.google.android.material.appbar.MaterialToolbar;
import com.google.android.material.button.MaterialButton;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import org.json.JSONObject;

/** Google-Docs-style editor: the page is the same contenteditable editor the web app uses, so formatting round-trips between phone and browser. */
public final class EditorActivity extends AppCompatActivity {
    private Note note; private boolean isNew, webReady;
    private WebView web; private EditText title; private MaterialToolbar bar; private TextView status;
    private final Runnable onStore = this::remoteUpdate;
    private final Runnable onSync = this::showStatus;
    private boolean pendingEdit;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        String id = getIntent().getStringExtra("id");
        note = id == null ? null : App.store.get(id);
        if (note == null) { note = Note.blank(); isNew = true; }
        int pad = dp(12);

        LinearLayout root = new LinearLayout(this); root.setOrientation(LinearLayout.VERTICAL);
        bar = new MaterialToolbar(this); bar.setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material);
        bar.setNavigationOnClickListener(v -> finish());
        bar.getMenu().add(0, 1, 0, "Pin").setShowAsAction(MenuItem.SHOW_AS_ACTION_NEVER);
        bar.getMenu().add(0, 2, 1, "Delete").setShowAsAction(MenuItem.SHOW_AS_ACTION_NEVER);
        bar.setOnMenuItemClickListener(this::menu);
        root.addView(bar, new LinearLayout.LayoutParams(-1, -2));

        title = new EditText(this); title.setHint("Untitled note"); title.setText(note.title); title.setTextSize(22); title.setSingleLine(true);
        title.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES); title.setBackground(null); title.setPadding(dp(20), pad, dp(20), 0);
        title.addTextChangedListener(new TextWatcher() {
            public void beforeTextChanged(CharSequence s, int a, int b, int c) { }
            public void onTextChanged(CharSequence s, int a, int b, int c) { }
            public void afterTextChanged(Editable e) { if (!e.toString().equals(note.title)) { note.title = e.toString(); touch(); } }
        });
        root.addView(title, new LinearLayout.LayoutParams(-1, -2));
        status = new TextView(this); status.setTextSize(12); status.setPadding(dp(20), 0, dp(20), dp(4)); status.setAlpha(.7f);
        root.addView(status, new LinearLayout.LayoutParams(-1, -2));

        web = new WebView(this);
        WebSettings s = web.getSettings(); s.setJavaScriptEnabled(true); s.setAllowFileAccess(false); s.setAllowContentAccess(false); s.setDomStorageEnabled(false); s.setBlockNetworkLoads(true);
        web.setWebViewClient(new WebViewClient() { @Override public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) { return true; } });
        web.addJavascriptInterface(new Bridge(), "Android");
        web.setBackgroundColor(0);
        root.addView(web, new LinearLayout.LayoutParams(-1, 0, 1f));
        root.addView(toolbar(), new LinearLayout.LayoutParams(-1, -2));
        setContentView(root);
        web.loadUrl("file:///android_asset/editor.html");
        if (isNew) title.requestFocus();
    }

    private View toolbar() {
        HorizontalScrollView sv = new HorizontalScrollView(this); sv.setHorizontalScrollBarEnabled(false);
        LinearLayout row = new LinearLayout(this); row.setGravity(Gravity.CENTER_VERTICAL); row.setPadding(dp(8), dp(4), dp(8), dp(4));
        String[][] btns = {{"↶", "undo"}, {"↷", "redo"}, {"B", "bold"}, {"I", "italic"}, {"U", "underline"}, {"S", "strikeThrough"}, {"H1", "h1"}, {"H2", "h2"}, {"¶", "p"},
                {"•", "insertUnorderedList"}, {"1.", "insertOrderedList"}, {"☑", "check"}, {"❝", "quote"}, {"⇤", "justifyLeft"}, {"↔", "justifyCenter"}, {"⇥", "justifyRight"}, {"🔗", "link"}, {"✕", "removeFormat"}};
        for (String[] bt : btns) {
            MaterialButton m = new MaterialButton(this, null, com.google.android.material.R.attr.materialIconButtonStyle);
            m.setText(bt[0]); m.setTextSize(16); m.setMinWidth(dp(44)); m.setMinimumWidth(dp(44)); m.setPadding(0, 0, 0, 0); m.setContentDescription(bt[1]);
            if (bt[1].equals("bold")) m.setTypeface(null, android.graphics.Typeface.BOLD); if (bt[1].equals("italic")) m.setTypeface(null, android.graphics.Typeface.ITALIC);
            m.setOnClickListener(v -> run(bt[1]));
            row.addView(m, new LinearLayout.LayoutParams(dp(46), dp(46)));
        }
        sv.addView(row); return sv;
    }

    private void run(String c) {
        switch (c) {
            case "h1": js("od.cmd('formatBlock','H1')"); break;
            case "h2": js("od.cmd('formatBlock','H2')"); break;
            case "p": js("od.cmd('formatBlock','P')"); break;
            case "quote": js("od.cmd('formatBlock','BLOCKQUOTE')"); break;
            case "check": js("od.checklist()"); break;
            case "link": {
                EditText in = new EditText(this); in.setText("https://"); in.setInputType(InputType.TYPE_TEXT_VARIATION_URI);
                new MaterialAlertDialogBuilder(this).setTitle("Insert link").setView(in).setNegativeButton("Cancel", null)
                        .setPositiveButton("Apply", (d, w) -> js("od.link(" + JSONObject.quote(in.getText().toString().trim()) + ")")).show(); break;
            }
            default: js("od.cmd(" + JSONObject.quote(c) + ")");
        }
    }
    private void js(String code) { if (webReady) web.evaluateJavascript(code, null); }

    private final class Bridge {
        @JavascriptInterface public void ready() { runOnUiThread(() -> { webReady = true; web.evaluateJavascript("od.load(" + JSONObject.quote(note.html) + ")", null); if (!isNew) {} else web.requestFocus(); }); }
        @JavascriptInterface public void changed(String html, String text) { runOnUiThread(() -> { if (!html.equals(note.html)) { note.html = html; note.text = text; touch(); } }); }
        @JavascriptInterface public void openLink(String url) { runOnUiThread(() -> { if (url.startsWith("http://") || url.startsWith("https://") || url.startsWith("mailto:")) startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url))); }); }
    }

    private void touch() {
        isNew = false; pendingEdit = true;
        App.store.save(note);                   // saved on the phone immediately, even with no network
        App.sync.request(1500);                 // and on the host as soon as both are on the same network
        showStatus();
    }
    /** Another device edited this note: show it, unless there are unsaved keystrokes here. */
    private void remoteUpdate() {
        Note latest = App.store.get(note.id);
        if (latest == null || latest.updated == note.updated || App.store.isDirty(note.id)) return;
        note = latest; title.setText(note.title); if (webReady) web.evaluateJavascript("od.load(" + JSONObject.quote(note.html) + ")", null);
    }
    private void showStatus() {
        int pending = App.store.pending();
        SyncManager sm = App.sync;
        String s;
        if (!App.prefs.configured()) s = "Saved on this phone. Set up sync from the notes list.";
        else if (pending > 0) s = sm.state == SyncManager.State.WAITING_LAN ? "Saved on this phone · will sync when you are on your home network" : "Saved on this phone · syncing…";
        else s = "Saved to your drive";
        status.setText(s);
        bar.getMenu().findItem(1).setTitle(note.pinned ? "Unpin" : "Pin");
    }
    private boolean menu(MenuItem m) {
        if (m.getItemId() == 1) { note.pinned = !note.pinned; touch(); }
        else if (m.getItemId() == 2) new MaterialAlertDialogBuilder(this).setTitle("Delete this note?").setMessage("It will also be moved to Open Drive's trash on your host.")
                .setNegativeButton("Cancel", null).setPositiveButton("Delete", (d, w) -> { App.store.delete(note.id); App.sync.request(0); pendingEdit = false; finish(); }).show();
        return true;
    }

    @Override protected void onStart() { super.onStart(); App.store.listen(onStore); App.sync.listen(onSync); App.sync.setForeground(true); showStatus(); }
    @Override protected void onStop() { super.onStop(); App.store.unlisten(onStore); App.sync.unlisten(onSync); App.sync.setForeground(false); if (webReady) web.evaluateJavascript("od.flush()", null); }
    @Override protected void onDestroy() { super.onDestroy(); web.destroy(); }
    private int dp(int v) { return (int) (v * getResources().getDisplayMetrics().density); }
}
