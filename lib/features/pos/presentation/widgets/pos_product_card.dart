import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../../theme/app_theme.dart';

class PosProductCard extends StatelessWidget {
  const PosProductCard({
    required this.product,
    required this.fallbackLabel,
    required this.priceLabel,
    required this.stockLabel,
    required this.stockColor,
    required this.categoryColor,
    required this.categoryName,
    required this.categoryForeground,
    required this.showProductImages,
    required this.showInventory,
    required this.showWholesale,
    required this.outOfStock,
    required this.lowStock,
    required this.expiringSoon,
    required this.onTap,
    super.key,
  });

  final Map<String, dynamic> product;
  final String fallbackLabel;
  final String priceLabel;
  final String stockLabel;
  final Color stockColor;
  final Color? categoryColor;
  final String categoryName;
  final Color Function(Color) categoryForeground;
  final bool showProductImages;
  final bool showInventory;
  final bool showWholesale;
  final bool outOfStock;
  final bool lowStock;
  final bool expiringSoon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final imageBlob = product['image_blob'];
    final sku = '${product['sku'] ?? ''}'.trim();
    final productName = '${product['name'] ?? ''}'.trim();
    final stockBackground = outOfStock
        ? AppColors.dangerSoft
        : lowStock
        ? AppColors.warningSoft
        : AppColors.successSoft;
    final content = Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(
                    color: AppColors.surfaceSubtle,
                    child: showProductImages && imageBlob is Uint8List
                        ? Image.memory(
                            imageBlob,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => const Icon(
                              Icons.inventory_2_outlined,
                              size: 34,
                              color: AppColors.inkMuted,
                            ),
                          )
                        : Container(
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  AppColors.surfaceSubtle,
                                  AppColors.surface,
                                ],
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              fallbackLabel,
                              style: const TextStyle(
                                color: AppColors.inkMuted,
                                fontSize: 40,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                  ),
                  if (expiringSoon)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.warningSoft,
                          border: Border.all(color: AppColors.warning),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text(
                          'Expiring soon',
                          style: TextStyle(
                            color: AppColors.warning,
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  if (outOfStock)
                    Positioned(
                      left: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.danger,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text(
                          'Unavailable',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            productName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: AppColors.inkPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (sku.isNotEmpty || categoryName.isNotEmpty) ...[
            const SizedBox(height: 2),
            Row(
              children: [
                if (sku.isNotEmpty)
                  Expanded(
                    child: Text(
                      sku,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.inkSecondary,
                        fontSize: 10,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                if (sku.isNotEmpty && categoryName.isNotEmpty)
                  const SizedBox(width: 4),
                if (categoryName.isNotEmpty)
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color:
                            categoryColor?.withValues(alpha: 0.14) ??
                            AppColors.surfaceSubtle,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        categoryName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: categoryColor == null
                              ? AppColors.inkSecondary
                              : categoryForeground(categoryColor!),
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 3),
          Text(
            priceLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.price.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 3),
          if (showInventory || showWholesale)
            Row(
              children: [
                if (showInventory)
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: stockBackground,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        stockLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.quantity.copyWith(
                          color: stockColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                if (showWholesale)
                  const Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: Icon(
                      Icons.local_offer_outlined,
                      size: 16,
                      color: AppColors.inkMuted,
                      semanticLabel: 'Wholesale available',
                    ),
                  ),
              ],
            ),
        ],
      ),
    );

    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: InkWell(
        onTap: outOfStock ? null : onTap,
        child: outOfStock ? Opacity(opacity: 0.68, child: content) : content,
      ),
    );
  }
}
