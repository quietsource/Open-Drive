package com.opendrive.notes;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/** The launcher entry: connect on first run, otherwise open whichever product was used last. */
public final class HomeActivity extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Class<?> to = !App.prefs.configured() ? SetupActivity.class : "notes".equals(App.prefs.product()) ? NotesActivity.class : DriveActivity.class;
        startActivity(new Intent(this, to).addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT));
        finish();
    }
}
