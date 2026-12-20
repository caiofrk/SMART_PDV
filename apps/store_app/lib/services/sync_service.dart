import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared/shared.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'database_helper.dart';

class SyncResult {
  final bool success;
  final int pushedProducts;
  final int pulledProducts;
  final int deletedProducts;
  final int pushedSales;
  final int syncedCategories;
  final bool localDataChanged;
  final String? errorMessage;

  const SyncResult({
    required this.success,
    this.pushedProducts = 0,
    this.pulledProducts = 0,
    this.deletedProducts = 0,
    this.pushedSales = 0,
    this.syncedCategories = 0,
    this.localDataChanged = false,
    this.errorMessage,
  });

  String get summaryMessage {
    if (!success) {
      return errorMessage ?? 'Falha ao sincronizar com a nuvem.';
    }
    final parts = <String>[];
    if (pushedProducts > 0) parts.add('$pushedProducts prod. enviados');
    if (pulledProducts > 0) parts.add('$pulledProducts prod. recebidos');
    if (deletedProducts > 0) parts.add('$deletedProducts removidos');
    if (pushedSales > 0) parts.add('$pushedSales vendas enviadas');
    if (syncedCategories > 0) parts.add('$syncedCategories categorias');
    if (parts.isEmpty) {
      return 'Tudo já está sincronizado com o Supabase!';
    }
    return 'Sincronizado: ${parts.join(', ')}.';
  }
}

class SyncService {
  static final SyncService instance = SyncService._init();
  Timer? _periodicTimer;
  final ValueNotifier<bool> isSyncing = ValueNotifier<bool>(false);
  final ValueNotifier<int> pendingCount = ValueNotifier<int>(0);
  final ValueNotifier<String?> lastError = ValueNotifier<String?>(null);
  final ValueNotifier<DateTime?> lastSyncedAt = ValueNotifier<DateTime?>(null);
  VoidCallback? onDataPulled;
  bool _resyncRequested = false;

  SyncService._init();

  void startPeriodicSync({
    Duration interval = const Duration(minutes: 5),
    bool syncImmediately = true,
  }) {
    _periodicTimer?.cancel();
    updatePendingCount();
    if (syncImmediately) {
      unawaited(syncDelta());
    }
    _periodicTimer = Timer.periodic(interval, (_) => syncDelta());
  }

  void stopPeriodicSync() {
    _periodicTimer?.cancel();
    _periodicTimer = null;
  }

  Future<void> updatePendingCount() async {
    try {
      final count = await DatabaseHelper.instance.getPendingSyncCount();
      pendingCount.value = count;
    } catch (e) {
      debugPrint('Failed to update pending sync count: $e');
    }
  }

  String _formatError(Object error) {
    if (error is PostgrestException) {
      if (error.code == 'PGRST205' || error.code == '42P01') {
        return 'Tabelas não encontradas no Supabase. Execute supabase_schema_and_rls.sql no SQL Editor.';
      }
      if (error.code == '42501') {
        return 'Permissão negada pelo Supabase (RLS). Faça login novamente.';
      }
      return 'Erro Supabase (${error.code ?? 'API'}): ${error.message}';
    }
    return 'Erro ao sincronizar: $error';
  }

  String? _remoteImageUrl(dynamic imagePath) {
    final value = imagePath?.toString().trim();
    if (value == null || value.isEmpty) return null;
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return value;
    }
    // Local file paths are device-specific and cannot be loaded by other apps/devices
    return null;
  }

  Future<Product?> findRemoteProductByBarcode(String barcode) async {
    final normalized = DatabaseHelper.normalizeBarcode(barcode);
    if (normalized == null) return null;

    try {
      final client = Supabase.instance.client;
      if (client.auth.currentSession == null) return null;

      final remote = await client
          .from('products')
          .select()
          .eq('barcode', normalized)
          .maybeSingle();
      if (remote == null) return null;

      await DatabaseHelper.instance.upsertRemoteProduct(remote);
      return await DatabaseHelper.instance.getProductByBarcode(normalized);
    } catch (e) {
      debugPrint('Remote barcode lookup failed (offline or error): $e');
      return null;
    }
  }

  Future<SyncResult> syncDelta() async {
    if (isSyncing.value) {
      _resyncRequested = true;
      return const SyncResult(
        success: false,
        errorMessage: 'Sincronização já está em andamento.',
      );
    }

    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) {
      const msg = 'Sessão Supabase não encontrada. Faça login para sincronizar.';
      lastError.value = msg;
      return const SyncResult(success: false, errorMessage: msg);
    }

    isSyncing.value = true;
    int pushedProducts = 0;
    int pulledProducts = 0;
    int deletedProducts = 0;
    int pushedSales = 0;
    int syncedCategories = 0;
    bool localDataChanged = false;
    final errors = <String>[];

    try {
      // 1. Sync Categories (deletes -> push local -> pull remote)
      try {
        final deletedCats = await DatabaseHelper.instance
            .getPendingCategoryDeletes();
        if (deletedCats.isNotEmpty) {
          final cleared = <String>[];
          for (final catName in deletedCats) {
            await client.from('categories').delete().eq('name', catName);
            cleared.add(catName);
          }
          await DatabaseHelper.instance.clearPendingCategoryDeletes(cleared);
        }

        final localCategories = await DatabaseHelper.instance
            .getAllCategories();
        if (localCategories.isNotEmpty) {
          await client
              .from('categories')
              .upsert(
                localCategories.map((name) => {'name': name}).toList(),
                onConflict: 'name',
                ignoreDuplicates: true,
              );
        }

        final remoteCategories = await client
            .from('categories')
            .select('name')
            .order('name', ascending: true);
        for (final row in remoteCategories) {
          final name = row['name']?.toString().trim();
          if (name != null && name.isNotEmpty) {
            final inserted = await DatabaseHelper.instance.upsertRemoteCategory(
              name,
            );
            if (inserted) {
              syncedCategories++;
              localDataChanged = true;
            }
          }
        }
      } catch (e) {
        final msg = _formatError(e);
        debugPrint('Error syncing categories: $e');
        errors.add(msg);
      }

      // If schema tables are missing, stop early instead of repeating the same error
      if (errors.any((e) => e.contains('Tabelas não encontradas'))) {
        lastError.value = errors.first;
        return SyncResult(success: false, errorMessage: errors.first);
      }

      // 2. Propagate Pending Product Deletions
      final pendingDeletes = await DatabaseHelper.instance
          .getPendingProductDeletes();
      if (pendingDeletes.isNotEmpty) {
        final clearedDeletes = <int>[];
        for (final remoteId in pendingDeletes) {
          try {
            await client.from('products').delete().eq('id', remoteId);
            clearedDeletes.add(remoteId);
            deletedProducts++;
          } catch (e) {
            debugPrint('Error deleting remote product $remoteId: $e');
            errors.add(_formatError(e));
          }
        }
        if (clearedDeletes.isNotEmpty) {
          await DatabaseHelper.instance.clearPendingProductDeletes(
            clearedDeletes,
          );
        }
      }

      // 3. Push Pending Local Products
      final pendingProducts = await DatabaseHelper.instance
          .getPendingProducts();
      for (final row in pendingProducts) {
        try {
          final localId = (row['id'] as num).toInt();
          final existingRemoteId = (row['remote_id'] as num?)?.toInt();
          final barcode = DatabaseHelper.normalizeBarcode(
            row['barcode']?.toString(),
          );

          final Map<String, dynamic> supabaseData = {
            'name': row['name'],
            'barcode': barcode,
            'price': row['price'] ?? 0.0,
            'cost': row['cost'] ?? 0.0,
            'expenses': row['expenses'] ?? 0.0,
            'taxes': row['taxes'] ?? 0.0,
            'margin': row['margin'] ?? 0.0,
            'stock_quantity': row['stockQuantity'] ?? 0,
            'category': row['category'],
            'last_updated':
                row['last_updated'] ?? DateTime.now().toUtc().toIso8601String(),
          };

          final remoteImage = _remoteImageUrl(row['imagePath']);
          if (remoteImage != null) {
            supabaseData['image_path'] = remoteImage;
          }

          int? resolvedRemoteId;

          Future<int?> upsertByBarcode() async {
            if (barcode == null) return null;
            final existing = await client
                .from('products')
                .select('id')
                .eq('barcode', barcode)
                .maybeSingle();
            if (existing == null) return null;
            final existingId = (existing['id'] as num).toInt();
            await client
                .from('products')
                .update(supabaseData)
                .eq('id', existingId);
            return existingId;
          }

          if (existingRemoteId != null) {
            try {
              final updated = await client
                  .from('products')
                  .update(supabaseData)
                  .eq('id', existingRemoteId)
                  .select('id')
                  .maybeSingle();
              if (updated != null) {
                resolvedRemoteId = (updated['id'] as num).toInt();
              }
            } on PostgrestException catch (pgErr) {
              if (pgErr.code == '23505' && barcode != null) {
                resolvedRemoteId = await upsertByBarcode();
              } else {
                rethrow;
              }
            }
          }

          if (resolvedRemoteId == null && barcode != null) {
            resolvedRemoteId = await upsertByBarcode();
          }

          if (resolvedRemoteId == null) {
            try {
              final inserted = await client
                  .from('products')
                  .insert(supabaseData)
                  .select('id')
                  .single();
              resolvedRemoteId = (inserted['id'] as num).toInt();
            } on PostgrestException catch (pgErr) {
              // Recover cleanly if another device inserted the same barcode concurrently
              if (pgErr.code == '23505' && barcode != null) {
                resolvedRemoteId = await upsertByBarcode();
              }
              if (resolvedRemoteId == null) {
                rethrow;
              }
            }
          }

          await DatabaseHelper.instance.markProductSynced(
            localId,
            resolvedRemoteId,
          );
          pushedProducts++;
        } catch (itemErr) {
          debugPrint('Error syncing product ${row['id']}: $itemErr');
          errors.add(_formatError(itemErr));
        }
      }

      // 4. Pull Remote Products into Local SQLite
      try {
        final remoteProducts = await client
            .from('products')
            .select()
            .order('name', ascending: true);
        for (final remote in remoteProducts) {
          final changed = await DatabaseHelper.instance.upsertRemoteProduct(
            remote,
          );
          if (changed) {
            pulledProducts++;
            localDataChanged = true;
          }
        }
      } catch (e) {
        debugPrint('Error pulling products from Supabase: $e');
        errors.add(_formatError(e));
      }

      // 5. Push Pending Sales (after products so remoteProductId is populated)
      final pendingSales = await DatabaseHelper.instance.getPendingSales();
      if (pendingSales.isNotEmpty) {
        final List<int> syncedSaleIds = [];

        for (final item in pendingSales) {
          try {
            final saleRow = item['sale'] as Map<String, dynamic>;
            final itemsRows = item['items'] as List<Map<String, dynamic>>;

            final insertedSale = await client
                .from('sales')
                .insert({
                  'total_amount': saleRow['totalAmount'],
                  'timestamp': saleRow['timestamp'],
                })
                .select('id')
                .single();

            final remoteSaleId = insertedSale['id'];

            if (itemsRows.isNotEmpty) {
              final remoteItems = itemsRows
                  .map(
                    (si) => {
                      'sale_id': remoteSaleId,
                      'product_id': (si['remoteProductId'] as num?)?.toInt(),
                      'product_name': si['productName'] ?? 'Item',
                      'quantity': si['quantity'],
                      'price_at_sale': si['priceAtSale'],
                    },
                  )
                  .toList();

              await client.from('sale_items').insert(remoteItems);
            }

            syncedSaleIds.add((saleRow['id'] as num).toInt());
            pushedSales++;
          } catch (saleErr) {
            debugPrint('Error syncing sale: $saleErr');
            errors.add(_formatError(saleErr));
          }
        }

        if (syncedSaleIds.isNotEmpty) {
          await DatabaseHelper.instance.markSalesSynced(syncedSaleIds);
        }
      }

      if (localDataChanged) {
        onDataPulled?.call();
      }

      final success = errors.isEmpty;
      if (success) {
        lastError.value = null;
        lastSyncedAt.value = DateTime.now();
      } else {
        lastError.value = errors.first;
      }

      return SyncResult(
        success: success,
        pushedProducts: pushedProducts,
        pulledProducts: pulledProducts,
        deletedProducts: deletedProducts,
        pushedSales: pushedSales,
        syncedCategories: syncedCategories,
        localDataChanged: localDataChanged,
        errorMessage: errors.isEmpty ? null : errors.first,
      );
    } catch (e) {
      final msg = _formatError(e);
      debugPrint('Sync failed (will retry next interval): $e');
      lastError.value = msg;
      return SyncResult(success: false, errorMessage: msg);
    } finally {
      isSyncing.value = false;
      await updatePendingCount();
      if (_resyncRequested) {
        _resyncRequested = false;
        unawaited(syncDelta());
      }
    }
  }
}
