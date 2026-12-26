import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/enableBanking/psd2Rows.dart';
import 'package:budget/struct/external/enableBanking/remittanceParsers.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/replacement.dart';
import 'package:flutter_test/flutter_test.dart';

// PSD2 rows (EA8, docs/features/external-accounts.md §7.1.1–7.1.2): one transaction per bank format through psd2Row, then statuses, signs, dates and balance
// types. The banks' text formats are real; every name, amount, IBAN and reference is invented.

Map<String, dynamic> tx({
  String? entryReference = "100001",
  String amount = "23.40",
  String currency = "RON",
  String? indicator = "DBIT",
  String? status = "BOOK",
  String? bookingDate = "2026-11-04",
  String? valueDate,
  String? transactionDate,
  List<String> remittance = const [],
  String? creditor,
  String? debtor,
  Map<String, Object?>? creditorAccount,
  Map<String, Object?>? debtorAccount,
  Map<String, Object?>? code,
  Map<String, Object?> extra = const {},
}) =>
    {
      if (entryReference != null) "entry_reference": entryReference,
      "transaction_amount": {"currency": currency, "amount": amount},
      if (indicator != null) "credit_debit_indicator": indicator,
      if (status != null) "status": status,
      if (bookingDate != null) "booking_date": bookingDate,
      if (valueDate != null) "value_date": valueDate,
      if (transactionDate != null) "transaction_date": transactionDate,
      "remittance_information": remittance,
      if (creditor != null) "creditor": {"name": creditor},
      if (debtor != null) "debtor": {"name": debtor},
      if (creditorAccount != null) "creditor_account": creditorAccount,
      if (debtorAccount != null) "debtor_account": debtorAccount,
      if (code != null) "bank_transaction_code": code,
      ...extra,
    };

ParsedRow row(Map<String, dynamic> t, String bank, {String currency = "RON"}) =>
    psd2Row(t, aspspName: bank, accountCurrency: currency);

void main() {
  group('ING', () {
    test('a card payment abroad reads the merchant and the original amount from the text', () {
      Map<String, dynamic> t = tx(
        entryReference: "700123",
        amount: "52.30",
        transactionDate: "2026-11-03",
        code: {"description": "POS purchase"},
        debtorAccount: {"iban": "RO00TEST0000000000000001"},
        remittance: [
          "Card number, **** 4821, Transaction at, ZIPRIDE*TRIP  NL  AMSTERDAM, "
              "Authorization date, 03-11-2026, Authorization number, 123456, Amount, 10,50  EUR, "
              "Settlement amount, 52,30 RON, ING Rate, 4.9810",
        ],
      );
      ParsedRow r = row(t, "ING");
      expect(r.status, ExternalRowStatus.booked);
      expect(r.amount, -52.30);
      expect(r.originalAmount, -10.50);
      expect(r.originalCurrency, "eur");
      expect(r.counterparty, "ZIPRIDE*TRIP");
      expect(r.eventDate, DateTime(2026, 11, 3));
      expect(r.eventDateFromBooking, isFalse);
      expect(r.bookingDate, DateTime(2026, 11, 4));
      expect(r.kindHint, "card");
      expect(r.sourceId, "700123");
      expect(r.groupRef, "700123");
      expect(r.parserVersion, "psd2@1");
      expect(r.note, t["remittance_information"][0]);
      expect(identical(r.raw, t), isTrue);

      RemittanceInfo info = parseRemittance("ING", t);
      expect(info.cardLast4, "4821");
      expect(info.cardDate, DateTime(2026, 11, 3));
      expect(info.originalAmount, 10.50);
      expect(info.originalCurrency, "EUR");
    });

    test('a card payment at home has no original amount', () {
      ParsedRow r = row(
        tx(
          transactionDate: "2026-11-03",
          code: {"description": "POS purchase"},
          remittance: [
            "Card number, **** 4821, Transaction at, CAFE LUNA  RO  CLUJ NAPOCA, "
                "Authorization date, 03-11-2026, Authorization number, 123457",
          ],
        ),
        "ING",
      );
      expect(r.counterparty, "CAFE LUNA");
      expect(r.originalAmount, isNull);
      expect(r.originalCurrency, isNull);
    });

    test('transfers name the beneficiary or the ordering party', () {
      ParsedRow out = row(
        tx(
          amount: "1500.00",
          transactionDate: "2026-11-01",
          code: {"description": "Transfer Home'Bank"},
          remittance: [
            "Reference number, 4512, Beneficiary, Ana Pop, To account, RO00TEST0000000000000002, "
                "Details, rent december",
          ],
        ),
        "ING",
      );
      expect(out.amount, -1500);
      expect(out.counterparty, "Ana Pop");
      expect(out.kindHint, "transfer");

      Map<String, dynamic> incoming = tx(
        indicator: "CRDT",
        amount: "40.00",
        transactionDate: "2026-11-02",
        code: {"description": "Incoming funds"},
        remittance: [
          "Ordering party, CAFE LUNA SRL, From account, RO00TEST0000000000000003, "
              "Details, refund, cup deposit",
        ],
      );
      ParsedRow r = row(incoming, "ING");
      expect(r.amount, 40);
      expect(r.counterparty, "CAFE LUNA SRL");
      expect(r.kindHint, "transfer");
      expect(ingFields(incoming["remittance_information"][0])["Details"], "refund, cup deposit");
    });

    test('a row without a party is named by its type', () {
      ParsedRow r = row(
        tx(
          indicator: "CRDT",
          amount: "12.30",
          transactionDate: "2026-11-30",
          code: {"description": "Interest adjustment"},
          remittance: ["Principal, 14,50, Withholding tax, 2,20"],
        ),
        "ING",
      );
      expect(r.counterparty, "Interest adjustment");
      expect(r.kindHint, "interest");
    });

    test('a direct debit gets no kind', () {
      ParsedRow r = row(
        tx(
          transactionDate: "2026-11-05",
          code: {"description": "Direct Debit"},
          remittance: [
            "Beneficiary, NORTHERN POWER SA, To account, RO00TEST0000000000000004, "
                "Bank, NORTHBANK CENTRAL, Details, 1234, 5678, Reference number, 99",
          ],
        ),
        "ING",
      );
      expect(r.counterparty, "NORTHERN POWER SA");
      expect(r.kindHint, isNull);
    });
  });

  group('Banca Transilvania', () {
    test('an EPOS card payment takes the card date and merchant from the text', () {
      Map<String, dynamic> t = tx(
        entryReference: "000ABCD000000001_1",
        bookingDate: "2026-11-04",
        valueDate: "2026-11-04",
        debtor: "POPESCU  ION",
        remittance: [
          "Plata la POS non-BT cu card VISA;EPOS 02/11/2026 12345678 TID:87654321 CAFE LUNA  "
              "CLUJ NAPOCA RO 40001234 valoare tranzactie: 23.40 RON RRN:600000000001;"
              "POPESCU  ION;REF: 000ABCD000000001",
        ],
      );
      ParsedRow r = row(t, "Banca Transilvania");
      expect(r.amount, -23.40);
      expect(r.eventDate, DateTime(2026, 11, 2));
      expect(r.eventDateFromBooking, isFalse);
      expect(r.bookingDate, DateTime(2026, 11, 4));
      expect(r.counterparty, "CAFE LUNA");
      expect(r.kindHint, "card");
      expect(r.originalAmount, isNull);
      expect(parseRemittance("Banca Transilvania", t).cardLast4, "1234");
    });

    test('a card payment in another currency keeps its original amount', () {
      ParsedRow r = row(
        tx(
          amount: "60.10",
          remittance: [
            "Plata la POS non-BT cu card VISA;EPOS 01/11/2026 12345678 TID:87654322 "
                "ZIPRIDE*TRIP  AMSTERDAM NL 40001234 valoare tranzactie: 12.10 EUR "
                "RRN:600000000003;POPESCU  ION;REF: 000ABCD000000003",
          ],
        ),
        "Banca Transilvania",
      );
      expect(r.counterparty, "ZIPRIDE*TRIP");
      expect(r.originalAmount, -12.10);
      expect(r.originalCurrency, "eur");
    });

    test('an instalment keeps the booking date and the merchant, not the purchase', () {
      ParsedRow r = row(
        tx(
          amount: "100.00",
          bookingDate: "2026-11-15",
          valueDate: "2026-11-15",
          remittance: [
            "Plata la POS;Rata 3 din 12 aferenta tranzactiei EPOS 15/08/2026 000000000001RON "
                "TID:123456AB gadget*hub-store EXAMPLE STREET 1 ROM 40001234 valoare tranzactie: "
                "1200.00 RON 12 rate RRN:600000000002 comision tranzactie 0.00 RON  OD Rata 03;"
                "REF: 000ABCD000000002",
          ],
        ),
        "Banca Transilvania",
      );
      expect(r.kindHint, "instalment");
      expect(r.counterparty, "gadget*hub-store");
      expect(r.eventDate, DateTime(2026, 11, 15));
      expect(r.eventDateFromBooking, isTrue);
      expect(r.originalAmount, isNull);
    });

    test('labels name interest, tax and fees', () {
      ParsedRow interest = row(
        tx(indicator: "CRDT", amount: "4.10", remittance: ["Dobanda depozit;REF: A00TEST000001"]),
        "Banca Transilvania",
      );
      expect(interest.kindHint, "interest");
      expect(interest.counterparty, "Dobanda depozit");
      expect(
        row(tx(amount: "0.41", remittance: ["Impozit pe dobanda;REF: A00TEST000002"]),
                "Banca Transilvania")
            .kindHint,
        "tax",
      );
      expect(
        row(
          tx(
            amount: "2.00",
            creditor: "NORTHBANK",
            remittance: ["Comision plata OP;fee;NORTHBANK;RO00TEST0000000000000005;NBNKRO00;REF: 1"],
          ),
          "Banca Transilvania",
        ).kindHint,
        "fee",
      );
    });
  });

  group('UniCredit', () {
    test('a card row reads the fixed-width columns', () {
      Map<String, dynamic> t = tx(
        entryReference: "1234567890",
        valueDate: "2026-11-04",
        debtor: "ION POPESCU",
        remittance: [
          "+CMS CLT-0000000001                Card 4000-12XX-XXXX-4821           "
              "2026.11.02 CAFE LUNA               CUMPARARE PRIN POS",
        ],
      );
      ParsedRow r = row(t, "UniCredit Bank");
      expect(r.counterparty, "CAFE LUNA");
      expect(r.eventDate, DateTime(2026, 11, 2));
      expect(r.eventDateFromBooking, isFalse);
      expect(r.kindHint, "card");
      expect(parseRemittance("UniCredit Bank", t).cardLast4, "4821");

      ParsedRow atm = row(
        tx(
          remittance: [
            "+CMS CLT-0000000002                Card 4000-12XX-XXXX-4821           "
                "2026.11.05 STR EXEMPLU 1 CLUJ      RETRAGERI DE NUMERAR  DE LA ATM-UL",
          ],
        ),
        "UniCredit Bank",
      );
      expect(atm.kindHint, "atm");
      expect(atm.counterparty, "STR EXEMPLU 1 CLUJ");
    });

    test('interest and its tax share one entry_reference but keep separate references', () {
      ParsedRow interest = row(
        tx(
          entryReference: "123456789",
          indicator: "CRDT",
          amount: "5.00",
          bookingDate: "2026-11-30",
          valueDate: "2026-11-30",
          creditor: "ION POPESCU",
          remittance: ["DOBANDA APLICATA CONTULUI 30/11/26"],
        ),
        "UniCredit Bank",
      );
      ParsedRow tax = row(
        tx(
          entryReference: "123456789",
          amount: "0.50",
          bookingDate: "2026-11-30",
          valueDate: "2026-11-30",
          debtor: "ION POPESCU",
          remittance: ["IMPOZIT DOB (5,00 RON)"],
        ),
        "UniCredit Bank",
      );
      expect(interest.kindHint, "interest");
      expect(interest.amount, 5);
      expect(interest.counterparty, "DOBANDA APLICATA CONTULUI");
      expect(tax.kindHint, "tax");
      expect(tax.amount, -0.5);
      expect(tax.counterparty, "IMPOZIT DOB");
      expect(interest.groupRef, tax.groupRef);
      expect(interest.eventDateFromBooking, isTrue);

      List<String> refs = sourceRefs(ExternalSourceKind.psd2, [interest, tax], decimals: 2);
      expect(refs, ["123456789|C|5.00", "123456789|D|0.50"]);
    });

    test('loan legs, deposits and a currency exchange', () {
      String? kind(List<String> text, {String indicator = "DBIT"}) =>
          row(tx(indicator: indicator, remittance: text), "UniCredit Bank").kindHint;
      expect(kind(["PL:P/12ABC34                       TIMI 12345678-001"]), "instalment");
      expect(kind(["PL:I/12ABC34                       TIMI 12345678-001"]), "interest");
      expect(kind(["PL:F/GEB/12ABC34                   TIMI 12345678-001"]), "fee");
      expect(kind(["TERM DEPOSIT PRINCIPAL             00000000000001 12345678"]), "transfer");
      expect(kind(["TERM DEPOSIT INTEREST              00000000000001 12345678"],
          indicator: "CRDT"), "interest");

      ParsedRow exchange = row(
        tx(amount: "497.00", creditor: "ION POPESCU", remittance: ["EUR 100,00 @4,9700"]),
        "UniCredit Bank",
      );
      expect(exchange.kindHint, "exchange");
      expect(exchange.amount, -497);
      expect(exchange.originalAmount, -100);
      expect(exchange.originalCurrency, "eur");
    });

    test('a payment message with the other party\'s account is a transfer', () {
      ParsedRow r = row(
        tx(
          amount: "75.00",
          creditor: "Ana Pop",
          creditorAccount: {"iban": "RO00TEST0000000000000006"},
          debtor: "ION POPESCU",
          remittance: ["dinner"],
        ),
        "UniCredit Bank",
      );
      expect(r.counterparty, "Ana Pop");
      expect(r.kindHint, "transfer");
      expect(r.note, "dinner");
    });
  });

  group('Revolut', () {
    test('a card payment names the creditor and dates by booking', () {
      ParsedRow r = row(
        tx(
          entryReference: "6f1c0000-0000-4000-8000-000000000001",
          amount: "18.00",
          currency: "EUR",
          bookingDate: "2026-11-03",
          valueDate: "2026-11-04",
          creditor: "ZIPRIDE",
          debtor: "Ion Popescu",
          code: {"code": "CARD_PAYMENT"},
          remittance: ["Zipride *trip"],
        ),
        "Revolut",
        currency: "EUR",
      );
      expect(r.amount, -18);
      expect(r.counterparty, "ZIPRIDE");
      expect(r.kindHint, "card");
      expect(r.eventDate, DateTime(2026, 11, 3));
      expect(r.eventDateFromBooking, isTrue);
      expect(r.sourceId, "6f1c0000-0000-4000-8000-000000000001");
    });

    test('an exchange, a top-up and a transfer', () {
      ParsedRow exchange = row(
        tx(amount: "500.00", code: {"code": "EXCHANGE"}, remittance: ["Exchanged to EUR"]),
        "Revolut",
      );
      expect(exchange.kindHint, "exchange");
      expect(exchange.counterparty, "Exchanged to EUR");

      Map<String, dynamic> topup = tx(
        indicator: "CRDT",
        amount: "200.00",
        code: {"code": "TOPUP"},
        remittance: ["Google Pay Top-Up by *4821"],
      );
      expect(row(topup, "Revolut").kindHint, "topup");
      expect(parseRemittance("Revolut", topup).cardLast4, "4821");

      ParsedRow transfer = row(
        tx(amount: "30.00", code: {"code": "TRANSFER"}, remittance: ["To the cinema", "To Ana P"]),
        "Revolut",
      );
      expect(transfer.kindHint, "transfer");
      expect(transfer.counterparty, "Ana P");
      expect(transfer.note, "To the cinema · To Ana P");

      expect(row(tx(code: {"code": "CHARGE"}), "Revolut").kindHint, "fee");
      expect(row(tx(indicator: "CRDT", code: {"code": "CHARGE_REFUND"}), "Revolut").kindHint,
          "refund");
    });
  });

  group('every bank', () {
    test('statuses', () {
      ExternalRowStatus status(String? s) => row(tx(status: s), "Northbank").status;
      expect(status("BOOK"), ExternalRowStatus.booked);
      expect(status("PDNG"), ExternalRowStatus.pending);
      expect(status("HOLD"), ExternalRowStatus.pending);
      expect(status("SCHD"), ExternalRowStatus.pending);
      expect(status("CNCL"), ExternalRowStatus.voided);
      expect(status("RJCT"), ExternalRowStatus.voided);
      expect(status("OTHR"), ExternalRowStatus.booked);
      expect(status(null), ExternalRowStatus.booked);
    });

    test('signs come from the indicator', () {
      expect(row(tx(indicator: "CRDT", amount: "10.00"), "Northbank").amount, 10);
      expect(row(tx(indicator: "DBIT", amount: "10.00"), "Northbank").amount, -10);
      expect(row(tx(indicator: "DBIT", amount: "-10.00"), "Northbank").amount, -10);
      expect(row(tx(indicator: null, amount: "-10.00"), "Northbank").amount, -10);
      expect(row(tx(indicator: null, amount: "10.00"), "Northbank").amount, 10);
    });

    test('an amount in another currency is kept only as the original amount', () {
      ParsedRow r = row(tx(amount: "12.00", currency: "EUR"), "Northbank");
      expect(r.amount, isNull);
      expect(r.originalAmount, -12);
      expect(r.originalCurrency, "eur");
      expect(row(tx(currency: "ron"), "Northbank").amount, -23.40);
    });

    test('the instructed amount is what a card payment abroad paid, before the text', () {
      Map<String, Object?> rate(Object? amount, {String currency = "EUR"}) => {
            "exchange_rate": {
              "unit_currency": "RON",
              "exchange_rate": "5.0983",
              "instructed_amount": {"currency": currency, "amount": amount},
            },
          };
      ParsedRow r = row(tx(amount: "61.18", extra: rate("12.00")), "Unknown");
      expect((r.amount, r.originalAmount, r.originalCurrency), (-61.18, -12, "eur"));
      r = row(tx(amount: "61.18", indicator: "CRDT", extra: rate("12.00")), "Unknown");
      expect((r.amount, r.originalAmount), (61.18, 12));
      // One in the account's currency, or without an amount, says nothing.
      expect(row(tx(extra: rate("23.40", currency: "RON")), "Unknown").originalAmount, isNull);
      expect(row(tx(extra: rate("0")), "Unknown").originalAmount, isNull);
      expect(row(tx(extra: rate(null)), "Unknown").originalCurrency, isNull);
    });
    test('dates fall back from the transaction date to the value date', () {
      ParsedRow both = row(tx(transactionDate: "2026-11-02", bookingDate: "2026-11-04"), "Northbank");
      expect(both.eventDate, DateTime(2026, 11, 2));
      expect(both.eventDateFromBooking, isFalse);

      ParsedRow valueOnly =
          row(tx(bookingDate: null, valueDate: "2026-11-05"), "Northbank");
      expect(valueOnly.eventDate, DateTime(2026, 11, 5));
      expect(valueOnly.eventDateFromBooking, isTrue);
      expect(valueOnly.bookingDate, isNull);

      ParsedRow epoch = row(tx(bookingDate: "1970-01-01", valueDate: "2026-11-06"), "Northbank");
      expect(epoch.eventDate, DateTime(2026, 11, 6));
      expect(epoch.bookingDate, isNull);

      Map<String, dynamic> undated = tx(bookingDate: null);
      expect(() => row(undated, "Northbank"), throwsFormatException);
      ParsedRow fetched = psd2Row(undated,
          aspspName: "Northbank", accountCurrency: "RON", fetchedAt: DateTime(2026, 12, 3));
      expect(fetched.eventDate, DateTime(2026, 12, 3));
      expect(fetched.eventDateFromBooking, isTrue);
    });

    test('counterparty falls back to the first line, and a row without a reference has none', () {
      ParsedRow r = row(
        tx(entryReference: null, remittance: ["CAFE LUNA 0042", "table 4"]),
        "Northbank",
      );
      expect(r.counterparty, "CAFE LUNA 0042");
      expect(r.note, "CAFE LUNA 0042 · table 4");
      expect(r.sourceId, isNull);
      expect(r.groupRef, isNull);
      expect(row(tx(remittance: []), "Northbank").note, isNull);
    });

    test('the merchant category code and a generic kind', () {
      ParsedRow r = row(
        tx(extra: {"merchant_category_code": "5812"}, code: {"code": "PMNT-CCRD-POSD"}),
        "Northbank",
      );
      expect(r.mcc, 5812);
      expect(r.kindHint, "card");
    });

    test('balance types', () {
      expect(externalBalanceTypeOf("CLBD"), ExternalBalanceType.closingBooked);
      expect(externalBalanceTypeOf("ITAV"), ExternalBalanceType.interimAvailable);
      expect(externalBalanceTypeOf("XPCD"), ExternalBalanceType.expected);
      expect(externalBalanceTypeOf("xpcd"), ExternalBalanceType.expected);
      expect(externalBalanceTypeOf("CLAV"), ExternalBalanceType.other);
      expect(externalBalanceTypeOf("OPBD"), ExternalBalanceType.other);
    });
  });

  test('amounts print with either decimal separator', () {
    expect(parseRemittanceAmount("1.234,56"), 1234.56);
    expect(parseRemittanceAmount("1,234.56"), 1234.56);
    expect(parseRemittanceAmount("10,50"), 10.50);
    expect(parseRemittanceAmount("1.234"), 1234);
    expect(parseRemittanceAmount("250"), 250);
    expect(parseRemittanceAmount("none"), isNull);
  });
}
