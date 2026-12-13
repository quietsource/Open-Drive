package com.opendrive.notes;

import android.app.Activity;
import android.content.Intent;
import android.view.Gravity;
import android.view.View;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import com.google.android.material.bottomsheet.BottomSheetDialog;

/** The product switcher (the "waffle"): Open Drive and Open Notes, one app. */
final class AppSwitcher {
    static void show(Activity from, String current) {
        BottomSheetDialog d = new BottomSheetDialog(from);
        LinearLayout row = new LinearLayout(from); row.setOrientation(LinearLayout.HORIZONTAL); row.setGravity(Gravity.CENTER); row.setPadding(dp(from, 16), dp(from, 24), dp(from, 16), dp(from, 32));
        row.addView(tile(from, d, "Open Drive", "Files", R.drawable.ic_drive_tile, "drive", current, DriveActivity.class));
        row.addView(tile(from, d, "Open Notes", "Notes", R.drawable.ic_notes_tile, "notes", current, NotesActivity.class));
        d.setContentView(row); d.show();
    }
    private static View tile(Activity a, BottomSheetDialog d, String name, String sub, int icon, String key, String current, Class<?> to) {
        LinearLayout t = new LinearLayout(a); t.setOrientation(LinearLayout.VERTICAL); t.setGravity(Gravity.CENTER); t.setPadding(dp(a, 12), dp(a, 16), dp(a, 12), dp(a, 12));
        ImageView i = new ImageView(a); i.setImageResource(icon); t.addView(i, new LinearLayout.LayoutParams(dp(a, 56), dp(a, 56)));
        TextView n = new TextView(a); n.setText(name); n.setTextSize(14); n.setGravity(Gravity.CENTER); n.setPadding(0, dp(a, 8), 0, 0); n.setTypeface(null, android.graphics.Typeface.BOLD); t.addView(n);
        TextView s = new TextView(a); s.setText(sub); s.setTextSize(12); s.setAlpha(.7f); t.addView(s);
        if (key.equals(current)) t.setAlpha(.6f);
        t.setOnClickListener(v -> { d.dismiss(); if (!key.equals(current)) {
            if (key.equals("drive") && !App.prefs.configured()) { a.startActivity(new Intent(a, SetupActivity.class)); return; }   // files need the host; notes do not
            App.prefs.product(key); a.startActivity(new Intent(a, to).addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)); } });
        t.setLayoutParams(new LinearLayout.LayoutParams(0, -2, 1f));
        return t;
    }
    static int dp(Activity a, int v) { return (int) (v * a.getResources().getDisplayMetrics().density); }
}
