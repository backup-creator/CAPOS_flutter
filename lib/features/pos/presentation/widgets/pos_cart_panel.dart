import 'package:material_ui/material_ui.dart';

import '../../../../theme/app_theme.dart';

class PosCartPanel extends StatelessWidget {
  const PosCartPanel({
    required this.itemCount,
    required this.parkedOrderCount,
    required this.cartIsEmpty,
    required this.cartLineTiles,
    required this.seniorPwdControl,
    required this.cartDiscountControl,
    required this.totalRows,
    required this.totalLabel,
    required this.checkoutLabel,
    required this.onShowParkedOrders,
    required this.onClearCart,
    required this.onCheckout,
    super.key,
  });

  final int itemCount;
  final int parkedOrderCount;
  final bool cartIsEmpty;
  final List<Widget> cartLineTiles;
  final Widget? seniorPwdControl;
  final Widget cartDiscountControl;
  final List<Widget> totalRows;
  final String totalLabel;
  final String checkoutLabel;
  final VoidCallback onShowParkedOrders;
  final VoidCallback onClearCart;
  final VoidCallback? onCheckout;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(color: AppColors.surface),
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 16, 12),
          child: Row(
            children: [
              const Icon(Icons.shopping_bag_outlined, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Current sale',
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$itemCount ${itemCount == 1 ? 'item' : 'items'}',
                maxLines: 1,
                style: const TextStyle(color: AppColors.inkSecondary),
              ),
              IconButton(
                tooltip: 'Parked Orders ($parkedOrderCount)',
                onPressed: onShowParkedOrders,
                icon: Badge.count(
                  count: parkedOrderCount,
                  isLabelVisible: parkedOrderCount > 0,
                  child: const Icon(Icons.pending_actions_outlined),
                ),
              ),
              if (!cartIsEmpty)
                IconButton(
                  tooltip: 'Clear cart',
                  onPressed: onClearCart,
                  icon: const Icon(Icons.delete_sweep_outlined),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: cartIsEmpty
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.shopping_cart_outlined,
                        size: 36,
                        color: AppColors.inkMuted,
                      ),
                      SizedBox(height: 8),
                      Text(
                        'Add products to start a sale',
                        style: TextStyle(color: AppColors.inkSecondary),
                      ),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  children: cartLineTiles,
                ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          decoration: const BoxDecoration(
            color: AppColors.canvas,
            border: Border(top: BorderSide(color: AppColors.border)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?seniorPwdControl,
              cartDiscountControl,
              ...totalRows,
              const Divider(height: 18),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Total',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text(totalLabel, style: AppTextStyles.total),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton.icon(
                  onPressed: onCheckout,
                  icon: const Icon(Icons.payment),
                  label: Text(checkoutLabel),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class PosCartFooter extends StatelessWidget {
  const PosCartFooter({
    required this.itemCount,
    required this.parkedOrderCount,
    required this.totalLabel,
    required this.onPark,
    required this.onShowParkedOrders,
    required this.onViewCart,
    super.key,
  });

  final int itemCount;
  final int parkedOrderCount;
  final String totalLabel;
  final VoidCallback? onPark;
  final VoidCallback onShowParkedOrders;
  final VoidCallback? onViewCart;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      color: AppColors.surface,
      border: Border(top: BorderSide(color: AppColors.border)),
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$itemCount ${itemCount == 1 ? 'item' : 'items'} in cart',
                  style: const TextStyle(color: AppColors.inkSecondary),
                ),
                Text(totalLabel, style: AppTextStyles.total),
              ],
            ),
          ),
          const SizedBox(width: 4),
          if (itemCount > 0)
            IconButton(
              tooltip: 'Park current order',
              onPressed: onPark,
              icon: const Icon(Icons.pause_circle_outline),
            ),
          IconButton(
            tooltip: 'Parked Orders ($parkedOrderCount)',
            onPressed: onShowParkedOrders,
            icon: Badge.count(
              count: parkedOrderCount,
              isLabelVisible: parkedOrderCount > 0,
              child: const Icon(Icons.pending_actions_outlined),
            ),
          ),
          if (itemCount > 0)
            SizedBox(
              height: 52,
              child: FilledButton.icon(
                onPressed: onViewCart,
                icon: const Icon(Icons.shopping_cart_checkout),
                label: const Text('View cart'),
              ),
            ),
        ],
      ),
    ),
  );
}
