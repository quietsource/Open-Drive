package com.opendrive.notes;

import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Context;

/** Background top-up: whenever the phone is on an unmetered (home Wi-Fi) network, sync at most every 15 minutes. */
public final class SyncJob extends JobService {
    static void schedule(Context c) {
        JobScheduler js = (JobScheduler) c.getSystemService(Context.JOB_SCHEDULER_SERVICE);
        js.schedule(new JobInfo.Builder(7, new ComponentName(c, SyncJob.class))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED).setPeriodic(15 * 60 * 1000L).setPersisted(true).build());
    }
    @Override public boolean onStartJob(JobParameters p) {
        new Thread(() -> { App.sync.runNow("background"); jobFinished(p, false); }).start();
        return true;
    }
    @Override public boolean onStopJob(JobParameters p) { return true; }
}
