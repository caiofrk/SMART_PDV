import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import './providers/product_provider.dart';
import './providers/sales_provider.dart';
import './providers/auth_provider.dart';
import './screens/home_screen.dart';
import './screens/login_screen.dart';
import 'package:shared/shared.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await dotenv.load(fileName: ".env");

  await Supabase.initialize(
    url: SupabaseConfig.url,
    publishableKey: SupabaseConfig.anonKey,
  );

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ProductProvider()),
        ChangeNotifierProvider(create: (_) => SalesProvider()),
        ChangeNotifierProvider(create: (_) => AuthProvider()),
      ],
      child: MaterialApp(
        title: 'JL Tabacaria PDV',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(
              0xFF8D6E63,
            ), // Lighter tobacco for dark theme
            primary: const Color(0xFFD7CCC8), // Light beige for text/accents
            secondary: const Color(0xFFFFB300), // Vibrant Amber
            surface: const Color(0xFF121212),
            onSurface: const Color(0xFFE0E0E0),
            brightness: Brightness.dark,
          ),
          scaffoldBackgroundColor: const Color(0xFF121212),
          textTheme: _buildOutfitTextTheme(ThemeData.dark().textTheme),
          appBarTheme: const AppBarTheme(
            backgroundColor: Color(0xFF1E1E1E),
            foregroundColor: Color(0xFFD7CCC8),
            elevation: 0,
            centerTitle: true,
          ),
          cardTheme: CardThemeData(
            color: const Color(0xFF1E1E1E),
            elevation: 4,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          elevatedButtonTheme: ElevatedButtonThemeData(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF5D4037),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ),
        home: Consumer<AuthProvider>(
          builder: (context, auth, _) {
            if (auth.isLoading) {
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            }
            if (auth.isAuthenticated) {
              return const HomeScreen();
            }
            return const LoginScreen();
          },
        ),
      ),
    );
  }

  static TextTheme _buildOutfitTextTheme(TextTheme base) {
    return base.copyWith(
      displayLarge: GoogleFonts.outfit(textStyle: base.displayLarge),
      displayMedium: GoogleFonts.outfit(textStyle: base.displayMedium),
      displaySmall: GoogleFonts.outfit(textStyle: base.displaySmall),
      headlineLarge: GoogleFonts.outfit(textStyle: base.headlineLarge),
      headlineMedium: GoogleFonts.outfit(textStyle: base.headlineMedium),
      headlineSmall: GoogleFonts.outfit(textStyle: base.headlineSmall),
      titleLarge: GoogleFonts.outfit(textStyle: base.titleLarge),
      titleMedium: GoogleFonts.outfit(textStyle: base.titleMedium),
      titleSmall: GoogleFonts.outfit(textStyle: base.titleSmall),
      bodyLarge: GoogleFonts.outfit(
        textStyle: base.bodyLarge?.copyWith(color: const Color(0xFFE0E0E0)),
      ),
      bodyMedium: GoogleFonts.outfit(
        textStyle: base.bodyMedium?.copyWith(color: const Color(0xFFE0E0E0)),
      ),
      bodySmall: GoogleFonts.outfit(textStyle: base.bodySmall),
      labelLarge: GoogleFonts.outfit(textStyle: base.labelLarge),
      labelMedium: GoogleFonts.outfit(textStyle: base.labelMedium),
      labelSmall: GoogleFonts.outfit(textStyle: base.labelSmall),
    );
  }
}
