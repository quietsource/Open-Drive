package com.opendrive.notes;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/** Finds an Open Drive host on the current network (mDNS / DNS-SD: _opendrive._tcp). Nothing leaves the local network. */
final class Discovery {
    static final class Found { String ip, name, fp; int port; String addr() { return ip + ":" + port; } }

    /** Blocks up to timeoutMs. If wantFp is given, only a host advertising that CA fingerprint counts. */
    static Found find(Context c, long timeoutMs, String wantFp) {
        NsdManager nsd = (NsdManager) c.getSystemService(Context.NSD_SERVICE);
        AtomicReference<Found> res = new AtomicReference<>(); CountDownLatch done = new CountDownLatch(1);
        final boolean[] busy = {false};
        NsdManager.DiscoveryListener dl = new NsdManager.DiscoveryListener() {
            public void onStartDiscoveryFailed(String t, int e) { done.countDown(); }
            public void onStopDiscoveryFailed(String t, int e) { }
            public void onDiscoveryStarted(String t) { }
            public void onDiscoveryStopped(String t) { }
            public void onServiceLost(NsdServiceInfo s) { }
            public void onServiceFound(NsdServiceInfo s) {
                synchronized (busy) { if (busy[0] || res.get() != null) return; busy[0] = true; }
                nsd.resolveService(s, new NsdManager.ResolveListener() {
                    public void onResolveFailed(NsdServiceInfo i, int e) { synchronized (busy) { busy[0] = false; } }
                    public void onServiceResolved(NsdServiceInfo i) {
                        try {
                            Found f = new Found(); f.ip = i.getHost().getHostAddress(); f.port = i.getPort(); f.name = i.getServiceName();
                            Map<String, byte[]> a = i.getAttributes(); if (a.get("fp") != null) f.fp = new String(a.get("fp"), StandardCharsets.UTF_8);
                            if (a.get("port") != null) { try { f.port = Integer.parseInt(new String(a.get("port"), StandardCharsets.UTF_8)); } catch (Exception ignored) { } }
                            boolean v6 = f.ip.contains(":");
                            if (!v6 && (wantFp == null || Net.norm(wantFp).equals(Net.norm(f.fp)))) { res.set(f); done.countDown(); }
                        } catch (Exception ignored) { }
                        synchronized (busy) { busy[0] = false; }
                    }
                });
            }
        };
        try {
            nsd.discoverServices("_opendrive._tcp", NsdManager.PROTOCOL_DNS_SD, dl);
            done.await(timeoutMs, TimeUnit.MILLISECONDS);
        } catch (Exception ignored) { } finally { try { nsd.stopServiceDiscovery(dl); } catch (Exception ignored) { } }
        return res.get();
    }
}
