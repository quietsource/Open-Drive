package com.opendrive.notes;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/** The launcher entry: connect on first run, otherwise open whichever product was used last. */
public final class HomeActivity extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        // Notes work fully offline with no host: until this phone is connected, open Notes (which offers to connect from its status bar).
        Class<?> to = !App.prefs.configured() || "notes".equals(App.prefs.product()) ? NotesActivity.class : DriveActivity.class;
        startActivity(new Intent(this, to).addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT));
        finish();
    }
}
