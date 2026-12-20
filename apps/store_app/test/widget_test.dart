import 'package:flutter_test/flutter_test.dart';
import 'package:pdv_jl_tabacaria/services/database_helper.dart';
import 'package:shared/shared.dart';

void main() {
  test('Product model serialization and deserialization', () {
    final product = Product(
      id: 1,
      name: 'cigarro',
      barcode: '123456',
      price: 10.0,
      stockQuantity: 10,
      category: 'Outros',
    );

    final map = product.toMap();
    expect(map['price'], 10.0);
    expect(map['name'], 'cigarro');

    final reconstructed = Product.fromMap(map);
    expect(reconstructed.price, 10.0);
    expect(reconstructed.name, 'cigarro');
    expect(reconstructed.stockQuantity, 10);
  });

  test('normalizeBarcode trims whitespace and turns blanks into null', () {
    expect(DatabaseHelper.normalizeBarcode(null), isNull);
    expect(DatabaseHelper.normalizeBarcode(''), isNull);
    expect(DatabaseHelper.normalizeBarcode('   '), isNull);
    expect(DatabaseHelper.normalizeBarcode('  7891234567890  '), '7891234567890');
  });

  test('DuplicateBarcodeException exposes existing product details', () {
    final existing = Product(
      id: 42,
      name: 'Essência Menta',
      barcode: '7890001112223',
      price: 15.0,
      stockQuantity: 8,
    );
    final err = DuplicateBarcodeException(existing);
    expect(err.existingProduct.id, 42);
    expect(err.toString(), contains('7890001112223'));
    expect(err.toString(), contains('Essência Menta'));
  });
}
