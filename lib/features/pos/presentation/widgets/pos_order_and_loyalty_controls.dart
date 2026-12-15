import 'package:material_ui/material_ui.dart';

class PosOrderAndLoyaltyControls extends StatelessWidget {
  const PosOrderAndLoyaltyControls({
    required this.isRestaurant,
    required this.orderType,
    required this.onOrderTypeChanged,
    required this.onTableLabelChanged,
    required this.hasLoyalty,
    required this.loyaltySearchController,
    required this.onLoyaltyLookup,
    required this.onAddLoyaltyCustomer,
    required this.customer,
    required this.customerMatches,
    required this.requiredStamps,
    required this.requiredStampsLabel,
    required this.loyaltyRedeem,
    required this.onToggleLoyaltyRedeem,
    required this.onSelectCustomer,
    required this.pointsEnabled,
    required this.pointsSearchController,
    required this.redeemPointsController,
    required this.pointsCustomer,
    required this.pointsCustomerMatches,
    required this.pointsPerPoint,
    required this.onPointsLookup,
    required this.onAddPointsCustomer,
    required this.onAdjustPoints,
    required this.onRemovePointsCustomer,
    required this.onSelectPointsCustomer,
    required this.onRedeemPointsChanged,
    super.key,
  });

  final bool isRestaurant;
  final String orderType;
  final ValueChanged<String> onOrderTypeChanged;
  final ValueChanged<String> onTableLabelChanged;
  final bool hasLoyalty;
  final TextEditingController loyaltySearchController;
  final VoidCallback onLoyaltyLookup;
  final VoidCallback onAddLoyaltyCustomer;
  final Map<String, dynamic>? customer;
  final List<Map<String, dynamic>> customerMatches;
  final double requiredStamps;
  final String requiredStampsLabel;
  final bool loyaltyRedeem;
  final ValueChanged<bool> onToggleLoyaltyRedeem;
  final ValueChanged<Map<String, dynamic>> onSelectCustomer;
  final bool pointsEnabled;
  final TextEditingController pointsSearchController;
  final TextEditingController redeemPointsController;
  final Map<String, dynamic>? pointsCustomer;
  final List<Map<String, dynamic>> pointsCustomerMatches;
  final double pointsPerPoint;
  final VoidCallback onPointsLookup;
  final VoidCallback onAddPointsCustomer;
  final VoidCallback onAdjustPoints;
  final VoidCallback onRemovePointsCustomer;
  final ValueChanged<Map<String, dynamic>> onSelectPointsCustomer;
  final ValueChanged<String> onRedeemPointsChanged;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (isRestaurant)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: Row(
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'dine_in', label: Text('Dine-In')),
                  ButtonSegment(value: 'take_out', label: Text('Take-Out')),
                  ButtonSegment(value: 'delivery', label: Text('Delivery')),
                ],
                selected: {orderType},
                onSelectionChanged: (value) => onOrderTypeChanged(value.first),
              ),
              if (orderType == 'dine_in') ...[
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    decoration: const InputDecoration(
                      labelText: 'Table',
                      isDense: true,
                    ),
                    onChanged: onTableLabelChanged,
                  ),
                ),
              ],
            ],
          ),
        ),
      if (hasLoyalty) _loyaltySection(),
      if (pointsEnabled) _pointsSection(),
    ],
  );

  Widget _loyaltySection() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: loyaltySearchController,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  hintText: 'Find member · 09XX...',
                  prefixIcon: Icon(Icons.card_membership),
                  isDense: true,
                ),
              ),
            ),
            IconButton(
              onPressed: onLoyaltyLookup,
              icon: const Icon(Icons.search),
            ),
            IconButton(
              onPressed: onAddLoyaltyCustomer,
              icon: const Icon(Icons.person_add_alt_1),
            ),
          ],
        ),
        if (customer != null)
          Column(
            children: [
              Material(
                color: Colors.transparent,
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${customer!['name']} · ${customer!['stamps_balance']} stamps',
                  ),
                  subtitle: Text(
                    '${customer!['stamps_balance']} / $requiredStampsLabel stamps',
                  ),
                  trailing: TextButton(
                    onPressed: () => onToggleLoyaltyRedeem(!loyaltyRedeem),
                    child: Text(
                      loyaltyRedeem ? 'Reward selected' : 'Redeem Reward',
                    ),
                  ),
                ),
              ),
              LinearProgressIndicator(
                value:
                    (_number(customer!['stamps_balance']) /
                            (requiredStamps == 0 ? 1 : requiredStamps))
                        .clamp(0, 1)
                        .toDouble(),
              ),
            ],
          )
        else if (customerMatches.isNotEmpty)
          SizedBox(
            height: 58,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final match in customerMatches)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                      label: Text(
                        '${match['name']} · ${match['stamps_balance']}',
                      ),
                      onPressed: () => onSelectCustomer(match),
                    ),
                  ),
              ],
            ),
          ),
      ],
    ),
  );

  Widget _pointsSection() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
    child: Column(
      children: [
        if (pointsCustomer == null)
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: pointsSearchController,
                  decoration: const InputDecoration(
                    hintText: 'Find points member',
                    prefixIcon: Icon(Icons.stars_outlined),
                    isDense: true,
                  ),
                  onSubmitted: (_) => onPointsLookup(),
                ),
              ),
              IconButton(
                tooltip: 'Search points members',
                onPressed: onPointsLookup,
                icon: const Icon(Icons.search),
              ),
              IconButton(
                tooltip: 'Add points member',
                onPressed: onAddPointsCustomer,
                icon: const Icon(Icons.person_add_alt_1),
              ),
            ],
          )
        else
          Material(
            color: Colors.transparent,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                '${pointsCustomer!['name']} · ${pointsCustomer!['points_balance']} points',
              ),
              subtitle: const Text('Points are earned from eligible sales.'),
              trailing: Wrap(
                spacing: 4,
                children: [
                  TextButton(
                    onPressed: onAdjustPoints,
                    child: const Text('Adjust'),
                  ),
                  IconButton(
                    tooltip: 'Remove points member',
                    onPressed: onRemovePointsCustomer,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          ),
        if (pointsCustomerMatches.isNotEmpty)
          SizedBox(
            height: 54,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final match in pointsCustomerMatches)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                      label: Text(
                        '${match['name']} · ${match['points_balance']} pts',
                      ),
                      onPressed: () => onSelectPointsCustomer(match),
                    ),
                  ),
              ],
            ),
          ),
        if (pointsCustomer != null)
          TextField(
            controller: redeemPointsController,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'Redeem points',
              helperText:
                  'Available: ${pointsCustomer!['points_balance']} · $pointsPerPoint ₱ per point',
              isDense: true,
            ),
            onChanged: onRedeemPointsChanged,
          ),
      ],
    ),
  );

  static double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;
}
