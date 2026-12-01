package com.opendrive.notes;

import org.json.JSONObject;

/** One note. The JSON form is byte-for-byte the format the Open Drive web app writes to Notes/<id>.odnote. */
public final class Note {
    public String id, title = "", html = "", text = "";
    public long created, updated;
    public boolean pinned;

    public static Note blank() {
        Note n = new Note();
        n.id = Long.toString(System.currentTimeMillis(), 36) + Long.toString(Math.abs(new java.util.Random().nextLong()), 36).substring(0, 8);
        n.created = n.updated = System.currentTimeMillis();
        return n;
    }

    public static Note parse(String s) throws Exception {
        JSONObject j = new JSONObject(s);
        Note n = new Note();
        n.id = j.getString("id");
        if (!n.id.matches("[A-Za-z0-9_-]{4,64}")) throw new Exception("bad id");
        n.title = j.optString("title", ""); n.html = j.optString("html", ""); n.text = j.optString("text", "");
        n.created = j.optLong("created"); n.updated = j.optLong("updated"); n.pinned = j.optBoolean("pinned");
        return n;
    }

    public String serialize() {
        try {
            return new JSONObject().put("v", 1).put("id", id).put("title", title).put("html", html).put("text", text)
                    .put("created", created).put("updated", updated).put("pinned", pinned).toString();
        } catch (Exception e) { throw new IllegalStateException(e); }
    }

    public String displayTitle() { return title.isEmpty() ? "Untitled note" : title; }
}
