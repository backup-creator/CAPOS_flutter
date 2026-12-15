import 'package:material_ui/material_ui.dart';

import '../../../../theme/app_theme.dart';

class PosShiftHeaderBar extends StatelessWidget implements PreferredSizeWidget {
  const PosShiftHeaderBar({
    required this.storeName,
    required this.storeLogo,
    required this.showStatusInHeader,
    required this.isPhoneLayout,
    required this.locked,
    required this.selectedIndex,
    required this.canUseCameraScanner,
    required this.hasMultipleRemoteStores,
    required this.standalone,
    required this.online,
    required this.pendingCount,
    required this.hasBusinessDay,
    required this.hasShift,
    required this.cashierName,
    required this.daySales,
    required this.onSwitchStore,
    required this.onScanBarcode,
    required this.onShiftActions,
    required this.onSync,
    required this.onLock,
    super.key,
  });

  final String storeName;
  final Widget? storeLogo;
  final bool showStatusInHeader;
  final bool isPhoneLayout;
  final bool locked;
  final int selectedIndex;
  final bool canUseCameraScanner;
  final bool hasMultipleRemoteStores;
  final bool standalone;
  final bool online;
  final int pendingCount;
  final bool hasBusinessDay;
  final bool hasShift;
  final String cashierName;
  final double daySales;
  final VoidCallback onSwitchStore;
  final VoidCallback onScanBarcode;
  final VoidCallback onShiftActions;
  final VoidCallback onSync;
  final VoidCallback onLock;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) => AppBar(
    automaticallyImplyLeading: !locked,
    title: Row(
      children: [
        if (storeLogo != null) ...[
          ClipRRect(borderRadius: BorderRadius.circular(6), child: storeLogo),
          const SizedBox(width: 8),
        ],
        Flexible(child: Text(storeName, overflow: TextOverflow.ellipsis)),
        if (showStatusInHeader && !locked) ...[
          const SizedBox(width: 12),
          Expanded(
            child: PosShiftStatusBar(
              standalone: standalone,
              online: online,
              pendingCount: pendingCount,
              hasBusinessDay: hasBusinessDay,
              hasShift: hasShift,
              cashierName: cashierName,
              daySales: daySales,
              compact: true,
            ),
          ),
        ],
      ],
    ),
    actions: locked
        ? const []
        : [
            if (hasMultipleRemoteStores && !isPhoneLayout)
              IconButton(
                tooltip: hasShift
                    ? 'Close the active shift before switching stores'
                    : 'Switch store',
                onPressed: onSwitchStore,
                icon: const Icon(Icons.storefront_outlined),
              ),
            if (selectedIndex == 0 && canUseCameraScanner)
              IconButton(
                tooltip: 'Scan barcode',
                onPressed: onScanBarcode,
                icon: const Icon(Icons.qr_code_scanner),
              ),
            IconButton(
              tooltip: 'Shift / Day actions',
              onPressed: onShiftActions,
              icon: const Icon(Icons.point_of_sale),
            ),
            if (online && !standalone && pendingCount > 0 && !isPhoneLayout)
              IconButton(
                tooltip: 'Sync pending sales ($pendingCount)',
                onPressed: onSync,
                icon: Badge(
                  label: Text('$pendingCount'),
                  child: const Icon(Icons.sync),
                ),
              ),
            IconButton(
              tooltip: 'Lock screen',
              onPressed: onLock,
              icon: const Icon(Icons.lock_outline),
            ),
            if (isPhoneLayout &&
                ((hasMultipleRemoteStores && !standalone) ||
                    (online && !standalone && pendingCount > 0)))
              PopupMenuButton<String>(
                tooltip: 'More register actions',
                onSelected: (action) {
                  if (action == 'switch') onSwitchStore();
                  if (action == 'sync') onSync();
                },
                itemBuilder: (context) => [
                  if (hasMultipleRemoteStores && !standalone)
                    const PopupMenuItem(
                      value: 'switch',
                      child: Text('Switch store'),
                    ),
                  if (online && !standalone && pendingCount > 0)
                    PopupMenuItem(
                      value: 'sync',
                      child: Text('Sync pending sales ($pendingCount)'),
                    ),
                ],
                child: Icon(
                  Icons.more_vert,
                  semanticLabel: pendingCount > 0
                      ? 'More actions, $pendingCount pending'
                      : 'More actions',
                ),
              ),
          ],
  );
}

class PosShiftStatusBar extends StatelessWidget {
  const PosShiftStatusBar({
    required this.standalone,
    required this.online,
    required this.pendingCount,
    required this.hasBusinessDay,
    required this.hasShift,
    required this.cashierName,
    required this.daySales,
    this.compact = false,
    super.key,
  });

  final bool standalone;
  final bool online;
  final int pendingCount;
  final bool hasBusinessDay;
  final bool hasShift;
  final String cashierName;
  final double daySales;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final semantic =
        Theme.of(context).extension<PosSemanticColors>() ??
        PosSemanticColors.locked;
    final statusItems = <Widget>[
      _pill(
        context,
        label: standalone
            ? 'Standalone'
            : online
            ? 'Online'
            : 'Offline',
        icon: standalone
            ? Icons.phonelink
            : online
            ? Icons.cloud_done_outlined
            : Icons.cloud_off_outlined,
        foreground: standalone
            ? Theme.of(context).colorScheme.primary
            : online
            ? semantic.positive
            : semantic.warning,
        background: standalone
            ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.10)
            : online
            ? AppColors.successSoft
            : AppColors.warningSoft,
      ),
      if (hasBusinessDay)
        _pill(
          context,
          label: hasShift ? 'Shift open' : 'Business day open',
          icon: hasShift ? Icons.point_of_sale : Icons.event_available_outlined,
          foreground: AppColors.inkSecondary,
          background: AppColors.surfaceSubtle,
        ),
      if (cashierName.isNotEmpty)
        _pill(
          context,
          label: cashierName,
          icon: Icons.person_outline,
          foreground: AppColors.inkSecondary,
          background: AppColors.surfaceSubtle,
        ),
      if (pendingCount > 0)
        _pill(
          context,
          label: standalone
              ? '$pendingCount on device'
              : '$pendingCount pending',
          icon: Icons.cloud_upload_outlined,
          foreground: semantic.warning,
          background: AppColors.warningSoft,
        ),
      _pill(
        context,
        label: 'Today ₱${daySales.toStringAsFixed(2)}',
        icon: Icons.payments_outlined,
        foreground: Theme.of(context).colorScheme.primary,
        background: Theme.of(context).colorScheme.primary
            .withValues(alpha: 0.10),
      ),
    ];

    if (compact) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var index = 0; index < statusItems.length; index++) ...[
              if (index > 0) const SizedBox(width: 6),
              statusItems[index],
            ],
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: statusItems,
      ),
    );
  }

  Widget _pill(
    BuildContext context, {
    required String label,
    required IconData icon,
    required Color foreground,
    required Color background,
  }) => Container(
    padding: EdgeInsets.symmetric(
      horizontal: compact ? 7 : 9,
      vertical: compact ? 4 : 5,
    ),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: compact ? 12 : 14, color: foreground),
        SizedBox(width: compact ? 4 : 5),
        Text(
          label,
          style: TextStyle(
            color: foreground,
            fontSize: compact ? 11 : 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}
