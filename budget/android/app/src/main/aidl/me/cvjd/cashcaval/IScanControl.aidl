package me.cvjd.cashcaval;

import me.cvjd.cashcaval.IScan;
import me.cvjd.cashcaval.IScanReceiver;

/** How the app starts a scan in the process of the accessibility service (ScanControlService). */
interface IScanControl {
    /** Starts to read an app's screens, or returns null while Android hasn't connected the accessibility service. */
    IScan start(String packageName, String reading, String rows, String done, IScanReceiver receiver);
}
