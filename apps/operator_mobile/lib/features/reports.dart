import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../pcd.dart';
import '../state.dart';
import '../widgets.dart';

enum ReportRange { today, week, month, custom }

/// Sales & settlement report (manager+): totals for a store-local date range, breakdowns,
/// and the franchise settlement history with a button to close out a period.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  ReportRange _range = ReportRange.week;
  late DateTimeRange _dates = _rangeFor(ReportRange.week);
  Future<Json>? _future;

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  static DateTimeRange _rangeFor(ReportRange r) {
    final t = _today();
    return switch (r) {
      ReportRange.today => DateTimeRange(start: t, end: t),
      ReportRange.week => DateTimeRange(start: t.subtract(const Duration(days: 6)), end: t),
      ReportRange.month => DateTimeRange(start: DateTime(t.year, t.month), end: t),
      ReportRange.custom => DateTimeRange(start: t.subtract(const Duration(days: 13)), end: t),
    };
  }

  void _load() {
    final ctx = ref.read(storeContextProvider)!;
    setState(() => _future = ref.read(opApiProvider).salesReport(ctx.storeId, _dates.start, _dates.end));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _pickRange(ReportRange r) async {
    if (r != ReportRange.custom) {
      _range = r;
      _dates = _rangeFor(r);
      _load();
      return;
    }
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2025),
      lastDate: _today(),
      initialDateRange: _dates,
      helpText: 'Pick up to 3 months',
    );
    if (picked == null || !mounted) return;
    if (picked.end.difference(picked.start).inDays > 92) {
      snack(context, 'Pick up to 3 months at a time.');
      return;
    }
    _range = ReportRange.custom;
    _dates = picked;
    _load();
  }

  Future<void> _closePeriod() async {
    final ctx = ref.read(storeContextProvider)!;
    final code = 'P-${_fmt(_dates.start)}_${_fmt(_dates.end)}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Close out this period?'),
        content: Text('This records a settlement for ${_label(_dates)} ($code): royalty 5%, ad fund 3%, '
            'card fees, refunds. Running it again for the same dates updates the same record.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Close out')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final end = _dates.end.add(const Duration(days: 1));
    await act(context, () => ref.read(opApiProvider).settlement(ctx.storeId, code, _dates.start, end), done: 'Settlement recorded');
    if (mounted) _load();
  }

  static String _fmt(DateTime d) => '${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}';
  static String _label(DateTimeRange r) =>
      r.start == r.end ? dateShort(r.start) : '${dateShort(r.start)} – ${dateShort(r.end)}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const PcdTitle('Sales & settlement'),
        actions: [IconButton(tooltip: 'Refresh', onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: FutureBuilder<Json>(
        future: _future,
        builder: (context, snap) {
          final header = Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SegmentedButton<ReportRange>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: ReportRange.today, label: Text('Today')),
                    ButtonSegment(value: ReportRange.week, label: Text('7 days')),
                    ButtonSegment(value: ReportRange.month, label: Text('This month')),
                    ButtonSegment(value: ReportRange.custom, label: Text('Pick dates'), icon: Icon(Icons.date_range)),
                  ],
                  selected: {_range},
                  onSelectionChanged: (s) => _pickRange(s.first),
                ),
              ),
              const SizedBox(height: 8),
              // Tapping the selected "Pick dates" segment again does nothing, so offer a way back in.
              if (_range == ReportRange.custom)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(onPressed: () => _pickRange(ReportRange.custom), icon: const Icon(Icons.edit_calendar_outlined), label: const Text('Change dates')),
                ),
              Text(_label(_dates), style: Theme.of(context).textTheme.titleMedium),
            ]),
          );
          if (snap.hasError) {
            return ListView(children: [header, ErrorView(error: snap.error!, onRetry: _load)]);
          }
          if (!snap.hasData || snap.connectionState == ConnectionState.waiting) {
            return ListView(children: [header, const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))]);
          }
          return RefreshIndicator(
            onRefresh: () async => _load(),
            child: _ReportBody(report: snap.data!, header: header, onClose: _closePeriod),
          );
        },
      ),
    );
  }
}

String dateShort(DateTime d) {
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${m[d.month - 1]} ${d.day}';
}

class _ReportBody extends StatelessWidget {
  const _ReportBody({required this.report, required this.header, required this.onClose});
  final Json report;
  final Widget header;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final totals = asJson(report['totals']);
    final refunds = asJson(report['refunds']);
    final days = asJsonList(report['by_day']);
    final modes = asJsonList(report['by_mode']);
    final pays = asJsonList(report['by_payment']);
    final items = asJsonList(report['top_items']);
    final settlements = asJsonList(report['settlements']);
    final net = asInt(totals['total_cents']) - asInt(refunds['cents']);
    final maxDay = days.fold<int>(1, (a, d) => asInt(d['total_cents']) > a ? asInt(d['total_cents']) : a);

    Widget section(String title, List<Widget> children) => Card(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Semantics(header: true, child: Text(title, style: tt.titleMedium)),
              const SizedBox(height: 8),
              ...children,
            ]),
          ),
        );
    Widget row(String label, String value, {bool bold = false, Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(label, style: bold ? tt.titleSmall : tt.bodyMedium)),
            Text(value, style: (bold ? tt.titleSmall : tt.bodyMedium)?.copyWith(color: color, fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        );
    String modeLabel(String m) => switch (m) {
          'PICKUP' => 'Pickup',
          'CURBSIDE' => 'Curbside',
          'DRIVE_THRU' => 'Drive-thru',
          'DINE_IN' => 'Dine-in',
          _ => m,
        };

    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth >= 900 ? 4 : 2;
      return ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        header,
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: GridView.count(
            crossAxisCount: cols,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: cols == 4 ? 2.2 : 1.7,
            children: [
              StatTile(label: 'Net sales', value: formatCents(net), icon: Icons.payments_outlined),
              StatTile(label: 'Orders', value: '${asInt(totals['orders'])}', icon: Icons.receipt_long_outlined),
              StatTile(label: 'Avg ticket', value: formatCents(asInt(totals['avg_ticket_cents'])), icon: Icons.trending_up),
              StatTile(
                label: 'Refunded',
                value: formatCents(asInt(refunds['cents'])),
                icon: Icons.undo,
                tone: asInt(refunds['cents']) > 0 ? t.chili : null,
              ),
            ],
          ),
        ),
        section('Money', [
          row('Food & drink', formatCents(asInt(totals['subtotal_cents']))),
          row('Discounts', _neg(asInt(totals['discount_cents']))),
          row('Tax collected', formatCents(asInt(totals['tax_cents']))),
          row('Tips (for the crew)', formatCents(asInt(totals['tip_cents']))),
          const Divider(),
          row('Collected', formatCents(asInt(totals['total_cents'])), bold: true),
          row('Refunds (${asInt(refunds['count'])})', _neg(asInt(refunds['cents'])), color: t.chili),
          row('Net', formatCents(net), bold: true),
          if (asInt(totals['gift_card_cents']) > 0) row('Paid with gift cards', formatCents(asInt(totals['gift_card_cents']))),
          if (asInt(totals['cancelled']) > 0) row('Cancelled orders', '${asInt(totals['cancelled'])}'),
          if (asInt(refunds['make_good_count']) > 0) row('Make-good points credits', '${asInt(refunds['make_good_count'])}'),
        ]),
        if (days.length > 1)
          section('By day', [
            for (final d in days)
              Semantics(
                label: '${dateShort(DateTime.parse(d['day'] as String))}: ${formatCents(asInt(d['total_cents']))}, ${asInt(d['orders'])} orders',
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    SizedBox(width: 56, child: Text(dateShort(DateTime.parse(d['day'] as String)), style: tt.bodySmall)),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: asInt(d['total_cents']) / maxDay,
                          minHeight: 14,
                          color: t.magenta,
                          backgroundColor: t.blush,
                        ),
                      ),
                    ),
                    SizedBox(width: 80, child: Text(formatCents(asInt(d['total_cents'])), textAlign: TextAlign.end, style: tt.bodySmall)),
                  ]),
                ),
              ),
          ]),
        if (modes.isNotEmpty)
          section('By order type', [
            for (final m in modes) row('${modeLabel(m['mode'] as String)} · ${asInt(m['orders'])}', formatCents(asInt(m['total_cents']))),
          ]),
        if (pays.isNotEmpty)
          section('By payment', [
            for (final p in pays) row('${p['method']} · ${asInt(p['count'])}', formatCents(asInt(p['cents']))),
          ]),
        if (items.isNotEmpty)
          section('Best sellers', [
            for (final i in items) row('${i['name']} × ${asInt(i['qty'])}', formatCents(asInt(i['cents']))),
          ]),
        section('Settlements', [
          Text('Closing a period records what this store owes the brand for those dates.', style: tt.bodySmall?.copyWith(color: t.muted)),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(onPressed: onClose, icon: const Icon(Icons.lock_clock), label: const Text('Close out these dates')),
          const SizedBox(height: 8),
          if (settlements.isEmpty) Text('No settlements yet.', style: tt.bodyMedium?.copyWith(color: t.muted)),
          for (final s in settlements)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(
                '${dateShort(asDate(s['period_starts_at'])!)} – ${dateShort(asDate(s['period_ends_at'])!.subtract(const Duration(minutes: 1)))}',
              ),
              subtitle: Text('Royalty + ad fund ${formatCents(asInt(s['royalty_due_cents']) + asInt(s['naf_due_cents']))}'),
              trailing: QsrBadge(s['erp_sync_status'] == 'RECONCILED' ? 'Reconciled' : '${s['erp_sync_status']}', tone: QsrTone.success),
              childrenPadding: const EdgeInsets.only(bottom: 8),
              children: [
                row('Gross digital sales', formatCents(asInt(s['gross_digital_sales_cents']))),
                row('Refunds & voids', _neg(asInt(s['refunds_and_voids_cents']))),
                row('Royalty base', formatCents(asInt(s['net_royalty_base_cents']))),
                row('Royalty (5%)', formatCents(asInt(s['royalty_due_cents']))),
                row('Ad fund (3%)', formatCents(asInt(s['naf_due_cents']))),
                row('Card fees', formatCents(asInt(s['psp_fees_cents']))),
                row('Reference', '${s['period_code']}'),
              ],
            ),
        ]),
      ]);
    });
  }
}

String _neg(int cents) => cents == 0 ? formatCents(0) : '−${formatCents(cents)}';
