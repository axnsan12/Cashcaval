package com.example.attract;

import android.app.Activity;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.os.Bundle;
import android.view.View;
import android.view.ViewGroup;
import android.widget.BaseAdapter;
import android.widget.ImageView;
import android.widget.ListView;
import android.widget.TextView;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/** The account's page: its balance, and its payments under a heading for each day. */
public class MainActivity extends Activity {
    private static final int[] COLORS = {
        0xFF5C6BC0, 0xFF26A69A, 0xFFEC407A, 0xFFF29A3F, 0xFF29B6C8, 0xFFAB47BC, 0xFF8D6E63, 0xFF66A05B,
    };

    @Override
    public void onCreate(Bundle state) {
        super.onCreate(state);
        setContentView(R.layout.main);
    }

    @Override
    protected void onResume() {
        super.onResume();
        Payments payments = Payments.load(this);
        this.<TextView>findViewById(R.id.account_balance).setText(Payments.money(payments.balance));
        List<Object> rows = new ArrayList<>();
        LocalDate day = null;
        for (Payments.Payment payment : payments.list) {
            LocalDate date = payment.when.toLocalDate();
            if (!date.equals(day)) rows.add(heading(date));
            day = date;
            rows.add(payment);
        }
        this.<ListView>findViewById(R.id.transaction_list).setAdapter(new Rows(rows));
    }

    private static String heading(LocalDate day) {
        LocalDate today = LocalDate.now();
        if (day.equals(today)) return "Today";
        if (day.equals(today.minusDays(1))) return "Yesterday";
        return day.format(DateTimeFormatter.ofPattern("d MMMM", Locale.ENGLISH));
    }

    /** A merchant's first letter in a circle: a picture, as the logos of a real bank's app are. */
    private static class Initial extends Drawable {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final String merchant;

        Initial(String merchant) {
            this.merchant = merchant;
        }

        @Override
        public void draw(Canvas canvas) {
            Rect box = getBounds();
            paint.setColor(COLORS[Math.floorMod(merchant.hashCode(), COLORS.length)]);
            canvas.drawCircle(box.exactCenterX(), box.exactCenterY(), box.width() / 2f, paint);
            paint.setColor(0xFFFFFFFF);
            paint.setTextAlign(Paint.Align.CENTER);
            paint.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
            paint.setTextSize(box.height() * 0.42f);
            float baseline = box.exactCenterY() - (paint.ascent() + paint.descent()) / 2;
            canvas.drawText(merchant.substring(0, 1), box.exactCenterX(), baseline, paint);
        }

        @Override
        public void setAlpha(int alpha) {}

        @Override
        public void setColorFilter(ColorFilter filter) {}

        @Override
        public int getOpacity() {
            return PixelFormat.TRANSLUCENT;
        }
    }

    private class Rows extends BaseAdapter {
        private final List<Object> rows;

        Rows(List<Object> rows) {
            this.rows = rows;
        }

        @Override
        public int getCount() {
            return rows.size();
        }

        @Override
        public Object getItem(int position) {
            return rows.get(position);
        }

        @Override
        public long getItemId(int position) {
            return position;
        }

        @Override
        public int getViewTypeCount() {
            return 2;
        }

        @Override
        public int getItemViewType(int position) {
            return rows.get(position) instanceof String ? 0 : 1;
        }

        @Override
        public boolean isEnabled(int position) {
            return false;
        }

        @Override
        public View getView(int position, View view, ViewGroup parent) {
            Object row = rows.get(position);
            if (view == null) {
                view = getLayoutInflater().inflate(row instanceof String ? R.layout.day : R.layout.row, parent, false);
            }
            if (row instanceof String) {
                ((TextView) view).setText((String) row);
                return view;
            }
            Payments.Payment payment = (Payments.Payment) row;
            view.<ImageView>findViewById(R.id.merchant_initial).setImageDrawable(new Initial(payment.merchant));
            view.<TextView>findViewById(R.id.merchant).setText(payment.merchant);
            view.<TextView>findViewById(R.id.details).setText(payment.details);
            TextView amount = view.findViewById(R.id.amount);
            amount.setText(Payments.money(payment.amount));
            amount.setTextColor(getColor(payment.amount > 0 ? R.color.money_in : R.color.ink));
            return view;
        }
    }
}
