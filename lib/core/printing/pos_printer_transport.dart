import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

import 'escpos_receipt_builder.dart';

class PosPrinterDevice {
  const PosPrinterDevice({required this.name, required this.target});

  final String name;
  final String target;
}

abstract interface class PosPrinterTransport {
  Future<void> printBytes({
    required String transport,
    required String target,
    required List<int> bytes,
  });

  Future<List<PosPrinterDevice>> discoverPrinters(String transport);

  Future<void> sendDrawerKick({
    required String transport,
    required String target,
    required int pin,
  });
}

class PlatformPosPrinterTransport implements PosPrinterTransport {
  PlatformPosPrinterTransport({
    WindowsRawPrintSpooler? windows,
    AndroidBluetoothPrinterTransport? android,
  }) : _windows = windows ?? WindowsRawPrintSpooler(),
       _android = android ?? AndroidBluetoothPrinterTransport();

  final WindowsRawPrintSpooler _windows;
  final AndroidBluetoothPrinterTransport _android;

  @override
  Future<void> printBytes({
    required String transport,
    required String target,
    required List<int> bytes,
  }) => switch (transport) {
    'WINDOWS_SPOOLER' when Platform.isWindows => _windows.printBytes(
      target: target,
      bytes: bytes,
    ),
    'ANDROID_BLUETOOTH' when Platform.isAndroid => _android.printBytes(
      target: target,
      bytes: bytes,
    ),
    'WINDOWS_SPOOLER' => Future.error(
      UnsupportedError(
        'Windows spooler printing is only available on Windows.',
      ),
    ),
    'ANDROID_BLUETOOTH' => Future.error(
      UnsupportedError('Bluetooth printing is only available on Android.'),
    ),
    _ => Future.error(StateError('Select a printer transport first.')),
  };

  @override
  Future<List<PosPrinterDevice>> discoverPrinters(
    String transport,
  ) => switch (transport) {
    'WINDOWS_SPOOLER' when Platform.isWindows => _windows.discoverPrinters(),
    'ANDROID_BLUETOOTH' when Platform.isAndroid => _android.discoverPrinters(),
    'WINDOWS_SPOOLER' => Future.error(
      UnsupportedError(
        'Windows printer discovery is only available on Windows.',
      ),
    ),
    'ANDROID_BLUETOOTH' => Future.error(
      UnsupportedError('Bluetooth discovery is only available on Android.'),
    ),
    _ => Future.error(
      StateError('Choose a printer transport to discover devices.'),
    ),
  };

  @override
  Future<void> sendDrawerKick({
    required String transport,
    required String target,
    required int pin,
  }) => printBytes(
    transport: transport,
    target: target,
    bytes: EscPosReceiptBuilder.drawerKickBytes(pin),
  );
}

class AndroidBluetoothPrinterTransport {
  static const _channel = MethodChannel('ca_pos_mobile/printer');

  Future<List<PosPrinterDevice>> discoverPrinters() async {
    final devices = await _channel.invokeListMethod<Object?>(
      'listBluetoothPrinters',
    );
    return [
      for (final item in devices ?? const <Object?>[])
        if (item is Map)
          PosPrinterDevice(
            name: '${item['name'] ?? 'Bluetooth printer'}',
            target: '${item['address'] ?? ''}',
          ),
    ];
  }

  Future<void> printBytes({
    required String target,
    required List<int> bytes,
  }) async {
    if (target.trim().isEmpty) {
      throw ArgumentError.value(target, 'target', 'Select a paired printer.');
    }
    await _channel.invokeMethod<void>('printBytes', {
      'target': target.trim(),
      'bytes': Uint8List.fromList(bytes),
    });
  }
}

class WindowsRawPrintSpooler {
  late final DynamicLibrary _spooler = DynamicLibrary.open('winspool.drv');
  late final DynamicLibrary _kernel = DynamicLibrary.open('kernel32.dll');

  late final _OpenPrinter _openPrinter = _spooler
      .lookupFunction<_OpenPrinterNative, _OpenPrinter>('OpenPrinterW');
  late final _ClosePrinter _closePrinter = _spooler
      .lookupFunction<_ClosePrinterNative, _ClosePrinter>('ClosePrinter');
  late final _StartDocPrinter _startDocPrinter = _spooler
      .lookupFunction<_StartDocPrinterNative, _StartDocPrinter>(
        'StartDocPrinterW',
      );
  late final _StartPagePrinter _startPagePrinter = _spooler
      .lookupFunction<_StartPagePrinterNative, _StartPagePrinter>(
        'StartPagePrinter',
      );
  late final _WritePrinter _writePrinter = _spooler
      .lookupFunction<_WritePrinterNative, _WritePrinter>('WritePrinter');
  late final _EndPagePrinter _endPagePrinter = _spooler
      .lookupFunction<_EndPagePrinterNative, _EndPagePrinter>('EndPagePrinter');
  late final _EndDocPrinter _endDocPrinter = _spooler
      .lookupFunction<_EndDocPrinterNative, _EndDocPrinter>('EndDocPrinter');
  late final _EnumPrinters _enumPrinters = _spooler
      .lookupFunction<_EnumPrintersNative, _EnumPrinters>('EnumPrintersW');
  late final _GetLastError _getLastError = _kernel
      .lookupFunction<_GetLastErrorNative, _GetLastError>('GetLastError');

  Future<List<PosPrinterDevice>> discoverPrinters() async {
    if (!Platform.isWindows) {
      throw UnsupportedError(
        'Windows printer discovery is only available on Windows.',
      );
    }
    final needed = calloc<Uint32>();
    final returned = calloc<Uint32>();
    try {
      _enumPrinters(
        0x00000002 | 0x00000004,
        nullptr,
        4,
        nullptr,
        0,
        needed,
        returned,
      );
      if (needed.value == 0) return const [];
      final buffer = calloc<Uint8>(needed.value);
      try {
        final success = _enumPrinters(
          0x00000002 | 0x00000004,
          nullptr,
          4,
          buffer,
          needed.value,
          needed,
          returned,
        );
        if (success == 0) {
          throw StateError(
            'Windows printer discovery failed (error ${_getLastError()}).',
          );
        }
        final entries = buffer.cast<_PrinterInfo4W>();
        return [
          for (var index = 0; index < returned.value; index++)
            PosPrinterDevice(
              name: (entries + index).ref.printerName.toDartString(),
              target: (entries + index).ref.printerName.toDartString(),
            ),
        ];
      } finally {
        calloc.free(buffer);
      }
    } finally {
      calloc.free(needed);
      calloc.free(returned);
    }
  }

  Future<void> printBytes({
    required String target,
    required List<int> bytes,
  }) async {
    if (!Platform.isWindows) {
      throw UnsupportedError(
        'Windows spooler printing is only available on Windows.',
      );
    }
    if (target.trim().isEmpty) {
      throw ArgumentError.value(target, 'target', 'Select a Windows printer.');
    }
    if (bytes.isEmpty) throw ArgumentError.value(bytes, 'bytes');

    final printerName = target.toNativeUtf16();
    final printer = calloc<IntPtr>();
    final documentName = 'CA POS receipt'.toNativeUtf16();
    final dataType = 'RAW'.toNativeUtf16();
    final document = calloc<_DocInfo1W>()
      ..ref.pDocName = documentName
      ..ref.pOutputFile = nullptr
      ..ref.pDataType = dataType;
    final buffer = calloc<Uint8>(bytes.length);
    final written = calloc<Uint32>();
    var documentStarted = false;
    var pageStarted = false;
    try {
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      if (_openPrinter(printerName, printer, nullptr) == 0) {
        throw StateError(
          'Could not open printer "$target" (error ${_getLastError()}).',
        );
      }
      if (_startDocPrinter(printer.value, 1, document) == 0) {
        throw StateError(
          'Could not start the printer job (error ${_getLastError()}).',
        );
      }
      documentStarted = true;
      if (_startPagePrinter(printer.value) == 0) {
        throw StateError(
          'Could not start the printer page (error ${_getLastError()}).',
        );
      }
      pageStarted = true;
      if (_writePrinter(
            printer.value,
            buffer.cast<Void>(),
            bytes.length,
            written,
          ) ==
          0) {
        throw StateError('Printer write failed (error ${_getLastError()}).');
      }
      if (written.value != bytes.length) {
        throw StateError(
          'Printer accepted ${written.value} of ${bytes.length} bytes.',
        );
      }
    } finally {
      if (pageStarted) _endPagePrinter(printer.value);
      if (documentStarted) _endDocPrinter(printer.value);
      if (printer.value != 0) _closePrinter(printer.value);
      calloc.free(printerName);
      calloc.free(printer);
      calloc.free(documentName);
      calloc.free(dataType);
      calloc.free(document);
      calloc.free(buffer);
      calloc.free(written);
    }
  }
}

final class _DocInfo1W extends Struct {
  external Pointer<Utf16> pDocName;
  external Pointer<Utf16> pOutputFile;
  external Pointer<Utf16> pDataType;
}

final class _PrinterInfo4W extends Struct {
  external Pointer<Utf16> printerName;
  external Pointer<Utf16> serverName;
  @Uint32()
  external int attributes;
}

typedef _OpenPrinterNative = Int32 Function(
  Pointer<Utf16>,
  Pointer<IntPtr>,
  Pointer<Void>,
);
typedef _OpenPrinter = int Function(
  Pointer<Utf16>,
  Pointer<IntPtr>,
  Pointer<Void>,
);
typedef _ClosePrinterNative = Int32 Function(IntPtr);
typedef _ClosePrinter = int Function(int);
typedef _StartDocPrinterNative = Uint32 Function(
  IntPtr,
  Uint32,
  Pointer<_DocInfo1W>,
);
typedef _StartDocPrinter = int Function(int, int, Pointer<_DocInfo1W>);
typedef _StartPagePrinterNative = Int32 Function(IntPtr);
typedef _StartPagePrinter = int Function(int);
typedef _WritePrinterNative = Int32 Function(
  IntPtr,
  Pointer<Void>,
  Uint32,
  Pointer<Uint32>,
);
typedef _WritePrinter = int Function(int, Pointer<Void>, int, Pointer<Uint32>);
typedef _EndPagePrinterNative = Int32 Function(IntPtr);
typedef _EndPagePrinter = int Function(int);
typedef _EndDocPrinterNative = Int32 Function(IntPtr);
typedef _EndDocPrinter = int Function(int);
typedef _EnumPrintersNative = Int32 Function(
  Uint32,
  Pointer<Utf16>,
  Uint32,
  Pointer<Uint8>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Uint32>,
);
typedef _EnumPrinters = int Function(
  int,
  Pointer<Utf16>,
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint32>,
  Pointer<Uint32>,
);
typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastError = int Function();

class FakePrinterTransport implements PosPrinterTransport {
  final printedJobs = <({String transport, String target, List<int> bytes})>[];
  final drawerKickPins = <int>[];
  final devices = <String, List<PosPrinterDevice>>{};
  Object? failure;

  @override
  Future<void> printBytes({
    required String transport,
    required String target,
    required List<int> bytes,
  }) async {
    if (failure case final error?) throw error;
    printedJobs.add((transport: transport, target: target, bytes: [...bytes]));
  }

  @override
  Future<List<PosPrinterDevice>> discoverPrinters(String transport) async =>
      List<PosPrinterDevice>.unmodifiable(devices[transport] ?? const []);

  @override
  Future<void> sendDrawerKick({
    required String transport,
    required String target,
    required int pin,
  }) async {
    drawerKickPins.add(pin);
    await printBytes(
      transport: transport,
      target: target,
      bytes: EscPosReceiptBuilder.drawerKickBytes(pin),
    );
  }
}

class PosPrintController {
  PosPrintController(this.transport);

  final PosPrinterTransport transport;

  Future<List<PosPrinterDevice>> discoverPrinters(String kind) =>
      transport.discoverPrinters(kind);

  Future<void> printBytes(
    Map<String, dynamic> printerSettings,
    List<int> bytes,
  ) async {
    final config = PrinterSettings.fromMap(printerSettings);
    if (config.transport == 'NONE') {
      throw StateError('Choose a printer transport before printing.');
    }
    if (config.target.isEmpty) {
      throw StateError('Select a printer before printing.');
    }
    await transport.printBytes(
      transport: config.transport,
      target: config.target,
      bytes: bytes,
    );
  }

  Future<void> sendDrawerKick(Map<String, dynamic> printerSettings) async {
    final config = PrinterSettings.fromMap(printerSettings);
    if (config.transport == 'NONE' || config.target.isEmpty) {
      throw StateError('Select a printer before testing the cash drawer.');
    }
    await transport.sendDrawerKick(
      transport: config.transport,
      target: config.target,
      pin: config.drawerKickPin,
    );
  }

  Future<void> printSaleReceipt({
    required Map<String, dynamic> receipt,
    required Map<String, dynamic> receiptSettings,
    required Map<String, dynamic> storeSettings,
    required Map<String, dynamic> printerSettings,
    String? cashierName,
    bool allowDrawerKick = false,
  }) {
    final config = PrinterSettings.fromMap(printerSettings);
    final builder = EscPosReceiptBuilder(paperWidthMm: config.paperWidthMm);
    return printBytes(
      printerSettings,
      builder.buildSaleReceiptBytes(
        receipt: receipt,
        receiptSettings: {
          ...receiptSettings,
          'receipt_footer_text': config.footerText,
        },
        storeSettings: storeSettings,
        cashierName: cashierName,
        openDrawerOnCash: config.openDrawerOnCash,
        drawerKickPin: config.drawerKickPin,
        allowDrawerKick: allowDrawerKick,
      ),
    );
  }

  Future<void> printShiftReport({
    required Map<String, dynamic> report,
    required bool isClosed,
    required String storeName,
    required Map<String, dynamic> printerSettings,
  }) {
    final config = PrinterSettings.fromMap(printerSettings);
    final builder = EscPosReceiptBuilder(paperWidthMm: config.paperWidthMm);
    return printBytes(
      printerSettings,
      builder.buildShiftReportBytes(
        report,
        isClosed: isClosed,
        storeName: storeName,
      ),
    );
  }

  Future<void> printTest({
    required String storeName,
    required Map<String, dynamic> printerSettings,
  }) {
    final config = PrinterSettings.fromMap(printerSettings);
    final builder = EscPosReceiptBuilder(paperWidthMm: config.paperWidthMm);
    return printBytes(
      printerSettings,
      builder.buildTestPrintBytes(
        storeName: storeName,
        timestamp: DateTime.now(),
      ),
    );
  }
}

class PrinterSettings {
  const PrinterSettings({
    required this.enabled,
    required this.transport,
    required this.target,
    required this.paperWidthMm,
    required this.openDrawerOnCash,
    required this.drawerKickPin,
    required this.footerText,
  });

  factory PrinterSettings.fromMap(Map<String, dynamic> settings) {
    final paperWidth = _intValue(settings['printer_paper_mm'], fallback: 58);
    final pin = _intValue(settings['drawer_kick_pin'], fallback: 2);
    return PrinterSettings(
      enabled: _boolValue(settings['printer_enabled']),
      transport: '${settings['printer_transport'] ?? 'NONE'}',
      target: '${settings['printer_target'] ?? ''}'.trim(),
      paperWidthMm: paperWidth == 80 ? 80 : 58,
      openDrawerOnCash: _boolValue(settings['open_drawer_on_cash']),
      drawerKickPin: pin == 5 ? 5 : 2,
      footerText:
          '${settings['receipt_footer_text'] ?? 'Thank you for your purchase!'}',
    );
  }

  final bool enabled;
  final String transport;
  final String target;
  final int paperWidthMm;
  final bool openDrawerOnCash;
  final int drawerKickPin;
  final String footerText;
}

bool _boolValue(dynamic value) =>
    value == true || value == 1 || value == '1' || value == 'true';

int _intValue(dynamic value, {required int fallback}) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? fallback;
