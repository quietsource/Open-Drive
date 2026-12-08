package com.opendrive.notes;

import android.content.Intent;
import android.os.Bundle;
import android.text.InputType;
import android.view.View;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import androidx.appcompat.app.AppCompatActivity;
import com.google.android.material.appbar.MaterialToolbar;
import com.google.android.material.button.MaterialButton;
import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import com.google.android.material.textfield.TextInputEditText;
import com.google.android.material.textfield.TextInputLayout;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;

/** Connect to the Open Drive host once. After that, sync is automatic whenever this phone is on the same network. */
public final class SetupActivity extends AppCompatActivity {
    private TextInputEditText addr, email, secret; private TextView msg; private MaterialButton go, find;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        LinearLayout col = new LinearLayout(this); col.setOrientation(LinearLayout.VERTICAL);
        MaterialToolbar bar = new MaterialToolbar(this); bar.setTitle("Connect to your Open Drive"); bar.setNavigationIcon(androidx.appcompat.R.drawable.abc_ic_ab_back_material); bar.setNavigationOnClickListener(v -> finish());
        col.addView(bar);
        LinearLayout f = new LinearLayout(this); f.setOrientation(LinearLayout.VERTICAL); f.setPadding(dp(20), dp(8), dp(20), dp(20));
        TextView intro = new TextView(this); intro.setTextSize(14);
        intro.setText("Connect to your Open Drive from your home network or anywhere in the world via your Cloudflare Tunnel URL.\n\nSign in with the same email and password you use in Open Drive on the web.");
        f.addView(intro);
        addr = field(f, "Cloudflare Tunnel URL or host address (e.g. example.trycloudflare.com)", InputType.TYPE_TEXT_VARIATION_URI); addr.setText(App.prefs.addr());
        find = new MaterialButton(this, null, com.google.android.material.R.attr.materialButtonOutlinedStyle); find.setText("Find my host on this network"); find.setOnClickListener(v -> discover());
        f.addView(find);
        email = field(f, "Email", InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS); email.setText(App.prefs.email());
        secret = field(f, "Password", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        msg = new TextView(this); msg.setPadding(0, dp(12), 0, dp(4)); f.addView(msg);
        go = new MaterialButton(this); go.setText("Connect"); go.setOnClickListener(v -> connect()); f.addView(go);
        if (App.prefs.configured()) {
            MaterialButton off = new MaterialButton(this, null, com.google.android.material.R.attr.borderlessButtonStyle); off.setText("Disconnect (keep notes on this phone)");
            off.setOnClickListener(v -> { App.prefs.clear(); App.sync.request(0); finish(); }); f.addView(off);
        }
        ScrollView sv = new ScrollView(this); sv.addView(f); col.addView(sv, new LinearLayout.LayoutParams(-1, 0, 1f));
        setContentView(col);
        androidx.core.view.ViewCompat.setOnApplyWindowInsetsListener(col, (v, in) -> { androidx.core.graphics.Insets i = in.getInsets(androidx.core.view.WindowInsetsCompat.Type.systemBars() | androidx.core.view.WindowInsetsCompat.Type.ime()); v.setPadding(i.left, i.top, i.right, i.bottom); return in; });
    }
    private TextInputEditText field(LinearLayout parent, String hint, int type) {
        TextInputLayout l = new TextInputLayout(this); l.setHint(hint); TextInputEditText e = new TextInputEditText(l.getContext()); e.setInputType(type); e.setSingleLine(true);
        l.addView(e); LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(-1, -2); p.topMargin = dp(12); parent.addView(l, p); return e;
    }

    private void discover() {
        msg.setText("Looking…"); find.setEnabled(false);
        new Thread(() -> {
            Discovery.Found f = Discovery.find(this, 6000, null);
            runOnUiThread(() -> { find.setEnabled(true); if (f == null) msg.setText("Not found. Make sure this phone is on the same Wi-Fi as the host, or type the address."); else { addr.setText(f.addr()); msg.setText("Found " + f.name + " at " + f.addr()); } });
        }).start();
    }

    /** Accepts what people actually paste: a bare ip:port, or a full URL with scheme, path and trailing slash. */
    static String normalizeAddress(String raw) {
        String a = raw == null ? "" : raw.trim();
        a = a.replaceFirst("(?i)^https?://", "");
        int slash = a.indexOf('/');
        if (slash >= 0) a = a.substring(0, slash);
        return a.replaceFirst(":+$", "").trim();
    }

    private void connect() {
        String a = normalizeAddress(String.valueOf(addr.getText())), em = String.valueOf(email.getText()).trim(), pw = String.valueOf(secret.getText());
        if (em.isEmpty() || pw.isEmpty()) { msg.setText("Enter your email and password."); return; }
        go.setEnabled(false); msg.setText("Connecting…");
        new Thread(() -> {
            try {
                String address = a;
                Discovery.Found found = null;
                if (address.isEmpty()) { found = Discovery.find(this, 6000, null); if (found == null) throw new Exception("Could not find a host on this network. Type its address."); address = found.addr(); }
                String hostOnly = address.contains(":") ? address.substring(0, address.lastIndexOf(':')) : address;
                if (!address.contains(":")) address += Net.isPrivate(hostOnly) ? ":7778" : ":443";
                String host = address.substring(0, address.lastIndexOf(':'));
                if (!Net.isPrivate(host)) {
                    // Public HTTPS (e.g. Cloudflare Tunnel *.trycloudflare.com): sign in directly using system TLS
                    finish(address, em, pw, "system", "system", "");
                    return;
                }
                String ca;
                OkHttpClient boot = Net.bootstrap();
                try (Response r = boot.newCall(new Request.Builder().url("https://" + address + "/.well-known/opendrive-ca.pem").build()).execute()) {
                    if (r.code() != 200) throw new Exception("That address did not answer like Open Drive (" + r.code() + ").");
                    ca = r.body().string();
                }
                String fp = Net.fingerprint(ca);
                final String fAddr = address, fCa = ca, fFp = fp; final String name = found != null ? found.name : "";
                final boolean advertised = found != null && Net.norm(found.fp).equals(Net.norm(fp));
                runOnUiThread(() -> confirm(fAddr, em, pw, fCa, fFp, name, advertised));
            } catch (Exception e) { runOnUiThread(() -> { go.setEnabled(true); msg.setText(e.getMessage()); }); }
        }).start();
    }

    private void confirm(String address, String em, String pw, String ca, String fp, String name, boolean advertised) {
        new MaterialAlertDialogBuilder(this).setTitle("Trust this Open Drive host?")
                .setMessage("Its certificate fingerprint is:\n\n" + Net.pretty(fp).substring(0, 47) + "…\n\n" + (advertised ? "It matches what the host announced on your network. " : "") + "In Open Drive on the host (or the pairing page) check that it starts the same way.")
                .setNegativeButton("Cancel", (d, w) -> { go.setEnabled(true); msg.setText(""); })
                .setPositiveButton("Trust and connect", (d, w) -> finish(address, em, pw, ca, fp, name)).setCancelable(false).show();
    }

    private void finish(String address, String em, String pw, String ca, String fp, String name) {
        new Thread(() -> {
            try {
                new Dav(Net.pinned(ca), address, em, pw).check();
                App.prefs.set(address, em, pw, ca, fp, name);
                runOnUiThread(() -> { App.sync.request(0); startActivity(new Intent(this, HomeActivity.class)); finish(); });
            } catch (Dav.AuthError e) { runOnUiThread(() -> { go.setEnabled(true); msg.setText("Wrong email or password. Use the same email and password you sign in with in Open Drive on the web."); });
            } catch (Exception e) { runOnUiThread(() -> { go.setEnabled(true); msg.setText("Could not sign in: " + e.getMessage()); }); }
        }).start();
    }
    private int dp(int v) { return (int) (v * getResources().getDisplayMetrics().density); }
}
