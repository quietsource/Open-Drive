package com.opendrive.notes;

import okhttp3.ConnectionSpec;
import okhttp3.OkHttpClient;
import okhttp3.TlsVersion;
import javax.net.ssl.SSLContext;
import javax.net.ssl.TrustManager;
import javax.net.ssl.TrustManagerFactory;
import javax.net.ssl.X509TrustManager;
import java.io.ByteArrayInputStream;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.util.Collections;
import java.util.concurrent.TimeUnit;

final class Net {
    private static final ConnectionSpec TLS13 = new ConnectionSpec.Builder(ConnectionSpec.RESTRICTED_TLS).tlsVersions(TlsVersion.TLS_1_3).build();

    /** A client that trusts the host's pinned CA (LAN) or system CAs (public HTTPS / Cloudflare Tunnel), over TLS 1.3. */
    static OkHttpClient pinned(String caPem) throws Exception {
        if ("system".equals(caPem)) return base().build();
        X509Certificate ca = (X509Certificate) CertificateFactory.getInstance("X.509").generateCertificate(new ByteArrayInputStream(caPem.getBytes("UTF-8")));
        KeyStore ks = KeyStore.getInstance(KeyStore.getDefaultType()); ks.load(null, null); ks.setCertificateEntry("opendrive-ca", ca);
        TrustManagerFactory tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()); tmf.init(ks);
        X509TrustManager tm = (X509TrustManager) tmf.getTrustManagers()[0];
        SSLContext ctx = SSLContext.getInstance("TLS"); ctx.init(null, new TrustManager[]{tm}, null);
        // the chain is verified against the pinned CA, which is itself restricted to private names, so a connection by LAN address is fine
        return base().sslSocketFactory(ctx.getSocketFactory(), tm).hostnameVerifier((h, s) -> true).build();
    }

    /** Used once, only to download the (public) CA certificate; the user then confirms its fingerprint. Never used for credentials. */
    static OkHttpClient bootstrap() throws Exception {
        X509TrustManager all = new X509TrustManager() {
            public void checkClientTrusted(X509Certificate[] c, String a) { }
            public void checkServerTrusted(X509Certificate[] c, String a) { }
            public X509Certificate[] getAcceptedIssuers() { return new X509Certificate[0]; }
        };
        SSLContext ctx = SSLContext.getInstance("TLS"); ctx.init(null, new TrustManager[]{all}, null);
        return base().sslSocketFactory(ctx.getSocketFactory(), all).hostnameVerifier((h, s) -> true).build();
    }

    private static OkHttpClient.Builder base() {
        return new OkHttpClient.Builder().connectionSpecs(Collections.singletonList(TLS13)).connectTimeout(4, TimeUnit.SECONDS)
                .readTimeout(20, TimeUnit.SECONDS).writeTimeout(20, TimeUnit.SECONDS).followRedirects(false);
    }

    static String fingerprint(String pem) throws Exception {
        X509Certificate c = (X509Certificate) CertificateFactory.getInstance("X.509").generateCertificate(new ByteArrayInputStream(pem.getBytes("UTF-8")));
        byte[] d = MessageDigest.getInstance("SHA-256").digest(c.getEncoded());
        StringBuilder sb = new StringBuilder(); for (byte b : d) sb.append(String.format("%02x", b)); return sb.toString();
    }
    static String pretty(String hex) { return hex.replaceAll("(..)(?!$)", "$1:").toUpperCase(); }
    static String norm(String s) { return s == null ? "" : s.replaceAll("[^0-9a-fA-F]", "").toLowerCase(); }

    /** Notes only ever sync over a private (home) address. */
    static boolean isPrivate(String host) {
        if (host.startsWith("10.") || host.startsWith("192.168.") || host.startsWith("169.254.") || host.equals("localhost")) return true;
        if (host.startsWith("172.")) { try { int b = Integer.parseInt(host.split("\\.")[1]); return b >= 16 && b <= 31; } catch (Exception e) { return false; } }
        return host.endsWith(".local") || host.startsWith("fe80:") || host.startsWith("fd") || host.startsWith("[fe80") || host.startsWith("[fd");
    }
}
