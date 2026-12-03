package com.opendrive.notes;

import android.content.Context;
import android.content.SharedPreferences;

public final class Prefs {
    private final SharedPreferences p;
    public Prefs(Context c) { p = c.getSharedPreferences("od", Context.MODE_PRIVATE); }
    public String addr() { return p.getString("addr", ""); }                 // ip:port of the host's HTTPS port
    public String email() { return p.getString("email", ""); }
    public String secret() { return p.getString("secret", ""); }             // the account password (stored under the historic key so existing installs stay signed in)
    public String caPem() { return p.getString("ca", ""); }
    public String caFp() { return p.getString("fp", ""); }
    public String name() { return p.getString("name", ""); }
    public boolean configured() { return !addr().isEmpty() && !email().isEmpty() && !secret().isEmpty() && !caPem().isEmpty(); }
    public void set(String addr, String email, String secret, String ca, String fp, String name) {
        p.edit().putString("addr", addr).putString("email", email).putString("secret", secret).putString("ca", ca).putString("fp", fp).putString("name", name).apply();
    }
    public void setAddr(String a) { p.edit().putString("addr", a).apply(); }
    public String product() { return p.getString("product", "drive"); }
    public void product(String v) { p.edit().putString("product", v).apply(); }
    public void clear() { String pr = product(); p.edit().clear().putString("product", pr).apply(); }
    public long lastSync() { return p.getLong("last", 0); }
    public void lastSync(long t) { p.edit().putLong("last", t).apply(); }
}
