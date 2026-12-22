// Wallet: no pretend payments in a real build; the member card shows the real account.
import 'package:customer_mobile/pcd/live.dart';
import 'package:customer_mobile/pcd/screens/wallet.dart';
import 'package:flutter_test/flutter_test.dart';

import 'reserve_fake_backend_test.dart';

void main() {
  testWidgets('a real build has no fake Scan & Pay, sample cards or Apple Wallet claim', (t) async {
    await pumpPcd(t, const WalletScreen(), live: const Live(
      userId: 'u1',
      profile: {
        'first_name': 'Rachel',
        'last_name': 'Moss',
        'member_since': '2025-03-04T00:00:00Z',
        'gift_cards': [
          {'last4': '7781', 'balance_cents': 4250, 'status': 'ACTIVE'},
        ],
      },
    ));
    await settle(t);
    expect(demoPay, isFalse);
    expect(find.text('SCAN RECEIPT TO PAY'), findsNothing);
    expect(find.textContaining('4821'), findsNothing);
    expect(find.textContaining('Apple Wallet'), findsNothing);
    expect(find.textContaining('Paid'), findsNothing);
    expect(find.textContaining('server has been notified'), findsNothing);
    expect(find.textContaining('\$250'), findsNothing);
    expect(find.textContaining('MEMBER SINCE 2025'), findsOneWidget);
    expect(find.textContaining('MEMBER SINCE 2026'), findsNothing);
    expect(find.textContaining('show your member card to your server'), findsOneWidget);
    expect(find.text('PCD Gift Card ···· 7781'), findsOneWidget);
    expect(find.text('\$42.50'), findsOneWidget);
    await done(t);
  });
}
