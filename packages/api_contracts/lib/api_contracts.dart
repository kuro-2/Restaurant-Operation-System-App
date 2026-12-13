/// Typed client for the QSR Supabase backend.
///
/// The backend "BFF" is a set of security-definer Postgres functions exposed through
/// PostgREST (`/rest/v1/rpc/*`). Both apps go through [CustomerApi] / [OperatorApi];
/// widgets never call Supabase directly.
library;

export 'package:supabase_flutter/supabase_flutter.dart' show AuthChangeEvent, AuthState, RealtimeChannel, Session, User, Supabase;

export 'src/config.dart';
export 'src/customer_api.dart';
export 'src/errors.dart';
export 'src/models.dart';
export 'src/operator_api.dart';
