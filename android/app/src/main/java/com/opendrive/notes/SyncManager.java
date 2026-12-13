package com.opendrive.notes;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import okhttp3.OkHttpClient;
import org.json.JSONObject;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Automatic LAN-only sync. Notes are pushed and pulled through the Open Drive host whenever this phone and the host are
 * on the same private network: when Wi-Fi connects, shortly after every edit, every few seconds while the app is open,
 * and in the background roughly every 15 minutes. Off the home network nothing is sent anywhere.
 */
public final class SyncManager {
    public enum State { NOT_SET_UP, WAITING_LAN, SEARCHING, SYNCING, OK, ERROR, AUTH }
    private final Context ctx;
    private final ExecutorService exec = Executors.newSingleThreadExecutor();
    private final AtomicBoolean queued = new AtomicBoolean();
    private final Object lock = new Object();
    private final List<Runnable> listeners = new ArrayList<>();
    private volatile boolean foreground;
    private volatile Runnable poller;
    public volatile State state = State.NOT_SET_UP;
    public volatile String detail = "";
    private OkHttpClient client; private String clientCa = "";

    SyncManager(Context c) { ctx = c.getApplicationContext(); }

    void start() {
        ConnectivityManager cm = (ConnectivityManager) ctx.getSystemService(Context.CONNECTIVITY_SERVICE);
        cm.registerDefaultNetworkCallback(new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network n) { request(0); }
            @Override public void onCapabilitiesChanged(Network n, NetworkCapabilities c) { request(500); }
            @Override public void onLost(Network n) { set(State.WAITING_LAN, ""); }
        });
    }

    /** While a screen is visible, check the host every few seconds so edits from other devices show up quickly. */
    public void setForeground(boolean fg) {
        foreground = fg;
        if (fg && poller == null) {
            Runnable r = new Runnable() { public void run() { if (!foreground) { poller = null; return; } request(0); App.main.postDelayed(this, 8000); } };
            poller = r; App.main.postDelayed(r, 8000); request(0);
        }
    }

    public void request(long delayMs) {
        if (!queued.compareAndSet(false, true)) return;
        App.main.postDelayed(() -> exec.execute(() -> { queued.set(false); runNow("request"); }), delayMs);
    }

    public void listen(Runnable r) { synchronized (listeners) { listeners.add(r); } }
    public void unlisten(Runnable r) { synchronized (listeners) { listeners.remove(r); } }
    private void set(State s, String d) { if (state == s && detail.equals(d)) return; state = s; detail = d; List<Runnable> l; synchronized (listeners) { l = new ArrayList<>(listeners); } for (Runnable r : l) App.main.post(r); }

    private boolean onLan() {
        ConnectivityManager cm = (ConnectivityManager) ctx.getSystemService(Context.CONNECTIVITY_SERVICE);
        Network n = cm.getActiveNetwork(); if (n == null) return false;
        NetworkCapabilities c = cm.getNetworkCapabilities(n);
        return c != null && (c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) && !c.hasTransport(NetworkCapabilities.TRANSPORT_VPN);
    }

    public void runNow(String why) {
        runOnce(why);
        // Offline notes waiting? If this phone is on Wi-Fi but the host is not answering yet (network just came up,
        // host still waking), keep retrying until they are on the host.
        if (App.prefs.configured() && App.store.pending() > 0 && onLan() && state != State.OK && state != State.AUTH)
            App.main.postDelayed(() -> request(0), 15000);
    }

    private void runOnce(String why) {
        synchronized (lock) {
            Prefs p = App.prefs;
            if (!p.configured()) { set(State.NOT_SET_UP, ""); return; }
            if (!onLan()) { set(State.WAITING_LAN, ""); return; }
            try {
                if (client == null || !clientCa.equals(p.caPem())) { client = Net.pinned(p.caPem()); clientCa = p.caPem(); }
            } catch (Exception e) { set(State.ERROR, "bad certificate"); return; }
            boolean searched = false;
            for (int attempt = 0; attempt < 2; attempt++) {
                String addr = p.addr();
                if (!Net.isPrivate(addr.contains(":") ? addr.substring(0, addr.lastIndexOf(':')) : addr)) { set(State.ERROR, "address is not on a private network"); return; }
                set(State.SYNCING, "");
                try {
                    sync(new Dav(client, addr, p.email(), p.secret()));
                    p.lastSync(System.currentTimeMillis()); set(State.OK, ""); return;
                } catch (Dav.AuthError e) { set(State.AUTH, ""); return;
                } catch (IOException e) {
                    if (searched) { set(State.ERROR, "host not reachable"); return; }
                    // The host's address may have changed (DHCP): look for it on this network by its certificate fingerprint.
                    searched = true; set(State.SEARCHING, "");
                    Discovery.Found f = Discovery.find(ctx, 5000, p.caFp());
                    if (f == null) { set(State.WAITING_LAN, "host not found on this network"); return; }
                    p.setAddr(f.addr());
                } catch (RuntimeException e) { set(State.ERROR, String.valueOf(e.getMessage())); return; }
            }
        }
    }

    /** One sync pass: deletes, then pushes local edits, then pulls what changed elsewhere. */
    private void sync(Dav dav) throws IOException {
        NoteStore st = App.store;
        Map<String, Long> remote = dav.list();
        boolean changedRemote = false;
        for (String id : st.deletedIds()) { if (remote.containsKey(id)) { dav.delete(id); changedRemote = true; } st.deleteDone(id); }
        for (String id : st.dirtyIds()) {
            Note n = st.get(id); if (n == null) continue;
            Long base = remote.containsKey(id) ? st.rev(id) : null;
            if (!remote.containsKey(id)) st.forgetRev(id);
            Dav.PutResult r = dav.put(id, n.serialize(), n.updated, base);
            changedRemote = true;
            if (!r.conflictPath.isEmpty()) {
                // Another device changed this note at the same time. The host kept both versions; keep the other one as its own note.
                try {
                    Note other = Note.parse(dav.getPath(r.conflictPath));
                    Note copy = Note.blank(); copy.title = other.displayTitle() + " (conflict copy)"; copy.html = other.html; copy.text = other.text; st.save(copy);
                } catch (Exception ignored) { }
                if (r.outcome.equals("conflict-lost")) { try { st.applyRemote(Note.parse(dav.get(id)), r.rev); } catch (Exception e) { st.markSynced(id, r.rev); } }
                else st.markSynced(id, r.rev);
                request(300);
            } else st.markSynced(id, r.rev);
        }
        if (changedRemote) remote = dav.list();
        for (Map.Entry<String, Long> e : remote.entrySet()) {
            String id = e.getKey(); long rev = e.getValue();
            Long have = st.rev(id);
            if (st.isDirty(id) || (have != null && have == rev)) continue;
            try { st.applyRemote(Note.parse(dav.get(id)), rev); } catch (IOException io) { throw io; } catch (Exception bad) { /* not a note file: ignore */ }
        }
        for (String id : st.knownRemoteIds()) if (!remote.containsKey(id) && !st.deletedIds().contains(id)) { if (st.isDirty(id)) st.forgetRev(id); else st.removedOnHost(id); }
    }
}
