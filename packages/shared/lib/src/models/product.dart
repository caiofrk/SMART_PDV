class Product {
  final int? id;
  final String name;
  final String? barcode;
  final double price; // selling price
  final double cost; // internal cost
  final double expenses; // additional expenses
  final double taxes; // taxes applied
  final double margin; // desired profit margin
  final int stockQuantity;
  final String? imagePath;
  final String? category;

  Product({
    this.id,
    required this.name,
    this.barcode,
    required this.price,
    this.cost = 0.0,
    this.expenses = 0.0,
    this.taxes = 0.0,
    this.margin = 0.0,
    required this.stockQuantity,
    this.imagePath,
    this.category,
  });

  double get totalCost => cost + expenses + taxes;
  double get profit => price - totalCost;
  double get marginPercentage => totalCost > 0 ? (profit / totalCost) * 100 : 0.0;

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'barcode': barcode,
      'price': price,
      'stockQuantity': stockQuantity,
      'imagePath': imagePath,
      'category': category,
      'cost': cost,
      'expenses': expenses,
      'taxes': taxes,
      'margin': margin,
    };
  }

  factory Product.fromMap(Map<String, dynamic> map) {
    double parseDouble(dynamic value) {
      if (value == null) return 0.0;
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value) ?? 0.0;
      return 0.0;
    }

    int parsedStock = 0;
    final stockVal = map['stockQuantity'] ?? map['stock_quantity'];
    if (stockVal != null) {
      if (stockVal is num) {
        parsedStock = stockVal.toInt();
      } else if (stockVal is String) {
        parsedStock = int.tryParse(stockVal) ?? 0;
      }
    }

    final imageVal = map['imagePath'] ?? map['image_path'];

    return Product(
      id: map['id'] != null ? int.tryParse(map['id'].toString()) : null,
      name: map['name']?.toString() ?? '',
      barcode: map['barcode']?.toString(),
      price: parseDouble(map['price']),
      cost: parseDouble(map['cost']),
      expenses: parseDouble(map['expenses']),
      taxes: parseDouble(map['taxes']),
      margin: parseDouble(map['margin']),
      stockQuantity: parsedStock,
      imagePath: imageVal?.toString(),
      category: map['category']?.toString(),
    );
  }

  Product copyWith({
    int? id,
    String? name,
    String? barcode,
    double? price,
    double? cost,
    double? expenses,
    double? taxes,
    double? margin,
    int? stockQuantity,
    String? imagePath,
    String? category,
  }) {
    return Product(
      id: id ?? this.id,
      name: name ?? this.name,
      barcode: barcode ?? this.barcode,
      price: price ?? this.price,
      cost: cost ?? this.cost,
      expenses: expenses ?? this.expenses,
      taxes: taxes ?? this.taxes,
      margin: margin ?? this.margin,
      stockQuantity: stockQuantity ?? this.stockQuantity,
      imagePath: imagePath ?? this.imagePath,
      category: category ?? this.category,
    );
  }
}
