import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';
import 'package:shared/shared.dart';
import '../providers/product_provider.dart';
import '../services/database_helper.dart';
import '../services/ocr_service.dart';
import 'live_ocr_scanner_screen.dart';

class AddProductScreen extends StatefulWidget {
  const AddProductScreen({super.key});

  @override
  State<AddProductScreen> createState() => _AddProductScreenState();
}

class _AddProductScreenState extends State<AddProductScreen>
    with WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _barcodeController = TextEditingController();
  final _priceController = TextEditingController();
  final _stockController = TextEditingController();
  String? _selectedCategory;
  Product? _existingProduct;
  bool _isSaving = false;
  Timer? _barcodeLookupTimer;

  File? _image;
  final _picker = ImagePicker();

  bool _isOcrLoading = false;
  bool _showScanSuccess = false;
  Timer? _scanFeedbackTimer;
  final MobileScannerController _scannerController = MobileScannerController(
    formats: [
      BarcodeFormat.ean13,
      BarcodeFormat.ean8,
      BarcodeFormat.upcA,
      BarcodeFormat.upcE,
    ],
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scanFeedbackTimer?.cancel();
    _barcodeLookupTimer?.cancel();
    _scannerController.dispose();
    _nameController.dispose();
    _barcodeController.dispose();
    _priceController.dispose();
    _stockController.dispose();
    OcrService.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_scannerController.value.isInitialized) return;

    switch (state) {
      case AppLifecycleState.resumed:
        _scannerController.start();
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        _scannerController.stop();
        break;
    }
  }

  Future<void> _pickImage() async {
    final pickedFile = await _picker.pickImage(source: ImageSource.camera);
    if (pickedFile != null) {
      final imageFile = File(pickedFile.path);
      setState(() {
        _image = imageFile;
      });

      // Automatically try to extract name if field is empty
      if (_nameController.text.isEmpty) {
        _performOcr(imageFile);
      }
    }
  }

  void _performOcr(File image) async {
    setState(() => _isOcrLoading = true);

    final detectedName = await OcrService.extractProductName(image);

    if (detectedName != null && mounted) {
      setState(() {
        _nameController.text = detectedName;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nome do produto detectado via OCR!')),
      );
    }

    setState(() => _isOcrLoading = false);
  }

  void _triggerScanFeedback({bool vibrate = true}) {
    if (vibrate) {
      HapticFeedback.vibrate();
    }
    _scanFeedbackTimer?.cancel();
    setState(() {
      _showScanSuccess = true;
    });
    _scanFeedbackTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) {
        setState(() {
          _showScanSuccess = false;
        });
      }
    });
  }

  Future<void> _lookupBarcode(
    String rawBarcode, {
    required bool showSnackBar,
  }) async {
    final normalized = DatabaseHelper.normalizeBarcode(rawBarcode);
    if (normalized == null) {
      if (_existingProduct != null && mounted) {
        setState(() => _existingProduct = null);
      }
      return;
    }

    final existingProduct = await context.read<ProductProvider>().findByBarcode(
      normalized,
      checkRemote: true,
    );

    if (!mounted) return;
    // Ignore stale response if the barcode field changed while awaiting lookup
    if (DatabaseHelper.normalizeBarcode(_barcodeController.text) !=
        normalized) {
      return;
    }

    if (existingProduct != null) {
      setState(() {
        _existingProduct = existingProduct;
        if (_nameController.text.trim().isEmpty) {
          _nameController.text = existingProduct.name;
        }
        if (existingProduct.category != null &&
            existingProduct.category!.isNotEmpty) {
          _selectedCategory = existingProduct.category;
        }
        if (_priceController.text.trim().isEmpty && existingProduct.price > 0) {
          _priceController.text = NumberFormat.simpleCurrency(
            locale: "pt_BR",
          ).format(existingProduct.price);
        }
        if (_stockController.text.trim().isEmpty) {
          _stockController.text = existingProduct.stockQuantity.toString();
        }
      });

      if (showSnackBar) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Código já cadastrado: "${existingProduct.name}" (Estoque: ${existingProduct.stockQuantity}).',
            ),
            backgroundColor: Colors.amber.shade800,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } else {
      if (_existingProduct != null) {
        setState(() => _existingProduct = null);
      }
      if (showSnackBar) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Código de barras $normalized capturado!'),
            backgroundColor: Colors.green.shade700,
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  void _handleDetectedBarcode(String barcode, {bool vibrate = true}) async {
    final normalized = DatabaseHelper.normalizeBarcode(barcode);
    if (normalized == null) return;
    if (normalized == DatabaseHelper.normalizeBarcode(_barcodeController.text)) {
      return; // Ignore if same
    }

    _barcodeLookupTimer?.cancel();
    _triggerScanFeedback(vibrate: vibrate);
    setState(() {
      _existingProduct = null;
      _barcodeController.text = normalized;
    });

    await _lookupBarcode(normalized, showSnackBar: true);
  }

  void _onBarcodeTextChanged(String val) {
    final normalized = DatabaseHelper.normalizeBarcode(val);
    if (_existingProduct != null &&
        DatabaseHelper.normalizeBarcode(_existingProduct!.barcode) !=
            normalized) {
      setState(() => _existingProduct = null);
    } else {
      setState(() {});
    }

    _barcodeLookupTimer?.cancel();
    if (normalized != null) {
      _barcodeLookupTimer = Timer(const Duration(milliseconds: 400), () {
        if (mounted) {
          _lookupBarcode(normalized, showSnackBar: false);
        }
      });
    }
  }

  void _scanBarcode() async {
    final barcode = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (context) => const BarcodeScannerScreen()),
    );

    if (barcode != null) {
      _handleDetectedBarcode(barcode, vibrate: false);
    }
  }

  void _scanName() async {
    final name = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (context) => const LiveOcrScannerScreen()),
    );

    if (name != null) {
      if (!mounted) return;
      setState(() {
        _nameController.text = name;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nome capturado com sucesso!')),
      );
    }
  }

  void _saveProduct() async {
    if (_isSaving) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSaving = true);
    try {
      final barcode = DatabaseHelper.normalizeBarcode(_barcodeController.text);
      final parsedPrice = _parsePrice(_priceController.text);
      final stock = int.tryParse(_stockController.text.trim()) ?? 0;
      final provider = context.read<ProductProvider>();

      // Authoritative duplicate check by barcode (local SQLite + Supabase)
      Product? existing;
      if (barcode != null) {
        existing = await provider.findByBarcode(barcode, checkRemote: true);
      }

      if (!mounted) return;

      if (existing != null) {
        setState(() => _existingProduct = existing);
        final action = await showDialog<String>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.amber),
                SizedBox(width: 8),
                Expanded(child: Text('Produto já cadastrado')),
              ],
            ),
            content: Text(
              'Já existe um produto com o código de barras "$barcode":\n\n'
              '• Nome: ${existing!.name}\n'
              '• Preço atual: R\$ ${existing.price.toStringAsFixed(2)}\n'
              '• Estoque atual: ${existing.stockQuantity}\n\n'
              'Para evitar duplicidade, escolha como deseja prosseguir:',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 'cancel'),
                child: const Text('CANCELAR'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 'add_stock'),
                child: Text('SOMAR ESTOQUE (+$stock)'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(dialogContext, 'replace'),
                child: const Text('ATUALIZAR'),
              ),
            ],
          ),
        );

        if (!mounted || action == null || action == 'cancel') return;

        final newStock = action == 'add_stock'
            ? existing.stockQuantity + stock
            : stock;
        final updatedProduct = existing.copyWith(
          name: _nameController.text.trim(),
          barcode: barcode,
          price: parsedPrice,
          stockQuantity: newStock,
          imagePath: _image?.path ?? existing.imagePath,
          category: _selectedCategory ?? existing.category,
        );
        await provider.updateProduct(updatedProduct);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                action == 'add_stock'
                    ? 'Estoque atualizado para $newStock unidades!'
                    : 'Produto atualizado com sucesso!',
              ),
            ),
          );
          Navigator.pop(context);
        }
        return;
      }

      final product = Product(
        name: _nameController.text.trim(),
        barcode: barcode,
        price: parsedPrice,
        stockQuantity: stock,
        imagePath: _image?.path,
        category: _selectedCategory,
      );
      await provider.addProduct(product);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Produto adicionado com sucesso!')),
        );
        Navigator.pop(context);
      }
    } on DuplicateBarcodeException catch (e) {
      if (mounted) {
        setState(() => _existingProduct = e.existingProduct);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString()),
            backgroundColor: Colors.orange.shade800,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  double _parsePrice(String text) {
    if (text.isEmpty) return 0.0;
    String cleaned = text
        .replaceAll('R\$', '')
        .replaceAll(' ', '')
        .replaceAll('\u00a0', '')
        .trim();
    if (cleaned.isEmpty) return 0.0;

    if (cleaned.contains('.') && cleaned.contains(',')) {
      if (cleaned.lastIndexOf(',') > cleaned.lastIndexOf('.')) {
        cleaned = cleaned.replaceAll('.', '').replaceAll(',', '.');
      } else {
        cleaned = cleaned.replaceAll(',', '');
      }
    } else if (cleaned.contains(',')) {
      cleaned = cleaned.replaceAll(',', '.');
    }

    final directParsed = double.tryParse(cleaned);
    if (directParsed != null && directParsed > 0) {
      return directParsed;
    }

    // Fallback: digits only / 100
    String digitsOnly = text.replaceAll(RegExp(r'[^\d]'), '');
    if (digitsOnly.isEmpty) return 0.0;
    return (double.tryParse(digitsOnly) ?? 0.0) / 100;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Novo Produto')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. Quick Scan at the top
              // 1. Live Scanner Frame
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                height: 220,
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: _showScanSuccess
                        ? Colors.greenAccent
                        : Theme.of(context).colorScheme.primary,
                    width: _showScanSuccess ? 3 : 2,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(13),
                  child: Stack(
                    children: [
                      MobileScanner(
                        controller: _scannerController,
                        onDetect: (capture) {
                          if (capture.barcodes.isEmpty) return;
                          final barcode = capture.barcodes.first.rawValue;
                          if (barcode != null) {
                            _handleDetectedBarcode(barcode);
                          }
                        },
                      ),
                      // Scanner Overlay Frame
                      Center(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          width: 200,
                          height: 120,
                          decoration: BoxDecoration(
                            color: _showScanSuccess
                                ? Colors.greenAccent.withValues(alpha: 0.15)
                                : Colors.transparent,
                            border: Border.all(
                              color: _showScanSuccess
                                  ? Colors.greenAccent
                                  : Colors.cyanAccent,
                              width: _showScanSuccess ? 3 : 2,
                            ),
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                      // Visual Scan Success Flash Overlay
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedOpacity(
                            opacity: _showScanSuccess ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 200),
                            child: Container(
                              color: Colors.green.withValues(alpha: 0.35),
                              child: const Center(
                                child: Icon(
                                  Icons.check_circle,
                                  color: Colors.white,
                                  size: 64,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Flash Toggle
                      Positioned(
                        top: 10,
                        right: 10,
                        child: CircleAvatar(
                          backgroundColor: Colors.black45,
                          child: IconButton(
                            icon: const Icon(
                              Icons.flash_on,
                              color: Colors.white,
                            ),
                            onPressed: () => _scannerController.toggleTorch(),
                          ),
                        ),
                      ),
                      // Label
                      Positioned(
                        bottom: 15,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: _showScanSuccess
                                  ? Colors.green.shade700
                                  : Colors.black54,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              _showScanSuccess
                                  ? 'CÓDIGO CAPTURADO!'
                                  : 'ALINHE O CÓDIGO AQUI',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 1.2,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
              TextFormField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: 'Nome do Produto',
                  prefixIcon: const Icon(Icons.label_outline),
                  border: const OutlineInputBorder(),
                  suffixIcon: _isOcrLoading
                      ? const Padding(
                          padding: EdgeInsets.all(12.0),
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_image != null)
                              IconButton(
                                icon: const Icon(Icons.refresh),
                                onPressed: () => _performOcr(_image!),
                                tooltip: 'Re-extrair da foto',
                              ),
                            IconButton(
                              icon: const Icon(Icons.camera_alt),
                              onPressed: _scanName,
                              tooltip: 'Escanear nome com a câmera',
                            ),
                          ],
                        ),
                ),
                validator: (value) =>
                    value!.isEmpty ? 'Campo obrigatório' : null,
              ),
              const SizedBox(height: 16),
              Consumer<ProductProvider>(
                builder: (context, provider, _) {
                  final availableCategories = provider.categories
                      .where((cat) => cat != 'Todos')
                      .toList();
                  final safeValue =
                      availableCategories.contains(_selectedCategory)
                      ? _selectedCategory
                      : null;
                  return DropdownButtonFormField<String>(
                    initialValue: safeValue,
                    decoration: InputDecoration(
                      labelText: availableCategories.isEmpty
                          ? 'Categoria (opcional)'
                          : 'Categoria',
                      hintText: availableCategories.isEmpty
                          ? 'Nenhuma categoria cadastrada'
                          : null,
                      prefixIcon: const Icon(Icons.category_outlined),
                      border: const OutlineInputBorder(),
                    ),
                    items: availableCategories
                        .map(
                          (cat) =>
                              DropdownMenuItem(value: cat, child: Text(cat)),
                        )
                        .toList(),
                    onChanged: availableCategories.isEmpty
                        ? null
                        : (val) => setState(() => _selectedCategory = val),
                    validator: (value) {
                      if (availableCategories.isEmpty) return null;
                      return value == null ? 'Selecione uma categoria' : null;
                    },
                  );
                },
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _barcodeController,
                      decoration: InputDecoration(
                        labelText: 'Código de Barras',
                        prefixIcon: const Icon(Icons.qr_code_scanner),
                        suffixIcon: _showScanSuccess
                            ? const Icon(
                                Icons.check_circle,
                                color: Colors.greenAccent,
                              )
                            : null,
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: _onBarcodeTextChanged,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _scanBarcode,
                    icon: const Icon(Icons.camera_alt),
                    tooltip: 'Escanear',
                  ),
                ],
              ),
              if (_existingProduct != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.amber.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        color: Colors.amber,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Código já cadastrado: ${_existingProduct!.name} (Estoque atual: ${_existingProduct!.stockQuantity}). Salvar irá atualizar este produto sem duplicar.',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _priceController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Preço (R\$)',
                        prefixIcon: Icon(Icons.attach_money),
                        border: OutlineInputBorder(),
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        CurrencyInputFormatter(),
                      ],
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Obrigatório';
                        }
                        if (_parsePrice(value) <= 0) {
                          return 'Informe um preço válido maior que zero';
                        }
                        return null;
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: TextFormField(
                      controller: _stockController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Estoque Inicial',
                        prefixIcon: Icon(Icons.inventory),
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) =>
                          value!.isEmpty ? 'Obrigatório' : null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              const Text(
                'Foto do Produto (Opcional)',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              _buildImageSelector(),
              const SizedBox(height: 32),
              ElevatedButton.icon(
                onPressed: _isSaving ? null : _saveProduct,
                icon: _isSaving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save),
                label: Text(
                  _isSaving
                      ? 'SALVANDO...'
                      : (_existingProduct != null
                            ? 'ATUALIZAR PRODUTO'
                            : 'SALVAR PRODUTO'),
                ),
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildImageSelector() {
    return GestureDetector(
      onTap: _pickImage,
      child: Container(
        height: 200,
        decoration: BoxDecoration(
          color: Theme.of(
            context,
          ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.5),
          ),
        ),
        child: _image != null
            ? ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.file(_image!, fit: BoxFit.cover),
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.add_a_photo,
                    size: 48,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Tirar foto do produto',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class BarcodeScannerScreen extends StatefulWidget {
  const BarcodeScannerScreen({super.key});

  @override
  State<BarcodeScannerScreen> createState() => _BarcodeScannerScreenState();
}

class _BarcodeScannerScreenState extends State<BarcodeScannerScreen>
    with WidgetsBindingObserver {
  final MobileScannerController controller = MobileScannerController(
    formats: [
      BarcodeFormat.ean13,
      BarcodeFormat.ean8,
      BarcodeFormat.upcA,
      BarcodeFormat.upcE,
    ],
    detectionSpeed: DetectionSpeed.normal,
  );

  bool _hasScanned = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!controller.value.isInitialized) return;

    switch (state) {
      case AppLifecycleState.resumed:
        controller.start();
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        controller.stop();
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Escanear Código'),
        actions: [
          IconButton(
            icon: const Icon(Icons.flash_on),
            onPressed: () => controller.toggleTorch(),
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: controller,
            onDetect: (capture) async {
              if (_hasScanned) return;
              final List<Barcode> barcodes = capture.barcodes;
              if (barcodes.isNotEmpty) {
                final String? code = barcodes.first.rawValue;
                if (code != null) {
                  setState(() => _hasScanned = true);
                  HapticFeedback.vibrate();
                  await controller.stop();
                  await Future.delayed(const Duration(milliseconds: 300));
                  if (context.mounted) {
                    Navigator.pop(context, code);
                  }
                }
              }
            },
          ),
          Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 250,
              height: 150,
              decoration: BoxDecoration(
                border: Border.all(
                  color: _hasScanned ? Colors.greenAccent : Colors.cyanAccent,
                  width: _hasScanned ? 3 : 2,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          if (_hasScanned)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  color: Colors.green.withValues(alpha: 0.4),
                  child: const Center(
                    child: Icon(
                      Icons.check_circle,
                      color: Colors.white,
                      size: 80,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class CurrencyInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (newValue.text.isEmpty) {
      return newValue.copyWith(text: '');
    }

    // Strip everything except digits
    String cleaned = newValue.text.replaceAll(RegExp(r'[^\d]'), '');
    if (cleaned.isEmpty) return newValue.copyWith(text: '');

    double value = double.parse(cleaned);
    final formatter = NumberFormat.simpleCurrency(locale: "pt_BR");
    String newText = formatter.format(value / 100);

    return newValue.copyWith(
      text: newText,
      selection: TextSelection.collapsed(offset: newText.length),
    );
  }
}
