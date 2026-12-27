package com.example.attract;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/**
 * Pretends that the card was used: adds the payment to the list and posts the bank's notification. With the extra
 * "reset", takes all such payments and notifications back.
 */
public class PaymentReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        NotificationManager manager = context.getSystemService(NotificationManager.class);
        if (intent.hasExtra("reset")) {
            Payments.made(context).edit().clear().commit();
            manager.cancelAll();
            return;
        }
        String shop = intent.getStringExtra("shop");
        double amount = Double.parseDouble(intent.getStringExtra("amount"));
        try {
            Payments.pay(context, shop, amount);
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
        manager.createNotificationChannel(new NotificationChannel("payments", "Payments", NotificationManager.IMPORTANCE_HIGH));
        PendingIntent open = PendingIntent.getActivity(context, 0, new Intent(context, MainActivity.class),
                PendingIntent.FLAG_IMMUTABLE);
        Notification notification = new Notification.Builder(context, "payments")
                .setSmallIcon(R.drawable.magnet_small)
                .setColor(context.getColor(R.color.attract))
                .setContentTitle("Card payment")
                .setContentText("You paid " + Payments.money(amount) + " at " + shop + " with card •• 4821")
                .setContentIntent(open)
                .setAutoCancel(true)
                .build();
        manager.notify((int) System.currentTimeMillis(), notification);
    }
}
