import 'package:material_ui/material_ui.dart';

import '../../../core/models/remote_store.dart';

class RemoteStorePickerScreen extends StatelessWidget {
  const RemoteStorePickerScreen({
    required this.stores,
    this.selectedUuid,
    this.allowCancel = false,
    this.onSelected,
    this.notice,
    super.key,
  });

  final List<AuthorizedRemoteStore> stores;
  final String? selectedUuid;
  final bool allowCancel;
  final ValueChanged<String>? onSelected;
  final String? notice;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: allowCancel,
        title: const Text('Select a store'),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Choose the store you want to use.',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (notice != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      notice!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Expanded(
                    child: GridView.builder(
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 360,
                            mainAxisExtent: 112,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 12,
                          ),
                      itemCount: stores.length,
                      itemBuilder: (context, index) {
                        final store = stores[index];
                        final isSelected = store.uuid == selectedUuid;
                        return Card(
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () {
                              final onSelected = this.onSelected;
                              if (onSelected == null) {
                                Navigator.of(context).pop(store.uuid);
                              } else {
                                onSelected(store.uuid);
                              }
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Row(
                                children: [
                                  Icon(
                                    isSelected
                                        ? Icons.check_circle
                                        : Icons.storefront_outlined,
                                    size: 30,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primary,
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          store.name,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .titleMedium,
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          store.isChildWorkspace
                                              ? 'Workspace · ${store.tenantName ?? 'Business'}'
                                              : store.uuid,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: store.isChildWorkspace
                                              ? Theme.of(context)
                                                    .textTheme
                                                    .labelMedium
                                              : null,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
