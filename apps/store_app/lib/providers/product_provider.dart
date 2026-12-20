import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:shared/shared.dart';
import '../services/database_helper.dart';
import '../services/sync_service.dart';

class ProductProvider with ChangeNotifier {
  List<Product> _products = [];
  List<String> _categories = [];
  bool _isLoading = false;
  final int lowStockThreshold = 5; // Default threshold
  String _selectedCategory = 'Todos';

  List<String> get categories => ['Todos', ..._categories];

  List<Product> get products {
    if (_selectedCategory == 'Todos') return [..._products];
    return _products.where((p) => p.category == _selectedCategory).toList();
  }

  String get selectedCategory => _selectedCategory;

  void setCategory(String category) {
    _selectedCategory = category;
    notifyListeners();
  }

  bool get isLoading => _isLoading;

  List<Product> get lowStockProducts =>
      _products.where((p) => p.stockQuantity <= lowStockThreshold).toList();
  bool get hasLowStock => lowStockProducts.isNotEmpty;

  Future<void> fetchAndSetProducts() async {
    _isLoading = true;
    notifyListeners();

    // Fetch both products and categories
    final results = await Future.wait([
      DatabaseHelper.instance.getAllProducts(),
      DatabaseHelper.instance.getAllCategories(),
    ]);

    _products = results[0] as List<Product>;
    _categories = results[1] as List<String>;

    _isLoading = false;
    notifyListeners();
  }

  Future<void> addCategory(String name) async {
    try {
      await DatabaseHelper.instance.insertCategory(name);
      _categories.add(name);
      _categories.sort();
      notifyListeners();
      unawaited(SyncService.instance.syncDelta());
    } catch (e) {
      rethrow;
    }
  }

  Future<void> removeCategory(String name) async {
    await DatabaseHelper.instance.deleteCategory(name);
    _categories.remove(name);
    if (_selectedCategory == name) {
      _selectedCategory = 'Todos';
    }
    _products = await DatabaseHelper.instance.getAllProducts();
    notifyListeners();
    SyncService.instance.updatePendingCount();
    unawaited(SyncService.instance.syncDelta());
  }

  Future<void> renameCategory(String oldName, String newName) async {
    await DatabaseHelper.instance.updateCategory(oldName, newName);
    final index = _categories.indexOf(oldName);
    if (index != -1) {
      _categories[index] = newName;
      _categories.sort();
      if (_selectedCategory == oldName) {
        _selectedCategory = newName;
      }
      // Also update local product list to reflect change immediately without refetch
      for (var i = 0; i < _products.length; i++) {
        if (_products[i].category == oldName) {
          _products[i] = _products[i].copyWith(category: newName);
        }
      }
      notifyListeners();
      SyncService.instance.updatePendingCount();
      unawaited(SyncService.instance.syncDelta());
    }
  }

  Future<void> addProduct(Product product) async {
    final normalized = product.copyWith(
      barcode: DatabaseHelper.normalizeBarcode(product.barcode),
    );
    final id = await DatabaseHelper.instance.insertProduct(normalized);
    final newProduct = normalized.copyWith(id: id);
    _products.add(newProduct);
    notifyListeners();
    SyncService.instance.updatePendingCount();
    unawaited(SyncService.instance.syncDelta());
  }

  Future<void> updateProduct(Product product) async {
    final normalized = product.copyWith(
      barcode: DatabaseHelper.normalizeBarcode(product.barcode),
    );
    await DatabaseHelper.instance.updateProduct(normalized);
    final index = _products.indexWhere((p) => p.id == normalized.id);
    if (index != -1) {
      _products[index] = normalized;
    } else {
      _products.add(normalized);
    }
    notifyListeners();
    SyncService.instance.updatePendingCount();
    unawaited(SyncService.instance.syncDelta());
  }

  Future<void> deleteProduct(int id) async {
    await DatabaseHelper.instance.deleteProduct(id);
    _products.removeWhere((p) => p.id == id);
    notifyListeners();
    SyncService.instance.updatePendingCount();
    unawaited(SyncService.instance.syncDelta());
  }

  Future<Product?> findByBarcode(
    String barcode, {
    bool checkRemote = false,
  }) async {
    final normalized = DatabaseHelper.normalizeBarcode(barcode);
    if (normalized == null) return null;

    // 1. Check local in-memory list for speed
    for (final p in _products) {
      if (DatabaseHelper.normalizeBarcode(p.barcode) == normalized) {
        return p;
      }
    }

    // 2. Check local SQLite database
    final local = await DatabaseHelper.instance.getProductByBarcode(normalized);
    if (local != null) return local;

    // 3. Optionally check Supabase directly to catch items created on another device
    if (checkRemote) {
      final remote = await SyncService.instance.findRemoteProductByBarcode(
        normalized,
      );
      if (remote != null) {
        _products = await DatabaseHelper.instance.getAllProducts();
        notifyListeners();
        return remote;
      }
    }

    return null;
  }
}
