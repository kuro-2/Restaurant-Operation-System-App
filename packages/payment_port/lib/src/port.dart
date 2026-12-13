enum PaymentMethodKind { card, applePay, googlePay, giftCard }

class PaymentMethod {
  const PaymentMethod({required this.id, required this.kind, required this.label, this.last4, this.brand});

  final String id;
  final PaymentMethodKind kind;
  final String label;
  final String? last4;
  final String? brand;

  @override
  bool operator ==(Object other) => other is PaymentMethod && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

/// Result of tokenizing a method on the device. Only the token travels to the server.
class PaymentToken {
  const PaymentToken({required this.token, required this.method, this.simulateDecline = false});
  final String token;
  final PaymentMethod method;
  final bool simulateDecline;

  /// Payload fragment for `place_order` (`payment` key).
  Map<String, dynamic> toCheckoutJson() => {
        'token': token,
        'method_label': method.label,
        'tender': 'OTHER',
        if (simulateDecline) 'simulate_decline': true,
      };
}

class PaymentException implements Exception {
  const PaymentException(this.message, {this.code = 'DECLINED'});
  final String message;
  final String code;
  @override
  String toString() => message;
}

abstract interface class PaymentGatewayPort {
  /// Human-readable provider name for receipts / settings.
  String get providerName;

  /// Whether this build can actually move money.
  bool get isLive;

  /// Saved / available methods for the current customer.
  Future<List<PaymentMethod>> availableMethods();

  /// Tokenize a method for one checkout. Throws [PaymentException] on a client-side decline.
  Future<PaymentToken> tokenize(PaymentMethod method, {required int amountCents});

  /// Validates a raw card number + expiry (for "Add card"). Returns an error message or null.
  String? validateCard(String number, String expiryMmYy, String cvc);
}
