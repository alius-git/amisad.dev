// LICENSEURI https://yuruna.link/license
// Copyright (c) 2019-2026 by Alisson Sol et al.
// GUID: 42cfd1eb-922d-4ddc-86d9-1c735b91bd65
import 'package:amisad_buyer/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('The buyer app shows a warning at startup', (tester) async {
    await tester.pumpWidget(const AmisAdBuyerApp());

    expect(find.text('AmisAd - my needs and wants'), findsOneWidget);
    expect(
      find.text(
        'This app sends your request and budget to AmisAd. Use test data only.',
      ),
      findsOneWidget,
    );
    expect(find.text('What do you need?'), findsOneWidget);
    expect(find.text('Buyer budget'), findsOneWidget);
    expect(find.text('Submit'), findsOneWidget);
    expect(find.text('Refresh status'), findsNothing);
  });
}
