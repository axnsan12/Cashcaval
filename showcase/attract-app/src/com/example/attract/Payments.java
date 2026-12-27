package com.example.attract;

import android.content.Context;
import android.content.SharedPreferences;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import org.json.JSONArray;
import org.json.JSONObject;

/** The invented payments: those of transactions.json, and the ones that PaymentReceiver made since. */
final class Payments {
    static final class Payment {
        final LocalDateTime when;
        final String merchant;
        final String details;
        final double amount;

        Payment(LocalDateTime when, String merchant, String details, double amount) {
            this.when = when;
            this.merchant = merchant;
            this.details = details;
            this.amount = amount;
        }
    }

    final List<Payment> list = new ArrayList<>();
    double balance;

    private Payments() {}

    static Payments load(Context context) {
        Payments payments = new Payments();
        try (InputStream in = context.getAssets().open("transactions.json")) {
            JSONObject data = new JSONObject(new String(in.readAllBytes(), StandardCharsets.UTF_8));
            payments.balance = data.getDouble("balance");
            JSONArray made = new JSONArray(made(context).getString("payments", "[]"));
            for (int i = made.length() - 1; i >= 0; i--) {
                payments.add(made.getJSONObject(i));
                payments.balance += made.getJSONObject(i).getDouble("amount");
            }
            JSONArray rows = data.getJSONArray("rows");
            for (int i = 0; i < rows.length(); i++) payments.add(rows.getJSONObject(i));
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
        return payments;
    }

    private void add(JSONObject row) throws Exception {
        list.add(new Payment(LocalDateTime.parse(row.getString("when")), row.getString("merchant"),
                row.getString("details"), row.getDouble("amount")));
    }

    static SharedPreferences made(Context context) {
        return context.getSharedPreferences("made", Context.MODE_PRIVATE);
    }

    static void pay(Context context, String shop, double amount) throws Exception {
        JSONArray made = new JSONArray(made(context).getString("payments", "[]"));
        made.put(new JSONObject().put("when", LocalDateTime.now().withNano(0).toString()).put("merchant", shop)
                .put("details", "Card payment").put("amount", -amount));
        made(context).edit().putString("payments", made.toString()).commit();
    }

    static String money(double amount) {
        String sign = amount < 0 ? "-" : "";
        return sign + "€" + String.format(Locale.ENGLISH, "%,.2f", Math.abs(amount));
    }
}
