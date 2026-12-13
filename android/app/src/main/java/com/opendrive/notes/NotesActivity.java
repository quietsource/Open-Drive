package com.opendrive.notes;

import android.content.Intent;
import android.os.Bundle;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.Gravity;
import android.view.MenuItem;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import androidx.appcompat.app.AppCompatActivity;
import androidx.recyclerview.widget.RecyclerView;
import androidx.recyclerview.widget.StaggeredGridLayoutManager;
import com.google.android.material.appbar.MaterialToolbar;
import com.google.android.material.card.MaterialCardView;
import com.google.android.material.floatingactionbutton.ExtendedFloatingActionButton;
import java.text.DateFormat;
import java.util.Date;
import java.util.List;

public final class NotesActivity extends AppCompatActivity {
    private RecyclerView grid; private TextView status, empty; private String query = "";
    private final Runnable refresh = this::render;
    private final Adapter adapter = new Adapter();

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        FrameLayout root = new FrameLayout(this);
        LinearLayout col = new LinearLayout(this); col.setOrientation(LinearLayout.VERTICAL);

        MaterialToolbar bar = new MaterialToolbar(this); bar.setTitle("Open Notes"); bar.setNavigationIcon(R.drawable.ic_apps); bar.setNavigationContentDescription("Open Drive apps"); bar.setNavigationOnClickListener(v -> AppSwitcher.show(this, "notes"));
        getOnBackPressedDispatcher().addCallback(this, new androidx.activity.OnBackPressedCallback(true) { public void handleOnBackPressed() { moveTaskToBack(true); } });
        bar.getMenu().add(0, 1, 0, "Sync now").setShowAsAction(MenuItem.SHOW_AS_ACTION_NEVER);
        bar.getMenu().add(0, 2, 1, "Sync settings").setShowAsAction(MenuItem.SHOW_AS_ACTION_NEVER);
        bar.setOnMenuItemClickListener(m -> { if (m.getItemId() == 1) App.sync.request(0); else startActivity(new Intent(this, SetupActivity.class)); return true; });
        col.addView(bar, new LinearLayout.LayoutParams(-1, -2));

        EditText search = new EditText(this); search.setHint("Search notes"); search.setSingleLine(true); search.setTextSize(16);
        android.graphics.drawable.GradientDrawable pill = new android.graphics.drawable.GradientDrawable(); pill.setCornerRadius(dp(28));
        pill.setColor(com.google.android.material.color.MaterialColors.getColor(this, com.google.android.material.R.attr.colorSurfaceContainerHigh, 0xFFECE6F0));
        search.setBackground(pill); search.setPadding(dp(20), 0, dp(20), 0);
        search.addTextChangedListener(new TextWatcher() {
            public void beforeTextChanged(CharSequence s, int a, int c, int d) { }
            public void onTextChanged(CharSequence s, int a, int c, int d) { }
            public void afterTextChanged(Editable e) { query = e.toString(); render(); }
        });
        LinearLayout.LayoutParams sp = new LinearLayout.LayoutParams(-1, dp(52)); sp.setMargins(dp(16), dp(4), dp(16), dp(4));
        col.addView(search, sp);

        status = new TextView(this); status.setTextSize(12); status.setPadding(dp(24), dp(4), dp(24), dp(8));
        status.setOnClickListener(v -> { if (!App.prefs.configured()) startActivity(new Intent(this, SetupActivity.class)); else App.sync.request(0); });
        col.addView(status, new LinearLayout.LayoutParams(-1, -2));

        grid = new RecyclerView(this); grid.setLayoutManager(new StaggeredGridLayoutManager(2, StaggeredGridLayoutManager.VERTICAL));
        grid.setPadding(dp(10), 0, dp(10), dp(100)); grid.setClipToPadding(false); grid.setAdapter(adapter);
        col.addView(grid, new LinearLayout.LayoutParams(-1, 0, 1f));
        root.addView(col, new FrameLayout.LayoutParams(-1, -1));

        empty = new TextView(this); empty.setGravity(Gravity.CENTER); empty.setTextSize(16); empty.setPadding(dp(40), 0, dp(40), 0);
        empty.setText("No notes yet.\nNotes you write sync automatically to every device on your home network.");
        root.addView(empty, new FrameLayout.LayoutParams(-1, -1));

        ExtendedFloatingActionButton fab = new ExtendedFloatingActionButton(this); fab.setText("New note"); fab.setIconResource(android.R.drawable.ic_input_add);
        fab.setOnClickListener(v -> startActivity(new Intent(this, EditorActivity.class)));
        FrameLayout.LayoutParams fp = new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.END); fp.setMargins(0, 0, dp(20), dp(24));
        root.addView(fab, fp);
        setContentView(root);
        androidx.core.view.ViewCompat.setOnApplyWindowInsetsListener(root, (v, in) -> { androidx.core.graphics.Insets i = in.getInsets(androidx.core.view.WindowInsetsCompat.Type.systemBars()); v.setPadding(i.left, i.top, i.right, i.bottom); return in; });
    }

    @Override protected void onStart() {
        super.onStart(); App.prefs.product("notes");
        App.store.listen(refresh); App.sync.listen(refresh); App.sync.setForeground(true);
        if (!App.prefs.configured() && App.prefs.addr().isEmpty() && App.store.list("").isEmpty()) { /* first run: offer sync setup, but notes work without it */ }
        render();
    }
    @Override protected void onStop() { super.onStop(); App.store.unlisten(refresh); App.sync.unlisten(refresh); App.sync.setForeground(false); }

    private void render() {
        List<Note> l = App.store.list(query); adapter.set(l);
        empty.setVisibility(l.isEmpty() ? View.VISIBLE : View.GONE);
        if (!query.isEmpty() && l.isEmpty()) empty.setText("No matching notes");
        SyncManager s = App.sync; int pend = App.store.pending(); String t;
        switch (s.state) {
            case NOT_SET_UP: t = "Offline · notes stay on this phone" + (pend > 0 ? " (" + pend + " waiting)" : "") + " · tap to connect to your Open Drive host and sync"; break;
            case WAITING_LAN: t = "Not on your home network · " + (pend > 0 ? pend + " waiting to sync" : "will sync automatically when you are"); break;
            case SEARCHING: t = "Looking for your Open Drive host…"; break;
            case SYNCING: t = "Syncing…"; break;
            case AUTH: t = "Sign-in failed · tap to check your email and password"; break;
            case ERROR: t = "Can't sync (" + s.detail + ") · " + pend + " waiting"; break;
            default: t = pend > 0 ? pend + " waiting to sync" : "Synced" + (App.prefs.lastSync() > 0 ? " · " + DateFormat.getTimeInstance(DateFormat.SHORT).format(new Date(App.prefs.lastSync())) : "");
        }
        status.setText(t);
        if (s.state == SyncManager.State.AUTH) status.setOnClickListener(v -> startActivity(new Intent(this, SetupActivity.class)));
    }

    private final class Adapter extends RecyclerView.Adapter<RecyclerView.ViewHolder> {
        private List<Note> items = java.util.Collections.emptyList();
        void set(List<Note> l) { items = l; notifyDataSetChanged(); }
        @Override public int getItemCount() { return items.size(); }
        @Override public RecyclerView.ViewHolder onCreateViewHolder(ViewGroup p, int t) {
            MaterialCardView c = new MaterialCardView(p.getContext()); c.setRadius(dp(14)); c.setCardElevation(0); c.setStrokeWidth(dp(1));
            c.setStrokeColor(com.google.android.material.color.MaterialColors.getColor(p.getContext(), com.google.android.material.R.attr.colorOutlineVariant, 0xFFCAC4D0));
            LinearLayout in = new LinearLayout(p.getContext()); in.setOrientation(LinearLayout.VERTICAL); in.setPadding(dp(14), dp(14), dp(14), dp(12));
            TextView title = new TextView(p.getContext()), body = new TextView(p.getContext()), date = new TextView(p.getContext());
            title.setTextSize(16); title.setTypeface(null, android.graphics.Typeface.BOLD); title.setMaxLines(2); title.setEllipsize(android.text.TextUtils.TruncateAt.END);
            body.setTextSize(13); body.setMaxLines(7); body.setEllipsize(android.text.TextUtils.TruncateAt.END); body.setPadding(0, dp(6), 0, dp(8));
            date.setTextSize(11); date.setAlpha(.65f);
            in.addView(title); in.addView(body); in.addView(date); c.addView(in);
            StaggeredGridLayoutManager.LayoutParams lp = new StaggeredGridLayoutManager.LayoutParams(-1, -2); lp.setMargins(dp(6), dp(6), dp(6), dp(6)); c.setLayoutParams(lp);
            return new RecyclerView.ViewHolder(c) { };
        }
        @Override public void onBindViewHolder(RecyclerView.ViewHolder h, int i) {
            Note n = items.get(i); MaterialCardView c = (MaterialCardView) h.itemView; LinearLayout in = (LinearLayout) c.getChildAt(0);
            TextView title = (TextView) in.getChildAt(0), body = (TextView) in.getChildAt(1), date = (TextView) in.getChildAt(2);
            title.setText((n.pinned ? "📌 " : "") + n.displayTitle()); title.setVisibility(View.VISIBLE);
            body.setText(n.text); body.setVisibility(n.text.isEmpty() ? View.GONE : View.VISIBLE);
            date.setText(DateFormat.getDateInstance(DateFormat.MEDIUM).format(new Date(n.updated)) + (App.store.isDirty(n.id) ? " · not synced yet" : ""));
            c.setOnClickListener(v -> startActivity(new Intent(NotesActivity.this, EditorActivity.class).putExtra("id", n.id)));
            c.setOnLongClickListener(v -> { noteMenu(v, n); return true; });   // long-press = the phone's right-click
        }
    }
    private void noteMenu(View anchor, Note n) {
        android.widget.PopupMenu m = new android.widget.PopupMenu(this, anchor);
        m.getMenu().add(0, 1, 0, "Open"); m.getMenu().add(0, 2, 1, n.pinned ? "Unpin" : "Pin"); m.getMenu().add(0, 3, 2, "Make a copy");
        m.getMenu().add(0, 4, 3, "Share as text"); m.getMenu().add(0, 5, 4, "Delete");
        m.setOnMenuItemClickListener(i -> {
            switch (i.getItemId()) {
                case 1: startActivity(new Intent(this, EditorActivity.class).putExtra("id", n.id)); break;
                case 2: { Note x = App.store.get(n.id); if (x != null) { x.pinned = !x.pinned; App.store.save(x); App.sync.request(800); } break; }
                case 3: { Note c = Note.blank(); c.title = n.displayTitle() + " (copy)"; c.html = n.html; c.text = n.text; App.store.save(c); App.sync.request(800); break; }
                case 4: startActivity(Intent.createChooser(new Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, n.displayTitle()).putExtra(Intent.EXTRA_TEXT, (n.title.isEmpty() ? "" : n.title + "\n\n") + n.text), "Share note")); break;
                case 5: new com.google.android.material.dialog.MaterialAlertDialogBuilder(this).setTitle("Delete this note?").setNegativeButton("Cancel", null)
                        .setPositiveButton("Delete", (d, w) -> { App.store.delete(n.id); App.sync.request(0); }).show(); break;
            }
            return true;
        });
        m.show();
    }
    private int dp(int v) { return (int) (v * getResources().getDisplayMetrics().density); }
}
