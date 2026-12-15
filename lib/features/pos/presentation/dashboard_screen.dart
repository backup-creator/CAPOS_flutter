import 'package:material_ui/material_ui.dart';

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({
    required this.tenant,
    required this.entitlements,
    required this.subscription,
    required this.storeSettings,
    this.activeStoreUuid,
    required this.businessDay,
    required this.currentShift,
    required this.lowStockCount,
    required this.pendingOfflineSales,
    required this.standalone,
    required this.online,
    required this.lastCloudRefresh,
    this.onOpenAdminPortal,
    this.onOpenShiftActions,
    super.key,
  });

  final Map<String, dynamic> tenant;
  final Map<String, dynamic> entitlements;
  final Map<String, dynamic> subscription;
  final Map<String, dynamic> storeSettings;
  final String? activeStoreUuid;
  final Map<String, dynamic>? businessDay;
  final Map<String, dynamic>? currentShift;
  final int lowStockCount;
  final int pendingOfflineSales;
  final bool standalone;
  final bool online;
  final String? lastCloudRefresh;
  final VoidCallback? onOpenAdminPortal;
  final VoidCallback? onOpenShiftActions;

  static double netSales(Map<String, dynamic>? day) {
    final totals = _map(day?['live_totals']);
    return _number(totals['net_sales'] ?? day?['net_sales']);
  }

  static double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  static Map<String, dynamic> _map(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  static String _money(double value) => value.toStringAsFixed(2);

  static String _dateLabel(String? value) {
    final date = value == null ? null : DateTime.tryParse(value);
    if (date == null) return 'No Cloud refresh recorded';
    final local = date.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')} '
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final plan = _map(entitlements['plan']);
    final storeName =
        '${storeSettings['store_name'] ?? tenant['name'] ?? 'CA POS'}';
    final storeUuid = '${activeStoreUuid ?? storeSettings['store_uuid'] ?? ''}';
    final shiftName = currentShift == null
        ? 'No active shift'
        : 'Shift open${_cashier(currentShift!).isEmpty ? '' : ' · ${_cashier(currentShift!)}'}';
    final planName = standalone
        ? 'Standalone Offline Edition'
        : '${plan['name'] ?? plan['code'] ?? 'Cloud plan'}';
    final billingStatus = standalone
        ? 'Standalone license'
        : '${subscription['status'] ?? 'Status unavailable'}'.toUpperCase();
    final salesLabel = standalone
        ? 'Today’s local net sales'
        : 'Today’s synced net sales';
    final day = businessDay ?? const <String, dynamic>{};
    final liveTotals = _map(day['live_totals']);
    final grossSales = _number(liveTotals['gross_sales'] ?? day['gross_sales']);
    final transactionCount =
        liveTotals['transactions_count'] ?? day['transactions_count'] ?? 0;
    final connection = standalone
        ? 'Standalone · Offline'
        : online
        ? 'Cloud connected'
        : 'Cloud offline';

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPadding = width < 420 ? 12.0 : 20.0;
        final contentWidth = (width - horizontalPadding * 2)
            .clamp(0.0, 1120.0)
            .toDouble();
        final columns = contentWidth >= 980
            ? 4
            : contentWidth >= 520
            ? 2
            : 1;
        const gap = 12.0;
        final cardWidth = (contentWidth - gap * (columns - 1)) / columns;
        return SingleChildScrollView(
          padding: EdgeInsets.all(horizontalPadding),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    runSpacing: 12,
                    spacing: 12,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Dashboard',
                            style: Theme.of(context).textTheme.headlineSmall
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            storeName,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          if (storeUuid.isNotEmpty)
                            Text(
                              'Branch $storeUuid',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                      if (onOpenAdminPortal != null)
                        OutlinedButton.icon(
                          onPressed: onOpenAdminPortal,
                          icon: const Icon(Icons.open_in_browser),
                          label: const Text('Web Admin Portal'),
                        ),
                      if (onOpenShiftActions != null)
                        OutlinedButton.icon(
                          onPressed: onOpenShiftActions,
                          icon: const Icon(Icons.point_of_sale_outlined),
                          label: const Text('Shift & cash actions'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      _card(
                        context: context,
                        width: cardWidth,
                        icon: Icons.workspace_premium_outlined,
                        title: standalone ? 'Edition' : 'Cloud plan',
                        value: planName,
                        detail: billingStatus,
                      ),
                      _card(
                        context: context,
                        width: cardWidth,
                        icon: Icons.point_of_sale_outlined,
                        title: 'Current shift',
                        value: shiftName,
                        detail:
                            '${day['business_date'] ?? 'Business day not started'}',
                      ),
                      _card(
                        context: context,
                        width: cardWidth,
                        icon: Icons.payments_outlined,
                        title: salesLabel,
                        value: '₱${_money(netSales(day))}',
                        detail:
                            'Gross ₱${_money(grossSales)} · $transactionCount transactions',
                      ),
                      _card(
                        context: context,
                        width: cardWidth,
                        icon: Icons.inventory_2_outlined,
                        title: 'Low-stock items',
                        value: '$lowStockCount',
                        detail: 'At or below reorder level',
                      ),
                      _card(
                        context: context,
                        width: cardWidth,
                        icon: Icons.cloud_upload_outlined,
                        title: 'Pending Offline Sales',
                        value: '$pendingOfflineSales',
                        detail: standalone
                            ? 'Saved on this device'
                            : 'Not included in synced Cloud totals',
                      ),
                      _card(
                        context: context,
                        width: cardWidth,
                        icon: standalone
                            ? Icons.phonelink
                            : online
                            ? Icons.cloud_done_outlined
                            : Icons.cloud_off_outlined,
                        title: 'Connectivity',
                        value: connection,
                        detail: standalone
                            ? 'No Cloud sync for this edition'
                            : 'Last Cloud refresh: ${_dateLabel(lastCloudRefresh)}',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static String _cashier(Map<String, dynamic> shift) =>
      '${shift['cashier_name'] ?? ''}'.trim();

  Widget _card({
    required BuildContext context,
    required double width,
    required IconData icon,
    required String title,
    required String value,
    required String detail,
  }) => SizedBox(
    width: width,
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(detail, softWrap: true),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
