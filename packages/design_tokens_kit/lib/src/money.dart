/// Integer cents → "$12.34". Money never touches floating point outside formatting.
String formatCents(int cents, {String symbol = r'$'}) {
  final neg = cents < 0;
  final abs = cents.abs();
  final dollars = abs ~/ 100;
  final rem = (abs % 100).toString().padLeft(2, '0');
  final grouped = dollars.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  return '${neg ? '-' : ''}$symbol$grouped.$rem';
}

/// "$12.34" or "12.34" → 1234. Returns null when the text is not a price.
int? parseCents(String text) {
  final m = RegExp(r'^\$?\s*(\d{1,6})(?:\.(\d{1,2}))?$').firstMatch(text.trim());
  if (m == null) return null;
  final cents = (m.group(2) ?? '0').padRight(2, '0');
  return int.parse(m.group(1)!) * 100 + int.parse(cents);
}
