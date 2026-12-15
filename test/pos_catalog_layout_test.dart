import 'package:ca_pos_mobile/features/pos/presentation/widgets/pos_catalog_grid.dart';
import 'package:ca_pos_mobile/features/pos/presentation/widgets/pos_product_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('catalog cards fit narrow phone and wide desktop grids', (
    tester,
  ) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    const product = <String, dynamic>{
      'id': 1,
      'name': 'A very long product title that needs two lines and should never clip the stock pill',
      'sku': 'ITEM-123456',
      'selling_price': 125.0,
      'stock_qty': 7,
    };

    for (final size in [const Size(390, 844), const Size(1440, 900)]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PosCatalogGrid(
              filteredProducts: [product],
              categories: const [],
              selectedCategoryId: null,
              searchController: controller,
              searchFocusNode: focusNode,
              isStandalone: false,
              scanFirst: false,
              showProductImages: false,
              orderAndLoyaltyControls: const SizedBox.shrink(),
              scannedItemsPanel: const SizedBox.shrink(),
              categoryColor: (_) => null,
              categoryForeground: (_) => Colors.black,
              onCategorySelected: (_) {},
              onSearchChanged: (_) {},
              onBarcodeSubmitted: (_) {},
              onActionSelected: (_) {},
              buildProductCard: (item) => PosProductCard(
                product: item,
                fallbackLabel: 'A',
                priceLabel: '₱125.00',
                stockLabel: 'Stock 7 pieces',
                stockColor: Colors.green,
                categoryColor: null,
                categoryName: '',
                categoryForeground: (_) => Colors.black,
                showProductImages: false,
                showInventory: true,
                showWholesale: false,
                outOfStock: false,
                lowStock: false,
                expiringSoon: false,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(PosProductCard)).height, 226);
      expect(find.text('Stock 7 pieces'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}
