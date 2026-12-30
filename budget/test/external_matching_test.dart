import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/matching.dart';
import 'package:flutter_test/flutter_test.dart';

// The matching engine's passes on plain inputs (docs/features/external-accounts.md §7.4). Data is
// invented. external_match_runner_test.dart covers loading the inputs from the database.
void main() {
  const MatchAccount current =
      MatchAccount(pk: "a", walletPk: "w", currency: "ron", autoLink: true, decimals: 2);

  MatchExternal x(String pk, int month, int day, double amount,
          {String? name,
          String? counterparty,
          String? note,
          String? merchantKey,
          String? groupRef,
          String? kindHint,
          DateTime? booked,
          (int, int)? time,
          Set<String> rejected = const {}}) =>
      MatchExternal(
        pk: pk,
        eventDate: DateTime(2026, month, day, time?.$1 ?? 0, time?.$2 ?? 0),
        timeKnown: time != null,
        amount: amount,
        bookingDate: booked,
        displayName: name,
        counterparty: counterparty,
        note: note,
        merchantKey: merchantKey,
        groupRef: groupRef,
        kindHint: kindHint,
        rejected: rejected,
      );

  MatchEntry t(String pk, int month, int day, double total, String name,
          {String wallet = "w",
          bool composite = false,
          String note = "",
          (int, int) time = (12, 0)}) =>
      MatchEntry(
        key: (composite ? "c:" : "t:") + pk,
        walletPk: wallet,
        date: DateTime(2026, month, day, time.$1, time.$2),
        total: total,
        name: name,
        note: note,
        composite: composite,
      );

  group("example 5: round amounts", () {
    MatchInput input({Map<String, MatchPrevious> previous = const {}}) => MatchInput(
          account: current,
          externals: [
            x("X1", 11, 2, -1500,
                name: "Ilinca Brad", counterparty: "ILINCA BRAD", note: "november"),
            x("X2", 11, 2, -1500,
                name: "Autofix Service", counterparty: "AUTOFIX SERVICE SRL"),
          ],
          entries: [
            t("T1", 11, 1, -1500, "Rent Ilinca"),
            t("T2", 11, 2, -1500, "Car service"),
          ],
          previous: previous,
        );

    test("pairs by name and links only the unique pair", () {
      Map<String, MatchOutcome> result = runMatching(input());
      expect(result["X2"]!.kind, ExternalMatchKind.autoLinked);
      expect(result["X2"]!.entryKey, "t:T2");
      expect(result["X2"]!.cost, closeTo(-1.5, 1e-9));
      expect(result["X1"]!.kind, ExternalMatchKind.suggested);
      expect(result["X1"]!.entryKey, "t:T1");
      expect(result["X1"]!.cost, closeTo(-0.5, 1e-9));
      MatchReason reason = MatchReason.decode(result["X1"]!.reason);
      expect(reason.gap, -1);
      expect(reason.similarity, closeTo(0.5, 1e-9));
    });

    test("an automatic link stays when a cheaper candidate arrives", () {
      Map<String, MatchOutcome> first = runMatching(input());
      MatchInput later = MatchInput(
        account: current,
        externals: input().externals,
        entries: [...input().entries, t("T9", 11, 2, -1500, "Autofix service")],
        previous: {
          for (MapEntry<String, MatchOutcome> e in first.entries)
            e.key: MatchPrevious(kind: e.value.kind, entryKey: e.value.entryKey),
        },
      );
      Map<String, MatchOutcome> result = runMatching(later);
      expect(result["X2"]!.kind, ExternalMatchKind.autoLinked);
      expect(result["X2"]!.entryKey, "t:T2");
    });

    test("a rejected candidate is never proposed again", () {
      MatchInput rejected = MatchInput(
        account: current,
        externals: [
          x("X2", 11, 2, -1500,
              name: "Autofix Service", counterparty: "AUTOFIX SERVICE SRL", rejected: {"t:T2"}),
        ],
        entries: input().entries,
      );
      Map<String, MatchOutcome> result = runMatching(rejected);
      expect(result["X2"]!.entryKey, "t:T1");
      expect(result["X2"]!.kind, ExternalMatchKind.suggested);
    });

    test("nothing links automatically when the account's switch is off", () {
      MatchInput off = MatchInput(
        account:
            const MatchAccount(pk: "a", walletPk: "w", currency: "ron", autoLink: false, decimals: 2),
        externals: input().externals,
        entries: input().entries,
      );
      expect(runMatching(off).values.map((o) => o.kind),
          everyElement(ExternalMatchKind.suggested));
    });
  });

  group("the automatic rule", () {
    MatchOutcome single(MatchExternal external, MatchEntry entry) => runMatching(
        MatchInput(account: current, externals: [external], entries: [entry]))[external.pk]!;

    test("gap window is −3 to +2 days", () {
      expect(single(x("X", 11, 10, -23.4, name: "ZipRide"), t("T", 11, 7, -23.4, "ZipRide")).kind,
          ExternalMatchKind.autoLinked);
      expect(single(x("X", 11, 10, -23.4, name: "ZipRide"), t("T", 11, 6, -23.4, "ZipRide")).kind,
          ExternalMatchKind.suggested);
      expect(single(x("X", 11, 10, -23.4, name: "ZipRide"), t("T", 11, 12, -23.4, "ZipRide")).kind,
          ExternalMatchKind.autoLinked);
      expect(single(x("X", 11, 10, -23.4, name: "ZipRide"), t("T", 11, 13, -23.4, "ZipRide")).kind,
          ExternalMatchKind.suggested);
    });

    test("names must agree", () {
      expect(single(x("X", 12, 14, -9.5, name: "Café Luna"), t("T", 12, 14, -9.5, "Coffee")).kind,
          ExternalMatchKind.suggested);
      expect(single(x("X", 12, 14, -9.5, name: "Café Luna"), t("T", 12, 14, -9.5, "café luna")).kind,
          ExternalMatchKind.autoLinked);
    });

    test("a competitor within the margin keeps it a suggestion", () {
      Map<String, MatchOutcome> result = runMatching(MatchInput(
        account: current,
        externals: [x("X", 12, 14, -9.5, name: "Café Luna")],
        entries: [
          t("T1", 12, 14, -9.5, "Cafe Luna"),
          t("T2", 12, 14, -9.5, "Luna"),
        ],
      ));
      expect(result["X"]!.kind, ExternalMatchKind.suggested);
      expect(result["X"]!.entryKey, "t:T1");
    });

    test("exact amounts within 12 days are suggestions from pass 2", () {
      MatchOutcome outcome =
          single(x("X", 11, 20, -52.1, name: "Telco Plus"), t("T", 11, 10, -52.1, "Telco Plus"));
      expect(outcome.kind, ExternalMatchKind.suggested);
      expect(outcome.pass, 2);
      expect(single(x("X", 11, 23, -52.1), t("T", 11, 10, -52.1, "Telco")).kind,
          ExternalMatchKind.none);
    });
  });

  group("identical payments", () {
    Map<String, String?> links(List<MatchExternal> externals, List<MatchEntry> entries) => {
          for (MapEntry<String, MatchOutcome> o
              in runMatching(MatchInput(account: current, externals: externals, entries: entries))
                  .entries)
            o.key: o.value.kind == ExternalMatchKind.autoLinked ? o.value.entryKey : null,
        };

    test("as many entries as bank rows link one to one, by closest time", () {
      expect(
        links([
          x("X1", 12, 4, -9.5, name: "Café Luna", time: (8, 10)),
          x("X2", 12, 4, -9.5, name: "Café Luna", time: (16, 55)),
          x("X3", 12, 4, -9.5, name: "Café Luna", time: (12, 30)),
        ], [
          t("A", 12, 4, -9.5, "Café Luna", time: (17, 0)),
          t("B", 12, 4, -9.5, "Café Luna", time: (12, 20)),
          t("C", 12, 4, -9.5, "Café Luna", time: (8, 12)),
        ]),
        {"X1": "t:C", "X2": "t:A", "X3": "t:B"},
      );
    });

    test("without times they still link one to one", () {
      Map<String, String?> result = links([
        x("X1", 12, 4, -9.5, name: "Café Luna"),
        x("X2", 12, 4, -9.5, name: "Café Luna"),
      ], [
        t("A", 12, 4, -9.5, "Café Luna"),
        t("B", 12, 4, -9.5, "Café Luna"),
      ]);
      expect(result, {"X1": "t:A", "X2": "t:B"});
    });

    test("a bank row dated a day later takes the entry that is left", () {
      expect(
        links([
          x("X1", 12, 4, -9.5, name: "Café Luna"),
          x("X2", 12, 5, -9.5, name: "Café Luna"),
        ], [
          t("A", 12, 4, -9.5, "Café Luna", time: (8, 12)),
          t("B", 12, 4, -9.5, "Café Luna", time: (16, 57)),
        ]),
        {"X1": "t:A", "X2": "t:B"},
      );
    });

    test("with more bank rows than entries, only the surplus stays unlinked", () {
      expect(
        links([
          x("X1", 12, 4, -9.5, name: "Café Luna", time: (8, 10)),
          x("X2", 12, 4, -9.5, name: "Café Luna", time: (16, 55)),
        ], [
          t("A", 12, 4, -9.5, "Café Luna", time: (16, 57)),
        ]),
        {"X1": null, "X2": "t:A"},
      );
    });

    test("an entry between two days of equal payments stays a suggestion", () {
      expect(
        links([
          x("X1", 12, 4, -9.5, name: "Café Luna"),
          x("X2", 12, 6, -9.5, name: "Café Luna"),
        ], [
          t("A", 12, 5, -9.5, "Café Luna"),
        ]),
        {"X1": null, "X2": null},
      );
    });

    test("equal amounts of two merchants are not identical", () {
      expect(
        links([
          x("X1", 12, 4, -20, name: "Luna Bar"),
          x("X2", 12, 4, -20, name: "Luna Shop"),
        ], [
          t("A", 12, 4, -20, "Luna"),
          t("B", 12, 4, -20, "Luna"),
        ]),
        {"X1": null, "X2": null},
      );
    });
  });

  test("example 6: interest and its tax make one group", () {
    DateTime booked = DateTime(2026, 11, 30);
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [
        x("X3", 11, 30, 10, name: "Interest Credit", groupRef: "R1", booked: booked),
        x("X4", 11, 30, -1.5, name: "Interest Tax", groupRef: "R1", booked: booked),
        x("X5", 11, 30, -1.5, name: "Card fee", booked: DateTime(2026, 12, 1)),
      ],
      entries: [t("T3", 11, 30, 8.5, "Interest")],
    ));
    expect(result["X3"]!.kind, ExternalMatchKind.groupSuggested);
    expect(result["X4"]!.kind, ExternalMatchKind.groupSuggested);
    expect(result["X3"]!.groupId, result["X4"]!.groupId);
    expect(result["X3"]!.entryKey, "t:T3");
    expect(result["X5"]!.kind, ExternalMatchKind.none);
  });

  test("rows booked on one day make a group up to 12 days from the entry", () {
    // Interest and its tax, booked on Nov 27, and the monthly interest the user records on Dec 1.
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [
        x("X1", 11, 27, 139.66, name: "Dobanda Aplicata Contului"),
        x("X2", 11, 27, -13.97, name: "Impozit Dob"),
        x("X3", 11, 25, 20, name: "Transfer"),
        x("X4", 11, 20, -6.03, name: "Fee"),
      ],
      entries: [t("T1", 12, 1, 125.69, "Dobândă")],
    ));
    expect(result["X1"]!.kind, ExternalMatchKind.groupSuggested);
    expect(result["X2"]!.kind, ExternalMatchKind.groupSuggested);
    expect(result["X1"]!.groupId, result["X2"]!.groupId);
    expect(result["X1"]!.entryKey, "t:T1");
    expect(MatchReason.decode(result["X2"]!.reason).gap, 4);
    expect(result["X3"]!.kind, ExternalMatchKind.none);
    expect(result["X4"]!.kind, ExternalMatchKind.none);
  });

  test("rows of different days still need to be within 3 days", () {
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [
        x("X1", 11, 26, -40, name: "Grocer"),
        x("X2", 11, 27, -60, name: "Grocer"),
      ],
      entries: [t("T1", 12, 1, -100, "Groceries")],
    ));
    expect(result["X1"]!.kind, ExternalMatchKind.none);
    expect(result["X2"]!.kind, ExternalMatchKind.none);
  });

  test("mixed signs need the same booking day", () {
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [
        x("X3", 11, 30, 10, name: "Interest", booked: DateTime(2026, 11, 30)),
        x("X4", 11, 30, -1.5, name: "Interest tax", booked: DateTime(2026, 12, 1)),
      ],
      entries: [t("T3", 11, 30, 8.5, "Interest")],
    ));
    expect(result["X3"]!.kind, isNot(ExternalMatchKind.groupSuggested));
  });

  test("a composite is one candidate with its total", () {
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [x("X", 12, 6, -90, name: "Pizzeria")],
      entries: [t("C1", 12, 6, -90, "Pizzeria", composite: true)],
    ));
    expect(result["X"]!.entryKey, "c:C1");
    expect(result["X"]!.kind, ExternalMatchKind.autoLinked);
  });

  test("pass 4 suggests combining 2–4 plain transactions", () {
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [x("X", 12, 6, -90, name: "Pizzeria")],
      entries: [
        t("T1", 12, 6, -30, "Pizza"),
        t("T2", 12, 6, -60, "Friends' share"),
        t("T3", 12, 6, -45, "Groceries"),
      ],
    ));
    expect(result["X"]!.kind, ExternalMatchKind.splitSuggested);
    expect(result["X"]!.entryKeys, ["t:T1", "t:T2"]);
  });

  test("a composite's items never combine again", () {
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [x("X", 12, 6, -120, name: "Pizzeria")],
      entries: [
        t("C1", 12, 6, -90, "Pizzeria", composite: true),
        t("T2", 12, 6, -30, "Drinks"),
      ],
    ));
    expect(result["X"]!.kind, ExternalMatchKind.none);
  });

  test("pass 5 suggests a close amount on nearly the same day", () {
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [x("X", 12, 12, -61.18, name: "BookNook")],
      entries: [t("T", 12, 12, -59.64, "BookNook")],
    ));
    expect(result["X"]!.kind, ExternalMatchKind.suggested);
    expect(result["X"]!.pass, 5);
    expect(MatchReason.decode(result["X"]!.reason).amountDifference, closeTo(-1.54, 1e-9));
  });

  test("pass 6 finds the amount in another wallet", () {
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [x("X", 12, 9, -84, name: "FreshMart")],
      entries: [],
      otherEntries: [t("T", 12, 9, -84, "FreshMart", wallet: "cash")],
    ));
    expect(result["X"]!.kind, ExternalMatchKind.otherAccountSuggested);
    expect(result["X"]!.entryKey, "t:T");
    expect(MatchReason.decode(result["X"]!.reason).walletPk, "cash");
  });

  group("a friend's payment", () {
    MatchExternal payment = x("X", 12, 8, 60,
        name: "Tudor Sava",
        counterparty: "TUDOR SAVA",
        note: "pizza friday",
        merchantKey: "TUDOR SAVA",
        kindHint: "transfer");
    List<MatchPastDebit> earlier = [
      MatchPastDebit(
          merchantKey: "TUDOR SAVA", eventDate: DateTime(2026, 11, 20), amount: -100, entryKey: "t:P"),
    ];

    test("matches the settle-up transfer entered earlier", () {
      Map<String, MatchOutcome> result = runMatching(MatchInput(
        account: current,
        externals: [payment],
        entries: [t("L", 12, 8, 60, "Settle up", note: "Tudor pizza")],
        pastDebits: earlier,
      ));
      expect(result["X"]!.kind, ExternalMatchKind.autoLinked);
      expect(result["X"]!.entryKey, "t:L");
    });

    test("never becomes a refund suggestion", () {
      Map<String, MatchOutcome> result = runMatching(MatchInput(
        account: current,
        externals: [payment],
        entries: [],
        pastDebits: earlier,
      ));
      expect(result["X"]!.kind, ExternalMatchKind.none);
    });
  });

  group("pass 7", () {
    test("opposite amounts in two linked accounts look like a transfer", () {
      Map<String, MatchOutcome> result = runMatching(MatchInput(
        account: current,
        externals: [x("X", 12, 1, -500, name: "Transfer")],
        entries: [],
        otherExternals: [
          MatchOtherExternal(
              pk: "Y", accountPk: "b", currency: "ron", eventDate: DateTime(2026, 12, 1), amount: 500),
        ],
      ));
      expect(result["X"]!.kind, ExternalMatchKind.transferSuggested);
      expect(MatchReason.decode(result["X"]!.reason).otherExternal, "Y");
    });

    test("both accounts pair the same rows of several equal transfers, the nearest first", () {
      const MatchAccount savings =
          MatchAccount(pk: "b", walletPk: "v", currency: "ron", autoLink: true, decimals: 2);
      List<MatchExternal> out = [x("A1", 12, 1, -100), x("A2", 12, 2, -100), x("A3", 12, 9, -100)];
      List<MatchExternal> into = [x("B1", 12, 2, 100), x("B2", 12, 3, 100), x("B3", 12, 3, 100)];
      Map<String, String?> pairsOf(MatchAccount account, List<MatchExternal> own, List<MatchExternal> others) => {
            for (MapEntry<String, MatchOutcome> o in runMatching(MatchInput(
              account: account,
              externals: own,
              entries: [],
              otherExternals: [
                for (MatchExternal o in others)
                  MatchOtherExternal(
                      pk: o.pk, accountPk: "other", currency: "ron", eventDate: o.eventDate, amount: o.amount!),
              ],
            )).entries)
              if (o.value.kind == ExternalMatchKind.transferSuggested)
                o.key: MatchReason.decode(o.value.reason).otherExternal,
          };
      expect(pairsOf(current, out, into), {"A1": "B2", "A2": "B1"});
      expect(pairsOf(savings, into, out), {"B1": "A2", "B2": "A1"});
    });

    test("the bank paid an unpaid bill", () {
      Map<String, MatchOutcome> result = runMatching(MatchInput(
        account: current,
        externals: [x("X", 12, 3, -52.1, name: "Telco Plus")],
        entries: [],
        dues: [MatchDue(key: "t:D", date: DateTime(2026, 12, 3), amount: -50, name: "Phone bill")],
      ));
      expect(result["X"]!.kind, ExternalMatchKind.markPaidSuggested);
      expect(result["X"]!.entryKey, "t:D");
    });

    test("a credit from a merchant paid earlier looks like a refund", () {
      Map<String, MatchOutcome> result = runMatching(MatchInput(
        account: current,
        externals: [x("X", 12, 2, 49, name: "GadgetHub", merchantKey: "PAYFLOW*GADGETHUB.RO")],
        entries: [],
        pastDebits: [
          MatchPastDebit(
              merchantKey: "PAYFLOW*GADGETHUB.RO",
              eventDate: DateTime(2026, 11, 20),
              amount: -249,
              entryKey: "t:P"),
        ],
      ));
      expect(result["X"]!.kind, ExternalMatchKind.refundSuggested);
      expect(result["X"]!.entryKey, "t:P");
    });

    test("a refund belongs to the purchase of its amount, else to the newest one", () {
      MatchPastDebit ride(String key, int day, int hour, double amount) => MatchPastDebit(
          merchantKey: "ZIPRIDE*TRIP",
          eventDate: DateTime(2026, 12, day, hour),
          amount: amount,
          entryKey: "t:" + key);
      String? refunded(double credit, List<MatchPastDebit> debits) => runMatching(MatchInput(
            account: current,
            externals: [x("X", 12, 13, credit, name: "ZipRide", merchantKey: "ZIPRIDE*TRIP")],
            entries: [],
            pastDebits: debits,
          ))["X"]!
              .entryKey;

      List<MatchPastDebit> debits = [
        ride("first", 3, 18, -14.12),
        ride("fare", 3, 19, -14.99),
        ride("trip", 9, 12, -80),
      ];
      expect(refunded(14.12, debits), "t:first");
      expect(refunded(14.12, debits.reversed.toList()), "t:first");
      // Of two purchases of the same amount, the newest.
      expect(refunded(14.12, [...debits, ride("again", 5, 8, -14.12)]), "t:again");
      // Part of a purchase.
      expect(refunded(10, debits), "t:trip");
    });

    test("a refund larger than the purchase is not one", () {
      Map<String, MatchOutcome> result = runMatching(MatchInput(
        account: current,
        externals: [x("X", 12, 2, 300, name: "GadgetHub", merchantKey: "PAYFLOW*GADGETHUB.RO")],
        entries: [],
        pastDebits: [
          MatchPastDebit(
              merchantKey: "PAYFLOW*GADGETHUB.RO",
              eventDate: DateTime(2026, 11, 20),
              amount: -249,
              entryKey: "t:P"),
        ],
      ));
      expect(result["X"]!.kind, ExternalMatchKind.none);
    });
  });

  test("each entry is used once across passes", () {
    Map<String, MatchOutcome> result = runMatching(MatchInput(
      account: current,
      externals: [
        x("X1", 11, 3, -23.4, name: "ZipRide"),
        x("X2", 11, 3, -23.4, name: "ZipRide"),
      ],
      entries: [t("T", 11, 3, -23.4, "ZipRide")],
    ));
    expect(result.values.where((o) => o.entryKey == "t:T"), hasLength(1));
  });

  test("results are the same in any input order", () {
    List<MatchExternal> externals = [
      x("X1", 11, 4, -9.5, name: "Cafe Luna"),
      x("X2", 11, 4, -9.5, name: "Cafe Luna"),
    ];
    List<MatchEntry> entries = [
      t("T1", 11, 4, -9.5, "Cafe Luna"),
      t("T2", 11, 4, -9.5, "Cafe Luna"),
    ];
    Map<String, MatchOutcome> a =
        runMatching(MatchInput(account: current, externals: externals, entries: entries));
    Map<String, MatchOutcome> b = runMatching(MatchInput(
        account: current,
        externals: externals.reversed.toList(),
        entries: entries.reversed.toList()));
    expect(a, b);
  });

  group("a payment that only one side states in another currency", () {
    // 12.00 euros that the user paid at Streambox, at about 59.64 lei.
    MatchEntry euros(int day, {double sign = -1}) => MatchEntry(
          key: "t:euros",
          walletPk: "w",
          date: DateTime(2026, 11, day, 12),
          total: 59.64 * sign,
          name: "Streambox",
          originalAmount: 12 * sign,
          originalCurrency: "eur",
          estimated: true,
        );

    test("is suggested up to 25 % off", () {
      MatchOutcome? result = runMatching(MatchInput(
        account: current,
        externals: [x("X", 11, 12, -67, name: "Streambox")],
        entries: [euros(12)],
      ))["X"];
      expect((result!.kind, result.pass, result.entryKey),
          (ExternalMatchKind.suggested, otherCurrencyPass, "t:euros"));
    });

    test("comes after a pending bill of the exact amount", () {
      MatchOutcome? result = runMatching(MatchInput(
        account: current,
        externals: [x("X", 11, 12, -67, name: "Streambox")],
        entries: [euros(12)],
        dues: [MatchDue(key: "t:bill", date: DateTime(2026, 11, 16), amount: -67, name: "Streambox")],
      ))["X"];
      expect((result!.kind, result.entryKey), (ExternalMatchKind.markPaidSuggested, "t:bill"));
    });

    test("comes after the refund of an earlier payment", () {
      MatchOutcome? result = runMatching(MatchInput(
        account: current,
        externals: [x("X", 11, 12, 67, name: "Streambox", merchantKey: "streambox")],
        entries: [euros(12, sign: 1)],
        pastDebits: [
          MatchPastDebit(
              merchantKey: "streambox", eventDate: DateTime(2026, 11, 2), amount: -67, entryKey: "t:paid"),
        ],
      ))["X"];
      expect((result!.kind, result.entryKey), (ExternalMatchKind.refundSuggested, "t:paid"));
    });
  });
}
