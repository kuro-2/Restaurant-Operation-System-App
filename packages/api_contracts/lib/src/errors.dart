import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

/// A user-presentable error. RPCs raise human-readable messages on purpose.
class QsrApiException implements Exception {
  const QsrApiException(this.message, {this.code});
  final String message;
  final String? code;

  bool get isPriceChanged => message.startsWith('PRICE_CHANGED');
  bool get isDeclined => message.startsWith('PAYMENT_DECLINED');
  bool get isForbidden => message.startsWith('FORBIDDEN') || code == '42501';

  /// Message without the machine prefix ("PAYMENT_DECLINED: ..." → "...").
  String get friendly => message.replaceFirst(RegExp(r'^[A-Z_]+:\s*'), '');

  @override
  String toString() => friendly;

  static QsrApiException from(Object error) {
    if (error is QsrApiException) return error;
    if (error is PostgrestException) {
      final msg = error.message;
      if (error.code == '42501' && !msg.startsWith('FORBIDDEN')) {
        return QsrApiException("You don't have access to do that.", code: error.code);
      }
      if (error.code == 'PGRST202') return QsrApiException('This feature needs a newer backend. Please update the app.', code: error.code);
      return QsrApiException(msg, code: error.code);
    }
    if (error is AuthException) {
      final m = error.message.toLowerCase();
      if (m.contains('invalid login')) return const QsrApiException('That email and password do not match.');
      if (m.contains('email not confirmed')) return const QsrApiException('Confirm your email first. We sent you a 6-digit code.', code: 'email_not_confirmed');
      if (m.contains('already registered')) return const QsrApiException('That email already has an account. Try signing in.');
      if (m.contains('rate limit')) return const QsrApiException('Too many attempts. Wait a minute and try again.');
      return QsrApiException(error.message, code: error.statusCode);
    }
    if (error is TimeoutException || error.runtimeType.toString() == 'SocketException') {
      return const QsrApiException("You're offline. Check your connection and try again.", code: 'offline');
    }
    final s = error.toString();
    if (s.contains('Failed host lookup') || s.contains('XMLHttpRequest') || s.contains('ClientException')) {
      return const QsrApiException("You're offline. Check your connection and try again.", code: 'offline');
    }
    return QsrApiException(s);
  }
}

/// Wraps an RPC call and normalizes errors.
Future<T> guard<T>(Future<T> Function() call) async {
  try {
    return await call().timeout(const Duration(seconds: 25));
  } catch (e) {
    throw QsrApiException.from(e);
  }
}
