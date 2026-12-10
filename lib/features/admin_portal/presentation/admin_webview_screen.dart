import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter/webview_flutter.dart';

class AdminWebViewScreen extends StatefulWidget {
  const AdminWebViewScreen({
    required this.bridgeUrl,
    required this.allowedOrigin,
    required this.title,
    super.key,
  });

  final Uri bridgeUrl;
  final Uri allowedOrigin;
  final String title;

  @override
  State<AdminWebViewScreen> createState() => _AdminWebViewScreenState();
}

class _AdminWebViewScreenState extends State<AdminWebViewScreen> {
  WebViewController? _controller;
  int _progress = 0;
  bool _isClosing = false;
  bool _canPop = false;
  String? _initializationError;

  bool get _supportsEmbeddedWebView =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  void initState() {
    super.initState();
    if (!_supportsEmbeddedWebView) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !context.mounted) return;
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Open Admin Portal in your browser'),
            content: const Text(
              'This desktop build does not embed the mobile WebView. '
              'Copy the short-lived admin link and open it in your browser.',
            ),
            actions: [
              TextButton(
                onPressed: () => _closeDesktopDialog(dialogContext),
                child: const Text('Back to POS'),
              ),
              FilledButton.icon(
                onPressed: () => _copyAdminLink(dialogContext),
                icon: const Icon(Icons.copy),
                label: const Text('Copy Admin Link'),
              ),
            ],
          ),
        );
      });
      return;
    }
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (progress) {
            if (mounted) setState(() => _progress = progress);
          },
          onNavigationRequest: _handleNavigation,
          onWebResourceError: (_) {
            if (mounted) setState(() => _progress = 100);
          },
        ),
      );
    _initialize();
  }

  Future<void> _initialize() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      if (WebViewPlatform.instance is AndroidWebViewPlatform) {
        final androidController =
            controller.platform as AndroidWebViewController;
        await androidController.setOnShowFileSelector(_selectFiles);
        if (!mounted) return;
      }
      final currentAgent = await controller.getUserAgent();
      if (!mounted) return;
      final userAgent = currentAgent ?? '';
      await controller.setUserAgent(
        '${userAgent.trim()} CA-POS-Mobile/1.0'.trim(),
      );
      if (!mounted) return;
      await controller.loadRequest(widget.bridgeUrl);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _initializationError = 'Admin Portal could not be opened. Try again.';
      });
    }
  }

  Future<List<String>> _selectFiles(FileSelectorParams params) async {
    if (params.mode == FileSelectorMode.save) return [];
    try {
      final picker = ImagePicker();
      if (params.mode == FileSelectorMode.openMultiple) {
        final images = await picker.pickMultiImage();
        if (!mounted || !context.mounted) return [];
        return images.map((image) => image.path).toList();
      }
      final image = await picker.pickImage(
        source: params.isCaptureEnabled
            ? ImageSource.camera
            : ImageSource.gallery,
      );
      if (!mounted || !context.mounted || image == null) return [];
      return [image.path];
    } catch (_) {
      if (!mounted || !context.mounted) return [];
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to open the file selector.')),
      );
      return [];
    }
  }

  NavigationDecision _handleNavigation(NavigationRequest request) {
    final uri = Uri.tryParse(request.url);
    if (uri == null) return NavigationDecision.prevent;
    if (!_isAllowedOrigin(uri)) return NavigationDecision.prevent;
    if (_isPosPath(uri.path)) {
      _close();
      return NavigationDecision.prevent;
    }
    return NavigationDecision.navigate;
  }

  bool _isPosPath(String path) => path == '/pos' || path.startsWith('/pos/');

  bool _isAllowedOrigin(Uri uri) =>
      uri.scheme == widget.allowedOrigin.scheme &&
      uri.host == widget.allowedOrigin.host &&
      uri.port == widget.allowedOrigin.port;

  Future<void> _handleBack() async {
    if (_isClosing) return;
    final controller = _controller;
    if (controller != null && await controller.canGoBack()) {
      if (!mounted) return;
      await controller.goBack();
      return;
    }
    if (!mounted) return;
    _close();
  }

  Future<void> _copyAdminLink(BuildContext dialogContext) async {
    await Clipboard.setData(ClipboardData(text: widget.bridgeUrl.toString()));
    if (!mounted || !context.mounted || !dialogContext.mounted) return;
    Navigator.of(dialogContext).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Admin link copied. Paste it into your browser promptly.',
        ),
      ),
    );
  }

  void _closeDesktopDialog(BuildContext dialogContext) {
    Navigator.of(dialogContext).pop();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !context.mounted) return;
      _close();
    });
  }

  void _close() {
    if (_isClosing || !mounted) return;
    _isClosing = true;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _canPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !context.mounted) return;
      Navigator.of(context).pop();
    });
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: _canPop,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _handleBack();
    },
    child: Scaffold(
      appBar: AppBar(
        leadingWidth: 140,
        leading: TextButton.icon(
          onPressed: _close,
          icon: const Icon(Icons.arrow_back),
          label: const Text('Back to POS'),
        ),
        title: Text(widget.title),
        actions: [
          if (_controller != null)
            IconButton(
              tooltip: 'Reload',
              onPressed: () {
                FocusManager.instance.primaryFocus?.unfocus();
                _controller?.reload();
              },
              icon: const Icon(Icons.refresh),
            ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: _progress < 100
              ? LinearProgressIndicator(value: _progress / 100)
              : const SizedBox(height: 2),
        ),
      ),
      body: _initializationError != null
          ? Center(child: Text(_initializationError!))
          : _controller == null
          ? _desktopAdminLinkPanel()
          : WebViewWidget(controller: _controller!),
    ),
  );

  Widget _desktopAdminLinkPanel() => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: Card(
        margin: const EdgeInsets.all(24),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.open_in_browser_outlined, size: 40),
              const SizedBox(height: 12),
              const Text(
                'Open Admin Portal in your browser',
                style: TextStyle(fontWeight: FontWeight.w700),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              const Text(
                'This desktop build does not embed the mobile WebView. '
                'Copy the short-lived admin link and open it in your browser.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(text: widget.bridgeUrl.toString()),
                  );
                  if (!mounted || !context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Admin link copied. Paste it into your browser promptly.',
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.copy),
                label: const Text('Copy Admin Link'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
