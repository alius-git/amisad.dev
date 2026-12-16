// LICENSEURI https://yuruna.link/license
// Copyright (c) 2019-2026 by Alisson Sol et al.
// GUID: 427a1d43-d2f9-4650-8db9-4e01a1f71024
import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:amisad_buyer/main.dart';

void main() {
  testWidgets('Submit sends the buyer budget in cents and the need context', (tester) async {
    Map<String, dynamic>? need;
    await tester.pumpWidget(MaterialApp(home: NeedsScreen(
      post: (url, body) async {
        if (url.endsWith('/tokens')) return {'token': 't'};
        need = jsonDecode(body['envelope'] as String) as Map<String, dynamic>;
        return {'handle': 'h', 'offer': {'title': 'Gift'}};
      },
    )));
    expect(find.text('This app sends your request and budget to AmisAd. Use test data only.'), findsOneWidget);
    expect(find.text('Buyer budget'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Gift');
    await tester.enterText(find.byType(TextField).last, '12.34');
    await tester.tap(find.text('Submit'));
    await tester.pumpAndSettle();
    expect(need?['budget_cents'], 1234);
    expect(need?['context'], 'Gift');
    expect(need?['auto_close'], isTrue);
  });

  testWidgets('late submit cannot update a disposed screen', (tester) async {
    final token = Completer<Map<String, dynamic>>();
    var calls = 0;
    await tester.pumpWidget(MaterialApp(home: NeedsScreen(post: (url, body) {
      calls++;
      return token.future;
    })));
    await tester.tap(find.text('Submit'));
    await tester.pump();
    expect(find.text('Wait for a match...'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    token.complete({'token': 't'});
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(calls, 1);
  });

  testWidgets('old order refresh cannot overwrite a newer match', (tester) async {
    final old = Completer<Map<String, dynamic>>();
    var matches = 0;
    await tester.pumpWidget(MaterialApp(home: NeedsScreen(
      post: (url, body) async => url.endsWith('/tokens') ? {'token': 't'}
        : {'handle': 'h${++matches}', 'offer': {'title': 'Offer $matches'}},
      get: (url) => old.future,
    )));
    await tester.tap(find.text('Submit'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Refresh status'));
    await tester.tap(find.text('Refresh status'));
    await tester.ensureVisible(find.text('Submit'));
    await tester.tap(find.text('Submit'));
    await tester.pumpAndSettle();
    old.complete({'status': 'stale order'});
    await tester.pumpAndSettle();
    expect(find.text('Order status: matched'), findsOneWidget);
    expect(find.text('Order status: stale order'), findsNothing);
  });
}
