package me.cvjd.cashcaval;

/** What the app's process takes from one scan. The calls come one after another. */
interface IScanReceiver {
    /**
     * Takes the next part of a screen, whose JSON is cut into parts because all calls under way share one megabyte.
     * With the last part, the screen is complete.
     */
    void screen(in byte[] part, boolean last);

    /** The user tapped "Done". Every screen has arrived before this. */
    void done();
}
