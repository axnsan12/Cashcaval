import 'package:budget/colors.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'widget_harness.dart';

// Shows `home` with Cashcaval's English strings, as a user reads them, and a snackbar host.
Future<void> pumpApp(WidgetTester tester, Widget home,
    {double textScale = 1}) async {
  await tester.pumpWidget(EasyLocalization(
    supportedLocales: [Locale("en")],
    startLocale: Locale("en"),
    fallbackLocale: Locale("en"),
    saveLocale: false,
    path: "unused",
    assetLoader: const EnglishTranslations(),
    child: Builder(
      builder: (context) => MaterialApp(
        navigatorKey: navigatorKey,
        theme: getLightTheme(),
        localizationsDelegates: context.localizationDelegates,
        supportedLocales: context.supportedLocales,
        locale: context.locale,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: Stack(children: [child!, GlobalSnackbar(key: snackbarKey)]),
        ),
        home: home,
      ),
    ),
  ));
  for (int i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget scrolling(Widget child) =>
    Scaffold(body: SingleChildScrollView(child: child));
