package com.opendrive.notes;

import android.content.Context;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.*;

/** Notes live as plain files in the app's private folder, so they work with no network at all. Sync state sits beside them. */
public final class NoteStore {
    private final File dir, stateFile;
    private final Map<String, Note> notes = new HashMap<>();
    private final Map<String, Long> remoteRev = new HashMap<>();   // revision of each note as last seen on the host
    private final Set<String> dirty = new HashSet<>();             // changed here, not yet on the host
    private final Set<String> deleted = new HashSet<>();           // deleted here, not yet deleted on the host
    private final List<Runnable> listeners = new ArrayList<>();

    public NoteStore(Context c) {
        dir = new File(c.getFilesDir(), "notes"); dir.mkdirs();
        stateFile = new File(c.getFilesDir(), "sync-state.json");
        File[] fs = dir.listFiles();
        if (fs != null) for (File f : fs) if (f.getName().endsWith(".odnote")) {
            try { Note n = Note.parse(new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8)); notes.put(n.id, n); } catch (Exception ignored) { }
        }
        try {
            JSONObject s = new JSONObject(new String(Files.readAllBytes(stateFile.toPath()), StandardCharsets.UTF_8));
            JSONObject r = s.optJSONObject("rev");
            if (r != null) for (Iterator<String> it = r.keys(); it.hasNext(); ) { String k = it.next(); remoteRev.put(k, r.getLong(k)); }
            JSONArray d = s.optJSONArray("dirty"); if (d != null) for (int i = 0; i < d.length(); i++) dirty.add(d.getString(i));
            JSONArray x = s.optJSONArray("deleted"); if (x != null) for (int i = 0; i < x.length(); i++) deleted.add(x.getString(i));
        } catch (Exception ignored) { }
    }

    public synchronized List<Note> list(String query) {
        String q = query == null ? "" : query.trim().toLowerCase();
        List<Note> out = new ArrayList<>();
        for (Note n : notes.values()) if (q.isEmpty() || (n.title + " " + n.text).toLowerCase().contains(q)) out.add(n);
        out.sort((a, b) -> a.pinned != b.pinned ? (a.pinned ? -1 : 1) : Long.compare(b.updated, a.updated));
        return out;
    }
    public synchronized Note get(String id) { return notes.get(id); }
    public synchronized boolean isDirty(String id) { return dirty.contains(id); }
    public synchronized Long rev(String id) { return remoteRev.get(id); }
    public synchronized Set<String> dirtyIds() { return new HashSet<>(dirty); }
    public synchronized Set<String> deletedIds() { return new HashSet<>(deleted); }
    public synchronized Set<String> knownRemoteIds() { return new HashSet<>(remoteRev.keySet()); }
    public synchronized int pending() { return dirty.size() + deleted.size(); }

    /** A local edit. */
    public synchronized void save(Note n) { n.updated = System.currentTimeMillis(); write(n); dirty.add(n.id); deleted.remove(n.id); persist(); fire(); }

    public synchronized void delete(String id) {
        notes.remove(id); new File(dir, id + ".odnote").delete(); dirty.remove(id)
        ; if (remoteRev.containsKey(id)) deleted.add(id);
        persist(); fire();
    }
    /** Content that arrived from the host (not a local edit). */
    public synchronized void applyRemote(Note n, long rev) { write(n); remoteRev.put(n.id, rev); dirty.remove(n.id); persist(); fire(); }
    public synchronized void markSynced(String id, long rev) { remoteRev.put(id, rev); dirty.remove(id); persist(); fire(); }
    public synchronized void removedOnHost(String id) { notes.remove(id); new File(dir, id + ".odnote").delete(); remoteRev.remove(id); dirty.remove(id); persist(); fire(); }
    public synchronized void deleteDone(String id) { deleted.remove(id); remoteRev.remove(id); persist(); }
    public synchronized void forgetRev(String id) { remoteRev.remove(id); persist(); }

    private void write(Note n) {
        notes.put(n.id, n);
        try {
            File tmp = new File(dir, n.id + ".tmp"); Files.write(tmp.toPath(), n.serialize().getBytes(StandardCharsets.UTF_8));
            Files.move(tmp.toPath(), new File(dir, n.id + ".odnote").toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING, java.nio.file.StandardCopyOption.ATOMIC_MOVE);
        } catch (Exception e) { throw new IllegalStateException("cannot write note", e); }
    }
    private void persist() {
        try {
            JSONObject s = new JSONObject().put("rev", new JSONObject(remoteRev)).put("dirty", new JSONArray(dirty)).put("deleted", new JSONArray(deleted));
            File tmp = new File(stateFile.getPath() + ".tmp"); Files.write(tmp.toPath(), s.toString().getBytes(StandardCharsets.UTF_8));
            Files.move(tmp.toPath(), stateFile.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING, java.nio.file.StandardCopyOption.ATOMIC_MOVE);
        } catch (Exception ignored) { }
    }
    public synchronized void listen(Runnable r) { listeners.add(r); }
    public synchronized void unlisten(Runnable r) { listeners.remove(r); }
    private void fire() { for (Runnable r : new ArrayList<>(listeners)) App.main.post(r); }
}
