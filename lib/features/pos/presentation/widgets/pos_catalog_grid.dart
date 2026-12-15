import 'package:material_ui/material_ui.dart';

import '../../../../theme/app_theme.dart';

enum PosCatalogAction {
  addProduct,
  quickAmount,
  browseCatalog,
  toggleMode,
  toggleImages,
}

class PosCatalogGrid extends StatelessWidget {
  const PosCatalogGrid({
    required this.filteredProducts,
    required this.categories,
    required this.selectedCategoryId,
    required this.searchController,
    required this.searchFocusNode,
    required this.isStandalone,
    required this.scanFirst,
    required this.showProductImages,
    required this.orderAndLoyaltyControls,
    required this.scannedItemsPanel,
    required this.categoryColor,
    required this.categoryForeground,
    required this.onCategorySelected,
    required this.onSearchChanged,
    required this.onBarcodeSubmitted,
    required this.onActionSelected,
    required this.buildProductCard,
    super.key,
  });

  final List<Map<String, dynamic>> filteredProducts;
  final List<Map<String, dynamic>> categories;
  final String? selectedCategoryId;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final bool isStandalone;
  final bool scanFirst;
  final bool showProductImages;
  final Widget orderAndLoyaltyControls;
  final Widget scannedItemsPanel;
  final Color? Function(Map<String, dynamic>?) categoryColor;
  final Color Function(Color) categoryForeground;
  final ValueChanged<String?> onCategorySelected;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<String> onBarcodeSubmitted;
  final ValueChanged<PosCatalogAction> onActionSelected;
  final Widget Function(Map<String, dynamic>) buildProductCard;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      orderAndLoyaltyControls,
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 340;
            return Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: searchController,
                    focusNode: searchFocusNode,
                    autofocus: scanFirst,
                    onChanged: onSearchChanged,
                    onSubmitted: onBarcodeSubmitted,
                    decoration: InputDecoration(
                      hintText: scanFirst
                          ? 'Scan barcode or enter SKU'
                          : 'Search products',
                      prefixIcon: const Icon(Icons.search),
                    ),
                  ),
                ),
                if (isStandalone && !compact) ...[
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Add product',
                    onPressed: () =>
                        onActionSelected(PosCatalogAction.addProduct),
                    icon: const Icon(Icons.add_box_outlined),
                  ),
                ],
                const SizedBox(width: 8),
                PopupMenuButton<PosCatalogAction>(
                  tooltip: 'More POS actions',
                  icon: const Icon(Icons.more_vert),
                  onSelected: onActionSelected,
                  itemBuilder: (context) => [
                    if (isStandalone)
                      const PopupMenuItem(
                        value: PosCatalogAction.addProduct,
                        child: Text('Add product'),
                      ),
                    const PopupMenuItem(
                      value: PosCatalogAction.quickAmount,
                      child: Text('Quick amount'),
                    ),
                    if (scanFirst)
                      const PopupMenuItem(
                        value: PosCatalogAction.browseCatalog,
                        child: Text('Browse catalog · F3'),
                      ),
                    PopupMenuItem(
                      value: PosCatalogAction.toggleMode,
                      child: Text(
                        scanFirst
                            ? 'Switch to Touch Tiles'
                            : 'Switch to Scan First',
                      ),
                    ),
                    PopupMenuItem(
                      value: PosCatalogAction.toggleImages,
                      child: Text(
                        showProductImages
                            ? 'Hide product images'
                            : 'Show product images',
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
      if (!scanFirst) ...[
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: ChoiceChip(
                  label: const Text('All'),
                  selected: selectedCategoryId == null,
                  onSelected: (_) => onCategorySelected(null),
                ),
              ),
              for (final category in categories)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: ChoiceChip(
                    label: Text('${category['name']}'),
                    selected: selectedCategoryId == '${category['id']}',
                    selectedColor: categoryColor(category),
                    backgroundColor: categoryColor(category)
                        ?.withValues(alpha: .14),
                    labelStyle: TextStyle(
                      color:
                          selectedCategoryId == '${category['id']}' &&
                              categoryColor(category) != null
                          ? categoryForeground(categoryColor(category)!)
                          : AppColors.inkPrimary,
                    ),
                    onSelected: (_) => onCategorySelected('${category['id']}'),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 1000
                  ? 5
                  : constraints.maxWidth >= 700
                  ? 4
                  : constraints.maxWidth >= 440
                  ? 3
                  : 2;
              return GridView.builder(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  mainAxisExtent: 252,
                ),
                itemCount: filteredProducts.length,
                itemBuilder: (context, index) =>
                    buildProductCard(filteredProducts[index]),
              );
            },
          ),
        ),
      ] else
        Expanded(child: scannedItemsPanel),
    ],
  );
}
