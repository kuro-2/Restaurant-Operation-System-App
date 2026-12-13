/// Payment port: the apps never talk to a PSP directly.
///
/// Flow (master plan "immediate capture"): the client tokenizes a method through the port, the
/// server-side checkout saga captures immediately and records a `payment_intents` row. Until a PSP
/// is contracted, [MockPaymentAdapter] stands in and the POS tender is OTHER.
library;

export 'src/mock_adapter.dart';
export 'src/port.dart';
