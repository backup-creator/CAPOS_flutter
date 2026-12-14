class MobileBackofficePermissions {
  const MobileBackofficePermissions({
    this.canManageCatalog = false,
    this.canAdjustStock = false,
    this.canManageStaff = false,
  });

  final bool canManageCatalog;
  final bool canAdjustStock;
  final bool canManageStaff;

  factory MobileBackofficePermissions.fromResponse(Map<String, dynamic> data) {
    final permissions = data['permissions'];
    if (permissions is! Map) return const MobileBackofficePermissions();

    return MobileBackofficePermissions(
      canManageCatalog: _permissionValue(permissions['can_manage_catalog']),
      canAdjustStock: _permissionValue(permissions['can_adjust_stock']),
      canManageStaff: _permissionValue(permissions['can_manage_staff']),
    );
  }

  factory MobileBackofficePermissions.fromMap(Map<String, dynamic> data) =>
      MobileBackofficePermissions(
        canManageCatalog: _permissionValue(data['can_manage_catalog']),
        canAdjustStock: _permissionValue(data['can_adjust_stock']),
        canManageStaff: _permissionValue(data['can_manage_staff']),
      );

  Map<String, dynamic> toJson() => {
    'can_manage_catalog': canManageCatalog,
    'can_adjust_stock': canAdjustStock,
    'can_manage_staff': canManageStaff,
  };
}

bool _permissionValue(dynamic value) =>
    value == true ||
    value == 1 ||
    value == '1' ||
    (value is String && value.toLowerCase() == 'true');
