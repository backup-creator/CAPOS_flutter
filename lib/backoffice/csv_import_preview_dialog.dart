import 'package:material_ui/material_ui.dart';

import '../core/csv/pos_csv_service.dart';

class CsvImportPreviewDialog extends StatefulWidget {
  const CsvImportPreviewDialog({
    required this.csv,
    required this.service,
    required this.performedBy,
    super.key,
  });

  final String csv;
  final PosCsvService service;
  final Map<String, dynamic> performedBy;

  @override
  State<CsvImportPreviewDialog> createState() => _CsvImportPreviewDialogState();
}

class _CsvImportPreviewDialogState extends State<CsvImportPreviewDialog> {
  CsvImportPreview? _preview;
  CsvDuplicateMode _mode = CsvDuplicateMode.failOnDuplicate;
  bool _loading = true;
  bool _committing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  Future<void> _loadPreview() async {
    try {
      final preview = await widget.service.previewProductCsvImport(
        widget.csv,
        mode: _mode,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _changeMode(CsvDuplicateMode? mode) {
    if (mode == null || _preview == null) return;
    setState(() {
      _mode = mode;
      _preview = _preview!.withMode(mode);
    });
  }

  Future<void> _commit() async {
    final preview = _preview;
    if (preview == null ||
        preview.errors.isNotEmpty ||
        preview.actionableCount == 0 ||
        _committing) {
      return;
    }
    setState(() {
      _committing = true;
      _error = null;
    });
    try {
      final entitlements = await widget.service.database.currentEntitlements();
      if (!entitlements.canBulkImport) {
        if (!mounted) return;
        setState(() => _committing = false);
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Upgrade to CA-POS Pro'),
            content: const Text('CSV bulk product import requires CA-POS Pro.'),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
        return;
      }
      final count = await widget.service.commitProductCsvImport(
        preview,
        performedBy: widget.performedBy,
      );
      if (!mounted) return;
      Navigator.of(context).pop(count);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _committing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return AlertDialog(
      title: const Text('Preview product import'),
      content: SizedBox(
        width: 760,
        height: MediaQuery.sizeOf(context).height * 0.68,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DropdownButtonFormField<CsvDuplicateMode>(
                    initialValue: _mode,
                    decoration: const InputDecoration(
                      labelText: 'Duplicate handling',
                    ),
                    items: [
                      for (final mode in CsvDuplicateMode.values)
                        DropdownMenuItem(value: mode, child: Text(mode.label)),
                    ],
                    onChanged: _changeMode,
                  ),
                  const SizedBox(height: 8),
                  if (preview != null)
                    Wrap(
                      spacing: 8,
                      children: [
                        Chip(label: Text('Valid New ${preview.validNewCount}')),
                        Chip(
                          label: Text('Will Update ${preview.willUpdateCount}'),
                        ),
                        Chip(label: Text('Will Skip ${preview.willSkipCount}')),
                        Chip(label: Text('Errors ${preview.errors.length}')),
                      ],
                    ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        _error!,
                        style: const TextStyle(color: Colors.red),
                      ),
                    ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: preview == null || preview.rows.isEmpty
                        ? const Center(child: Text('No product rows found.'))
                        : ListView.builder(
                            itemCount: preview.rows.length,
                            itemBuilder: (context, index) {
                              final row = preview.rows[index];
                              final action = row.errors.isNotEmpty
                                  ? 'Error'
                                  : !row.isExisting
                                  ? 'New'
                                  : switch (_mode) {
                                      CsvDuplicateMode.failOnDuplicate =>
                                        'Existing',
                                      CsvDuplicateMode.skipExisting => 'Skip',
                                      CsvDuplicateMode.updateExisting =>
                                        'Update',
                                    };
                              return ListTile(
                                dense: true,
                                title: Text(
                                  'Row ${row.rowNumber}: ${row.name.isEmpty ? '(missing name)' : row.name}',
                                ),
                                subtitle: Text(
                                  row.errors.isEmpty
                                      ? 'SKU ${row.sku ?? '(blank)'} · $action'
                                      : row.errors
                                            .map((error) => error.toString())
                                            .join('\n'),
                                ),
                                trailing: Text(action),
                                isThreeLine: row.errors.isNotEmpty,
                              );
                            },
                          ),
                  ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: _committing ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed:
              preview == null ||
                  preview.errors.isNotEmpty ||
                  preview.actionableCount == 0 ||
                  _loading ||
                  _committing
              ? null
              : _commit,
          icon: _committing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check),
          label: const Text('Confirm Import'),
        ),
      ],
    );
  }
}
