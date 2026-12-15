import 'package:material_ui/material_ui.dart';

import '../../../../core/models/mobile_permissions.dart';

enum PosNavigationAction {
  register,
  receipts,
  parkedOrders,
  shiftActions,
  pettyCash,
  businessDay,
  dashboard,
  catalog,
  inventory,
  staff,
  localSummary,
  posControls,
  storeSettings,
  printerDevice,
  backup,
  webAdmin,
  managerTools,
  signOut,
}

class PosNavigationSidebar extends StatefulWidget {
  const PosNavigationSidebar({
    required this.role,
    required this.isStandalone,
    required this.isOnline,
    required this.permissions,
    required this.storeName,
    required this.selectedIndex,
    required this.pendingCount,
    required this.onDestinationSelected,
    required this.onAction,
    this.isPhoneDrawer = false,
    this.initiallyExpanded = true,
    super.key,
  });

  final String role;
  final bool isStandalone;
  final bool isOnline;
  final MobileBackofficePermissions permissions;
  final String storeName;
  final int selectedIndex;
  final int pendingCount;
  final ValueChanged<int> onDestinationSelected;
  final ValueChanged<PosNavigationAction> onAction;
  final bool isPhoneDrawer;
  final bool initiallyExpanded;

  @override
  State<PosNavigationSidebar> createState() => _PosNavigationSidebarState();
}

class _PosNavigationSidebarState extends State<PosNavigationSidebar> {
  late bool _expanded = widget.initiallyExpanded || widget.isPhoneDrawer;

  @override
  void didUpdateWidget(covariant PosNavigationSidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initiallyExpanded != widget.initiallyExpanded &&
        !widget.isPhoneDrawer) {
      _expanded = widget.initiallyExpanded;
    }
  }

  bool get _isOwner =>
      const {'tenant_admin', 'owner'}.contains(widget.role.toLowerCase());

  bool get _isManager => const {
    'tenant_admin',
    'owner',
    'manager',
  }.contains(widget.role.toLowerCase());

  List<_NavigationGroup> get _groups {
    final counter = <_NavigationEntry>[
      const _NavigationEntry(
        'Register',
        Icons.storefront_outlined,
        PosNavigationAction.register,
      ),
      if (!widget.isPhoneDrawer)
        _NavigationEntry(
          'Receipts',
          Icons.receipt_long_outlined,
          PosNavigationAction.receipts,
          badge: widget.pendingCount > 0 ? '${widget.pendingCount}' : null,
        ),
      const _NavigationEntry(
        'Parked Orders',
        Icons.pending_actions_outlined,
        PosNavigationAction.parkedOrders,
        subtitle: 'Device-local',
      ),
    ];

    final shifts = <_NavigationEntry>[
      const _NavigationEntry(
        'My Shift & X-Reading',
        Icons.point_of_sale_outlined,
        PosNavigationAction.shiftActions,
      ),
      const _NavigationEntry(
        'Petty Cash & Drawer',
        Icons.account_balance_wallet_outlined,
        PosNavigationAction.pettyCash,
      ),
      if (_isManager)
        const _NavigationEntry(
          'Business Day & Z-Reading',
          Icons.summarize_outlined,
          PosNavigationAction.businessDay,
        ),
      if (!widget.isPhoneDrawer)
        const _NavigationEntry(
          'Dashboard',
          Icons.dashboard_outlined,
          PosNavigationAction.dashboard,
        ),
    ];

    final backoffice = <_NavigationEntry>[
      if (_isManager &&
          (widget.isStandalone || widget.permissions.canManageCatalog))
        _NavigationEntry(
          'Catalog & Categories',
          Icons.category_outlined,
          PosNavigationAction.catalog,
          subtitle: widget.isStandalone
              ? null
              : widget.isOnline
              ? null
              : 'Read-only while Cloud is offline',
        ),
      if (_isManager &&
          (widget.isStandalone || widget.permissions.canAdjustStock))
        const _NavigationEntry(
          'Inventory & Stock',
          Icons.inventory_2_outlined,
          PosNavigationAction.inventory,
        ),
      if (_isOwner &&
          (widget.isStandalone || widget.permissions.canManageStaff))
        const _NavigationEntry(
          'Staff & PINs',
          Icons.people_outline,
          PosNavigationAction.staff,
        ),
      if (_isManager)
        const _NavigationEntry(
          'Local Summary / Reports',
          Icons.assessment_outlined,
          PosNavigationAction.localSummary,
          subtitle: 'Device-local',
        ),
    ];

    final settings = <_NavigationEntry>[
      if (_isManager)
        const _NavigationEntry(
          'POS Controls',
          Icons.tune_outlined,
          PosNavigationAction.posControls,
        ),
      if (_isManager && (_isOwner || widget.isStandalone))
        const _NavigationEntry(
          'Store, Tax & Receipt',
          Icons.store_mall_directory_outlined,
          PosNavigationAction.storeSettings,
        ),
      if (_isManager)
        const _NavigationEntry(
          'Printer & Device',
          Icons.print_outlined,
          PosNavigationAction.printerDevice,
        ),
      if (_isManager && widget.isStandalone)
        const _NavigationEntry(
          'Backup & Restore',
          Icons.backup_outlined,
          PosNavigationAction.backup,
        ),
      if (_isManager && !widget.isStandalone && widget.isOnline)
        const _NavigationEntry(
          'Web Admin Portal',
          Icons.admin_panel_settings_outlined,
          PosNavigationAction.webAdmin,
        ),
    ];

    return [
      _NavigationGroup('Counter / POS', Icons.point_of_sale, counter),
      _NavigationGroup('Shifts & Cash', Icons.payments_outlined, shifts),
      if (_isManager)
        _NavigationGroup(
          'Store-Floor Backoffice',
          Icons.store_mall_directory_outlined,
          backoffice,
        ),
      if (settings.isNotEmpty)
        _NavigationGroup('Settings', Icons.settings_outlined, settings),
      if (widget.role.toLowerCase() == 'cashier')
        const _NavigationGroup(
          'PIN Override',
          Icons.admin_panel_settings_outlined,
          [
            _NavigationEntry(
              'Manager / Owner Tools',
              Icons.admin_panel_settings_outlined,
              PosNavigationAction.managerTools,
              subtitle: 'PIN required',
            ),
          ],
        ),
    ].where((group) => group.entries.isNotEmpty).toList();
  }

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    child: SizedBox(
      width: widget.isPhoneDrawer ? null : (_expanded ? 264 : 72),
      child: SafeArea(
        child: Column(
          children: [
            if (!widget.isPhoneDrawer)
              Align(
                alignment: _expanded ? Alignment.centerRight : Alignment.center,
                child: IconButton(
                  tooltip: _expanded
                      ? 'Collapse navigation'
                      : 'Expand navigation',
                  onPressed: () => setState(() => _expanded = !_expanded),
                  icon: Icon(
                    _expanded ? Icons.chevron_left : Icons.chevron_right,
                  ),
                ),
              )
            else
              ListTile(
                leading: const Icon(Icons.storefront_outlined),
                title: Text(
                  widget.storeName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            Expanded(
              child: _expanded
                  ? _expandedGroups(context)
                  : _collapsedItems(context),
            ),
            const Divider(height: 1),
            _entryTile(
              context,
              const _NavigationEntry(
                'Sign Out',
                Icons.logout,
                PosNavigationAction.signOut,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _expandedGroups(BuildContext context) => ListView(
    padding: EdgeInsets.zero,
    children: [
      for (final group in _groups)
        ExpansionTile(
          leading: Icon(group.icon),
          title: Text(group.title),
          initiallyExpanded: true,
          children: [
            for (final entry in group.entries) _entryTile(context, entry),
          ],
        ),
    ],
  );

  Widget _collapsedItems(BuildContext context) => ListView(
    padding: EdgeInsets.zero,
    children: [
      for (final group in _groups) ...[
        Tooltip(message: group.title, child: Icon(group.icon)),
        for (final entry in group.entries)
          IconButton(
            tooltip: entry.title,
            onPressed: () => _select(entry.action),
            icon: entry.badge == null
                ? Icon(entry.icon)
                : Badge(label: Text(entry.badge!), child: Icon(entry.icon)),
          ),
      ],
    ],
  );

  Widget _entryTile(BuildContext context, _NavigationEntry entry) => Material(
    color: Colors.transparent,
    child: ListTile(
      dense: true,
      leading: Icon(entry.icon),
      title: Text(entry.title),
      subtitle: entry.subtitle == null ? null : Text(entry.subtitle!),
      trailing: entry.badge == null ? null : Badge(label: Text(entry.badge!)),
      selected: _isSelected(entry.action),
      onTap: () => _select(entry.action),
    ),
  );

  bool _isSelected(PosNavigationAction action) => switch (action) {
    PosNavigationAction.register => widget.selectedIndex == 0,
    PosNavigationAction.receipts => widget.selectedIndex == 1,
    PosNavigationAction.dashboard => widget.selectedIndex == 2,
    _ => false,
  };

  void _select(PosNavigationAction action) {
    if (widget.isPhoneDrawer) Navigator.of(context).pop();
    switch (action) {
      case PosNavigationAction.register:
        widget.onDestinationSelected(0);
      case PosNavigationAction.receipts:
        widget.onDestinationSelected(1);
      case PosNavigationAction.dashboard:
        widget.onDestinationSelected(2);
      default:
        widget.onAction(action);
    }
  }
}

class PosAdaptiveBottomNavigationBar extends StatelessWidget {
  const PosAdaptiveBottomNavigationBar({
    required this.selectedIndex,
    required this.pendingCount,
    required this.onDestinationSelected,
    super.key,
  });

  final int selectedIndex;
  final int pendingCount;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: NavigationBar(
      selectedIndex: selectedIndex,
      onDestinationSelected: onDestinationSelected,
      destinations: [
        const NavigationDestination(
          icon: Icon(Icons.storefront_outlined),
          label: 'Register',
        ),
        NavigationDestination(
          icon: pendingCount > 0
              ? Badge(
                  label: Text('$pendingCount'),
                  child: const Icon(Icons.receipt_long_outlined),
                )
              : const Icon(Icons.receipt_long_outlined),
          label: 'Receipts',
        ),
        const NavigationDestination(
          icon: Icon(Icons.dashboard_outlined),
          label: 'Dashboard',
        ),
      ],
    ),
  );
}

class _NavigationGroup {
  const _NavigationGroup(this.title, this.icon, this.entries);

  final String title;
  final IconData icon;
  final List<_NavigationEntry> entries;
}

class _NavigationEntry {
  const _NavigationEntry(
    this.title,
    this.icon,
    this.action, {
    this.subtitle,
    this.badge,
  });

  final String title;
  final IconData icon;
  final PosNavigationAction action;
  final String? subtitle;
  final String? badge;
}
