package com.opendrive.notes;

import android.app.Application;
import android.os.Handler;
import android.os.Looper;
import com.google.android.material.color.DynamicColors;

public final class App extends Application {
    public static final Handler main = new Handler(Looper.getMainLooper());
    public static NoteStore store;
    public static Prefs prefs;
    public static SyncManager sync;

    @Override public void onCreate() {
        super.onCreate();
        DynamicColors.applyToActivitiesIfAvailable(this);          // Material You: follows the phone's wallpaper colours, like Open Drive on the web
        prefs = new Prefs(this); store = new NoteStore(this); sync = new SyncManager(this);
        sync.start(); SyncJob.schedule(this);
    }
}
