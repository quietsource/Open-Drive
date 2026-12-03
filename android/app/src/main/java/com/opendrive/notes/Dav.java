package com.opendrive.notes;

import okhttp3.*;
import org.json.JSONObject;
import org.w3c.dom.Document;
import org.w3c.dom.Element;
import org.w3c.dom.NodeList;
import javax.xml.parsers.DocumentBuilderFactory;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;

/** The Open Drive WebDAV endpoint, used as the notes sync transport (same server-side engine as the web app: revisions, conflicts, versions, trash). */
final class Dav {
    static final class PutResult { long rev; String outcome = ""; String conflictPath = ""; }
    private static final MediaType JSON = MediaType.get("application/json");
    private final OkHttpClient http; private final String addr, auth;

    Dav(OkHttpClient http, String addr, String email, String secret) { this.http = http; this.addr = addr; this.auth = Credentials.basic(email, secret); }

    private HttpUrl.Builder url() { return new HttpUrl.Builder().scheme("https").host(addr.contains(":") ? addr.substring(0, addr.lastIndexOf(':')) : addr).port(addr.contains(":") ? Integer.parseInt(addr.substring(addr.lastIndexOf(':') + 1)) : 443).addPathSegment("dav"); }
    private HttpUrl note(String id) { return url().addPathSegment("Notes").addPathSegment(id + ".odnote").build(); }
    private Request.Builder rb(HttpUrl u) { return new Request.Builder().url(u).header("Authorization", auth); }

    /** id -> revision, for every note on the host. Creates the Notes folder the first time. */
    Map<String, Long> list() throws IOException {
        HttpUrl dir = url().addPathSegment("Notes").addPathSegment("").build();
        for (int attempt = 0; attempt < 2; attempt++) {
            try (Response r = http.newCall(rb(dir).header("Depth", "1").method("PROPFIND", RequestBody.create("<?xml version=\"1.0\"?><propfind xmlns=\"DAV:\"><prop><getetag/><resourcetype/></prop></propfind>", MediaType.get("text/xml"))).build()).execute()) {
                if (r.code() == 401) throw new AuthError();
                if (r.code() == 404 && attempt == 0) { try (Response m = http.newCall(rb(dir).method("MKCOL", null).build()).execute()) { } continue; }
                if (r.code() != 207) throw new IOException("host answered " + r.code());
                return parse(r.body().bytes());
            }
        }
        return new LinkedHashMap<>();
    }
    static final class AuthError extends IOException { AuthError() { super("wrong email or password"); } }

    private static Map<String, Long> parse(byte[] xml) throws IOException {
        Map<String, Long> out = new LinkedHashMap<>();
        String body;
        try {
            body = new String(xml, "UTF-8");
        } catch (Exception e) { throw new IOException("bad listing from host", e); }
        // Fail loudly (with evidence) when the host did not answer with a listing at all,
        // instead of reporting a confusing XML error for an HTML error page.
        if (!body.contains("multistatus")) throw new IOException("bad listing from host: no file listing in " + xml.length + " bytes");
        try {
            DocumentBuilderFactory f = DocumentBuilderFactory.newInstance(); f.setNamespaceAware(true);
            f.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true);
            Document d = f.newDocumentBuilder().parse(new ByteArrayInputStream(xml));
            NodeList rs = responses(d);
            for (int i = 0; i < rs.getLength(); i++) {
                try {
                    Element e = (Element) rs.item(i);
                    if (isCollection(e)) continue;
                    String href = text(e, "href"), etag = text(e, "getetag").replace("\"", "");
                    if (href.isEmpty()) continue;
                    String name = java.net.URLDecoder.decode(href.replace("+", "%2B"), "UTF-8"); name = name.substring(name.lastIndexOf('/') + 1);
                    if (!name.endsWith(".odnote") || etag.isEmpty()) continue;
                    try { out.put(name.substring(0, name.length() - 7), Long.parseLong(etag.split("-")[0])); } catch (NumberFormatException ignored) { }
                } catch (Exception ignored) { /* one bad entry must not kill the whole listing */ }
            }
        } catch (IOException e) { throw e; } catch (Exception e) { throw new IOException("bad listing from host", e); }
        return out;
    }
    /** <response> entries, understood with or without the DAV: namespace (some middleboxes strip prefixes). */
    private static NodeList responses(Document d) {
        NodeList rs = d.getElementsByTagNameNS("DAV:", "response");
        if (rs.getLength() == 0) rs = d.getElementsByTagName("response");
        return rs;
    }
    private static boolean isCollection(Element e) {
        if (e.getElementsByTagNameNS("DAV:", "collection").getLength() > 0) return true;
        NodeList all = e.getElementsByTagName("*");
        for (int i = 0; i < all.getLength(); i++) if ("collection".equals(all.item(i).getLocalName())) return true;
        return false;
    }
    private static String text(Element e, String tag) {
        NodeList l = e.getElementsByTagNameNS("DAV:", tag);
        if (l.getLength() > 0) return l.item(0).getTextContent().trim();
        NodeList all = e.getElementsByTagName("*");
        for (int i = 0; i < all.getLength(); i++) if (tag.equals(all.item(i).getLocalName())) return all.item(i).getTextContent().trim();
        return "";
    }

    String get(String id) throws IOException { return fetch(note(id)); }
    /** Fetch by host path, e.g. a conflict copy the server kept: "/.conflicts/Notes/x (conflict ...).odnote". */
    String getPath(String hostPath) throws IOException {
        HttpUrl.Builder b = url(); for (String s : hostPath.split("/")) if (!s.isEmpty()) b.addPathSegment(s);
        return fetch(b.build());
    }
    private String fetch(HttpUrl u) throws IOException {
        try (Response r = http.newCall(rb(u).get().build()).execute()) {
            if (r.code() == 401) throw new AuthError();
            if (r.code() != 200) throw new IOException("host answered " + r.code());
            return r.body().string();
        }
    }
    PutResult put(String id, String body, long mtimeMs, Long baseRev) throws IOException {
        Request.Builder b = rb(note(id)).header("X-OD-Mtime", Long.toString(mtimeMs)).put(RequestBody.create(body, JSON));
        if (baseRev != null && baseRev > 0) b.header("X-OD-Base-Rev", Long.toString(baseRev));
        try (Response r = http.newCall(b.build()).execute()) {
            if (r.code() == 401) throw new AuthError();
            if (r.code() >= 300) throw new IOException("host answered " + r.code());
            try {
                JSONObject j = new JSONObject(r.body().string()); PutResult p = new PutResult();
                p.outcome = j.optString("outcome"); p.rev = j.getJSONObject("node").getLong("rev"); p.conflictPath = j.optString("conflict_path", "");
                return p;
            } catch (Exception e) { throw new IOException("bad answer from host", e); }
        }
    }
    void delete(String id) throws IOException {
        try (Response r = http.newCall(rb(note(id)).delete().build()).execute()) { if (r.code() >= 300 && r.code() != 404) throw new IOException("host answered " + r.code()); }
    }
    /** Credentials check used during setup. */
    void check() throws IOException { list(); }
}
