import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import 'package:shared/shared.dart';
import '../models/sale.dart';

class DuplicateBarcodeException implements Exception {
  final Product existingProduct;
  const DuplicateBarcodeException(this.existingProduct);

  @override
  String toString() =>
      'Já existe um produto cadastrado com o código de barras "${existingProduct.barcode}": ${existingProduct.name}.';
}

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static Database? _database;

  DatabaseHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('pos_system.db');
    return _database!;
  }

  Future<String> getDatabaseFilePath() async {
    final dbPath = await getDatabasesPath();
    return join(dbPath, 'pos_system.db');
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);

    return await openDatabase(
      path,
      version: 5,
      onCreate: _createDB,
      onUpgrade: _onUpgrade,
    );
  }

  static String? normalizeBarcode(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  Future _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE categories (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL UNIQUE
        )
      ''');
    }
    if (oldVersion < 3) {
      await db.execute('ALTER TABLE products ADD COLUMN last_updated TEXT');
      await db.execute(
        'ALTER TABLE products ADD COLUMN sync_status TEXT DEFAULT "pending"',
      );
      await db.execute(
        'ALTER TABLE sales ADD COLUMN sync_status TEXT DEFAULT "pending"',
      );
    }
    if (oldVersion < 4) {
      await db.execute(
        'ALTER TABLE products ADD COLUMN cost REAL NOT NULL DEFAULT 0.0',
      );
      await db.execute(
        'ALTER TABLE products ADD COLUMN expenses REAL NOT NULL DEFAULT 0.0',
      );
      await db.execute(
        'ALTER TABLE products ADD COLUMN taxes REAL NOT NULL DEFAULT 0.0',
      );
      await db.execute(
        'ALTER TABLE products ADD COLUMN margin REAL NOT NULL DEFAULT 0.0',
      );
      await db.execute('ALTER TABLE products ADD COLUMN remote_id INTEGER');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS deleted_products (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          remote_id INTEGER NOT NULL UNIQUE,
          deleted_at TEXT NOT NULL
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS deleted_categories (
          name TEXT PRIMARY KEY
        )
      ''');
    }
    if (oldVersion < 5) {
      // Normalize existing barcodes (trim whitespace, turn empty strings into NULL)
      await db.execute('''
        UPDATE products
        SET barcode = NULLIF(TRIM(barcode), '')
        WHERE barcode IS NOT NULL
      ''');

      // Deduplicate any existing duplicate barcodes before adding the unique index,
      // keeping the row with remote_id (or highest id) and repointing sale_items.
      final dupBarcodes = await db.rawQuery('''
        SELECT barcode
        FROM products
        WHERE barcode IS NOT NULL AND TRIM(barcode) <> ''
        GROUP BY barcode
        HAVING COUNT(*) > 1
      ''');
      for (final dup in dupBarcodes) {
        final code = dup['barcode'] as String;
        final rows = await db.query(
          'products',
          where: 'barcode = ?',
          whereArgs: [code],
          orderBy:
              'CASE WHEN remote_id IS NOT NULL THEN 0 ELSE 1 END ASC, last_updated DESC, id DESC',
        );
        if (rows.length > 1) {
          final keepId = (rows.first['id'] as num).toInt();
          for (var i = 1; i < rows.length; i++) {
            final dropId = (rows[i]['id'] as num).toInt();
            await db.update(
              'sale_items',
              {'productId': keepId},
              where: 'productId = ?',
              whereArgs: [dropId],
            );
            await db.delete('products', where: 'id = ?', whereArgs: [dropId]);
          }
        }
      }

      await db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS idx_products_barcode_unique
        ON products (barcode)
        WHERE barcode IS NOT NULL AND TRIM(barcode) <> ''
      ''');
    }
  }

  Future _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE products (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        barcode TEXT,
        price REAL NOT NULL,
        cost REAL NOT NULL DEFAULT 0.0,
        expenses REAL NOT NULL DEFAULT 0.0,
        taxes REAL NOT NULL DEFAULT 0.0,
        margin REAL NOT NULL DEFAULT 0.0,
        stockQuantity INTEGER NOT NULL,
        imagePath TEXT,
        category TEXT,
        last_updated TEXT,
        sync_status TEXT DEFAULT 'pending',
        remote_id INTEGER
      )
    ''');

    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_products_barcode_unique
      ON products (barcode)
      WHERE barcode IS NOT NULL AND TRIM(barcode) <> ''
    ''');

    await db.execute('''
      CREATE TABLE deleted_products (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        remote_id INTEGER NOT NULL UNIQUE,
        deleted_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE deleted_categories (
        name TEXT PRIMARY KEY
      )
    ''');

    await db.execute('''
      CREATE TABLE categories (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE
      )
    ''');

    await db.execute('''
      CREATE TABLE sales (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        totalAmount REAL NOT NULL,
        timestamp TEXT NOT NULL,
        sync_status TEXT DEFAULT 'pending'
      )
    ''');

    await db.execute('''
      CREATE TABLE sale_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        saleId INTEGER NOT NULL,
        productId INTEGER NOT NULL,
        quantity INTEGER NOT NULL,
        priceAtSale REAL NOT NULL,
        FOREIGN KEY (saleId) REFERENCES sales (id),
        FOREIGN KEY (productId) REFERENCES products (id)
      )
    ''');
    await db.execute('''
      CREATE TABLE users (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT NOT NULL UNIQUE,
        password TEXT NOT NULL,
        role TEXT NOT NULL
      )
    ''');

    // Create a default admin user
    await db.insert('users', {
      'username': 'admin',
      'password': hashPassword('admin'),
      'role': 'admin',
    });
  }

  String hashPassword(String password) {
    final bytes = utf8.encode(password);
    return sha256.convert(bytes).toString();
  }

  // Product methods
  Future<int> insertProduct(Product product) async {
    final db = await instance.database;
    final normalizedBarcode = normalizeBarcode(product.barcode);
    return await db.transaction((txn) async {
      if (normalizedBarcode != null) {
        final existing = await txn.query(
          'products',
          where: 'barcode = ?',
          whereArgs: [normalizedBarcode],
          limit: 1,
        );
        if (existing.isNotEmpty) {
          throw DuplicateBarcodeException(Product.fromMap(existing.first));
        }
      }
      final map = product.toMap();
      map['barcode'] = normalizedBarcode;
      map['last_updated'] = DateTime.now().toUtc().toIso8601String();
      map['sync_status'] = 'pending';
      return await txn.insert('products', map);
    });
  }

  Future<List<Product>> getAllProducts() async {
    final db = await instance.database;
    final result = await db.query('products');
    return result.map((json) => Product.fromMap(json)).toList();
  }

  Future<Product?> getProductByBarcode(String barcode) async {
    final normalized = normalizeBarcode(barcode);
    if (normalized == null) return null;
    final db = await instance.database;
    final maps = await db.query(
      'products',
      where: 'barcode = ?',
      whereArgs: [normalized],
      limit: 1,
    );

    if (maps.isNotEmpty) {
      return Product.fromMap(maps.first);
    } else {
      return null;
    }
  }

  Future<int> updateProduct(Product product) async {
    final db = await instance.database;
    final normalizedBarcode = normalizeBarcode(product.barcode);
    return await db.transaction((txn) async {
      if (normalizedBarcode != null) {
        final existing = await txn.query(
          'products',
          where: 'barcode = ? AND id != ?',
          whereArgs: [normalizedBarcode, product.id ?? -1],
          limit: 1,
        );
        if (existing.isNotEmpty) {
          throw DuplicateBarcodeException(Product.fromMap(existing.first));
        }
      }
      final map = product.toMap();
      map['barcode'] = normalizedBarcode;
      map['last_updated'] = DateTime.now().toUtc().toIso8601String();
      map['sync_status'] = 'pending';
      return await txn.update(
        'products',
        map,
        where: 'id = ?',
        whereArgs: [product.id],
      );
    });
  }

  Future<int> deleteProduct(int id) async {
    final db = await instance.database;
    return await db.transaction((txn) async {
      final rows = await txn.query(
        'products',
        columns: ['remote_id'],
        where: 'id = ?',
        whereArgs: [id],
      );
      if (rows.isNotEmpty && rows.first['remote_id'] != null) {
        await txn.insert(
          'deleted_products',
          {
            'remote_id': rows.first['remote_id'],
            'deleted_at': DateTime.now().toUtc().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      return await txn.delete('products', where: 'id = ?', whereArgs: [id]);
    });
  }

  // Sales methods
  Future<int> createSale(Sale sale) async {
    final db = await instance.database;
    return await db.transaction((txn) async {
      // 1. Insert Sale with pending sync status
      final saleMap = sale.toMap();
      saleMap['sync_status'] = 'pending';
      final saleId = await txn.insert('sales', saleMap);

      // 2. Insert Sale Items and update stock
      for (var item in sale.items) {
        await txn.insert('sale_items', item.toMap(saleId));

        // Update product stock and mark as pending sync for cloud reflection
        await txn.execute(
          'UPDATE products SET stockQuantity = stockQuantity - ?, last_updated = ?, sync_status = "pending" WHERE id = ?',
          [item.quantity, DateTime.now().toUtc().toIso8601String(), item.productId],
        );
      }
      return saleId;
    });
  }

  // Sync pipeline queries
  Future<List<Map<String, dynamic>>> getPendingProducts() async {
    final db = await instance.database;
    return await db.query(
      'products',
      where: 'sync_status = ?',
      whereArgs: ['pending'],
    );
  }

  Future<void> markProductSynced(int localId, int remoteId) async {
    final db = await instance.database;
    await db.update(
      'products',
      {'sync_status': 'synced', 'remote_id': remoteId},
      where: 'id = ?',
      whereArgs: [localId],
    );
  }

  Future<void> markProductsSynced(List<int> ids) async {
    if (ids.isEmpty) return;
    final db = await instance.database;
    final placeholders = List.filled(ids.length, '?').join(',');
    await db.execute(
      'UPDATE products SET sync_status = "synced" WHERE id IN ($placeholders)',
      ids,
    );
  }

  Future<List<int>> getPendingProductDeletes() async {
    final db = await instance.database;
    final rows = await db.query('deleted_products', columns: ['remote_id']);
    return rows.map((r) => (r['remote_id'] as num).toInt()).toList();
  }

  Future<void> clearPendingProductDeletes(List<int> remoteIds) async {
    if (remoteIds.isEmpty) return;
    final db = await instance.database;
    final placeholders = List.filled(remoteIds.length, '?').join(',');
    await db.execute(
      'DELETE FROM deleted_products WHERE remote_id IN ($placeholders)',
      remoteIds,
    );
  }

  Future<List<String>> getPendingCategoryDeletes() async {
    final db = await instance.database;
    final rows = await db.query('deleted_categories', columns: ['name']);
    return rows.map((r) => r['name'].toString()).toList();
  }

  Future<void> clearPendingCategoryDeletes(List<String> names) async {
    if (names.isEmpty) return;
    final db = await instance.database;
    final placeholders = List.filled(names.length, '?').join(',');
    await db.execute(
      'DELETE FROM deleted_categories WHERE name IN ($placeholders)',
      names,
    );
  }

  Future<bool> upsertRemoteCategory(String name) async {
    final db = await instance.database;
    final deleted = await db.query(
      'deleted_categories',
      where: 'name = ?',
      whereArgs: [name],
    );
    if (deleted.isNotEmpty) return false;
    final inserted = await db.insert(
      'categories',
      {'name': name},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    return inserted > 0;
  }

  Future<bool> upsertRemoteProduct(Map<String, dynamic> remote) async {
    final db = await instance.database;
    final remoteId = (remote['id'] as num?)?.toInt();
    if (remoteId == null) return false;

    // Do not re-insert a product that is queued for local deletion
    final pendingDelete = await db.query(
      'deleted_products',
      where: 'remote_id = ?',
      whereArgs: [remoteId],
    );
    if (pendingDelete.isNotEmpty) return false;

    double toDouble(dynamic v) {
      if (v == null) return 0.0;
      if (v is num) return v.toDouble();
      return double.tryParse(v.toString()) ?? 0.0;
    }

    final barcode = normalizeBarcode(remote['barcode']?.toString());
    final remoteLastUpdated =
        remote['last_updated']?.toString() ?? DateTime.now().toUtc().toIso8601String();

    final localValues = <String, dynamic>{
      'name': remote['name']?.toString() ?? '',
      'barcode': barcode,
      'price': toDouble(remote['price']),
      'cost': toDouble(remote['cost']),
      'expenses': toDouble(remote['expenses']),
      'taxes': toDouble(remote['taxes']),
      'margin': toDouble(remote['margin']),
      'stockQuantity': (remote['stock_quantity'] as num?)?.toInt() ?? 0,
      'imagePath': remote['image_path']?.toString(),
      'category': remote['category']?.toString(),
      'last_updated': remoteLastUpdated,
      'sync_status': 'synced',
      'remote_id': remoteId,
    };

    // Find existing local product by remote_id first, then by barcode
    List<Map<String, dynamic>> existing = await db.query(
      'products',
      where: 'remote_id = ?',
      whereArgs: [remoteId],
      limit: 1,
    );

    if (existing.isEmpty && barcode != null && barcode.isNotEmpty) {
      existing = await db.query(
        'products',
        where: 'barcode = ?',
        whereArgs: [barcode],
        limit: 1,
      );
    }

    if (existing.isEmpty) {
      await db.insert('products', localValues);
      return true;
    }

    final localRow = existing.first;
    final localId = localRow['id'] as int;
    if (localRow['sync_status'] == 'pending') {
      // Preserve unsynced local edits, just link remote_id if missing
      if (localRow['remote_id'] == null) {
        await db.update(
          'products',
          {'remote_id': remoteId},
          where: 'id = ?',
          whereArgs: [localId],
        );
      }
      return false;
    }

    // Preserve local image path if remote has no image path
    if ((localValues['imagePath'] == null ||
            localValues['imagePath'].toString().isEmpty) &&
        localRow['imagePath'] != null) {
      localValues['imagePath'] = localRow['imagePath'];
    }

    final localUpdated = DateTime.tryParse(localRow['last_updated']?.toString() ?? '');
    final remoteUpdated = DateTime.tryParse(remoteLastUpdated);
    final isNewerOrMissing = localUpdated == null ||
        remoteUpdated == null ||
        remoteUpdated.isAfter(localUpdated) ||
        localRow['remote_id'] == null ||
        localRow['stockQuantity'] != localValues['stockQuantity'] ||
        localRow['price'] != localValues['price'] ||
        localRow['name'] != localValues['name'] ||
        localRow['category'] != localValues['category'];

    if (isNewerOrMissing) {
      await db.update(
        'products',
        localValues,
        where: 'id = ?',
        whereArgs: [localId],
      );
      return true;
    }
    return false;
  }

  Future<List<Map<String, dynamic>>> getPendingSales() async {
    final db = await instance.database;
    final salesResult = await db.query(
      'sales',
      where: 'sync_status = ?',
      whereArgs: ['pending'],
    );

    List<Map<String, dynamic>> fullSales = [];
    for (var sale in salesResult) {
      final saleId = sale['id'] as int;
      final items = await db.rawQuery(
        '''
        SELECT si.*, p.name AS productName, p.remote_id AS remoteProductId
        FROM sale_items si
        LEFT JOIN products p ON si.productId = p.id
        WHERE si.saleId = ?
      ''',
        [saleId],
      );
      fullSales.add({
        'sale': sale,
        'items': items,
      });
    }
    return fullSales;
  }

  Future<void> markSalesSynced(List<int> ids) async {
    if (ids.isEmpty) return;
    final db = await instance.database;
    final placeholders = List.filled(ids.length, '?').join(',');
    await db.execute(
      'UPDATE sales SET sync_status = "synced" WHERE id IN ($placeholders)',
      ids,
    );
  }

  Future<int> getPendingSyncCount() async {
    final db = await instance.database;
    final pendingProducts = Sqflite.firstIntValue(
      await db.rawQuery(
        'SELECT COUNT(*) FROM products WHERE sync_status = "pending"',
      ),
    ) ?? 0;
    final pendingSales = Sqflite.firstIntValue(
      await db.rawQuery(
        'SELECT COUNT(*) FROM sales WHERE sync_status = "pending"',
      ),
    ) ?? 0;
    final pendingDeletes = Sqflite.firstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM deleted_products'),
    ) ?? 0;
    return pendingProducts + pendingSales + pendingDeletes;
  }

  Future<List<Sale>> getSalesHistory() async {
    final db = await instance.database;
    final result = await db.query('sales', orderBy: 'timestamp DESC');

    List<Sale> sales = [];
    for (var row in result) {
      final saleId = row['id'] as int;
      final itemsResult = await db.rawQuery(
        '''
        SELECT si.*, p.name as productName 
        FROM sale_items si
        JOIN products p ON si.productId = p.id
        WHERE si.saleId = ?
      ''',
        [saleId],
      );

      final items = itemsResult.map((i) => SaleItem.fromMap(i)).toList();
      sales.add(Sale.fromMap(row, items: items));
    }
    return sales;
  }

  // User methods
  Future<User?> login(String username, String password) async {
    final db = await instance.database;
    final hashedPassword = hashPassword(password);

    final maps = await db.query(
      'users',
      where: 'username = ? AND (password = ? OR password = ?)',
      whereArgs: [
        username,
        hashedPassword,
        password,
      ], // Legacy support for plain text admin until re-registered
    );

    if (maps.isNotEmpty) {
      return User.fromMap(maps.first);
    }
    return null;
  }

  Future<User?> getUserById(int id) async {
    final db = await instance.database;
    final maps = await db.query('users', where: 'id = ?', whereArgs: [id]);

    if (maps.isNotEmpty) {
      return User.fromMap(maps.first);
    }
    return null;
  }

  Future<int> registerUser(User user) async {
    final db = await instance.database;
    final newUser = User(
      username: user.username,
      password: hashPassword(user.password),
      role: user.role,
    );
    return await db.insert('users', newUser.toMap());
  }

  Future<int> updateUserPassword(int userId, String newPassword) async {
    final db = await instance.database;
    final hashedPassword = hashPassword(newPassword);
    return await db.update(
      'users',
      {'password': hashedPassword},
      where: 'id = ?',
      whereArgs: [userId],
    );
  }

  // Category methods
  Future<List<String>> getAllCategories() async {
    final db = await instance.database;
    final result = await db.query('categories', orderBy: 'name ASC');
    return result.map((json) => json['name'] as String).toList();
  }

  Future<int> insertCategory(String name) async {
    final db = await instance.database;
    await db.delete(
      'deleted_categories',
      where: 'name = ?',
      whereArgs: [name],
    );
    return await db.insert('categories', {'name': name});
  }

  Future<int> deleteCategory(String name) async {
    final db = await instance.database;
    final now = DateTime.now().toUtc().toIso8601String();
    // 1. Clear category on products that used it and mark pending sync
    await db.update(
      'products',
      {'category': null, 'last_updated': now, 'sync_status': 'pending'},
      where: 'category = ?',
      whereArgs: [name],
    );
    // 2. Queue remote category deletion
    await db.insert(
      'deleted_categories',
      {'name': name},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    // 3. Delete the category locally
    return await db.delete('categories', where: 'name = ?', whereArgs: [name]);
  }

  Future<void> updateCategory(String oldName, String newName) async {
    final db = await instance.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      // 1. Update categories table
      await txn.update(
        'categories',
        {'name': newName},
        where: 'name = ?',
        whereArgs: [oldName],
      );
      await txn.delete(
        'deleted_categories',
        where: 'name = ?',
        whereArgs: [newName],
      );
      await txn.insert(
        'deleted_categories',
        {'name': oldName},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      // 2. Update products table and mark pending sync
      await txn.update(
        'products',
        {'category': newName, 'last_updated': now, 'sync_status': 'pending'},
        where: 'category = ?',
        whereArgs: [oldName],
      );
    });
  }

  Future close() async {
    final db = await instance.database;
    db.close();
  }
}
