package me.cvjd.cashcaval;

/** A running scan. Android carries out the calls in their order. Once the scan has ended, they do nothing. */
oneway interface IScan {
    /** Sets the number of rows in the overlay. */
    void setRows(int count);

    void stop();
}
