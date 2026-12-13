/// Toast modifier engine: pricing strategies (BASE, SEQUENCE, SIZE, SIZE_SEQUENCE),
/// premodifiers (NO / LIGHT / EXTRA / ON THE SIDE), nested groups (max depth 5) with a
/// visitedGroupRefIds cycle guard, and min/max validation. All money is integer cents.
library;

export 'src/engine.dart';
export 'src/models.dart';
