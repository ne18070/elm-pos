import 'package:elm_boutique/data/boutique_repository.dart';
import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/directory.dart';
import 'package:elm_boutique/models/review.dart';
import 'package:elm_boutique/screens/boutique_screen.dart';
import 'package:elm_boutique/state/cart.dart';
import 'package:elm_boutique/widgets/common.dart';
import 'package:elm_boutique/widgets/product_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

BoutiqueProduct _product({
  String id = 'p',
  List<Map<String, Object?>> variants = const [],
  int? stock,
  String? description,
  String? photo,
}) =>
    BoutiqueProduct.fromJson({
      'id': id,
      'name': 'T-shirt',
      'price': 5000,
      'track_stock': stock != null,
      'stock': stock,
      'description': description,
      'image_url': photo,
      'variants': variants,
    });

const _sizes = [
  {'id': 'm', 'name': 'M', 'price_modifier': 0},
  {'id': 'l', 'name': 'L', 'price_modifier': 1000},
];

/// Mêmes boutons que l'app (pleine largeur), sans Google Fonts (réseau)
final _theme = ThemeData(
  filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52))),
);

/// Montant sans espaces insécables
Finder _text(String text) => find.byWidgetPredicate(
      (w) => w is Text && (w.data ?? '').replaceAll(RegExp('[\u202F\u00A0]'), ' ') == text,
    );

/// Descend au bout de la fiche : le premier geste l'agrandit, le second la fait défiler
Future<void> _scrollDown(WidgetTester tester) async {
  for (var i = 0; i < 2; i++) {
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -5000));
    await tester.pumpAndSettle();
  }
}

void main() {
  group('panier : plusieurs articles d’un coup', () {
    test('un seul changement du panier ; s’arrête au stock', () {
      final cart = Cart();
      var changes = 0;
      cart.addListener(() => changes++);
      expect(cart.addMany(_product(stock: 5), null, 3), 3);
      expect(changes, 1);
      expect(cart.addMany(_product(stock: 5), null, 4), 2);
      expect(cart.count, 5);
      expect(cart.addMany(_product(stock: 5), null, 1), 0);
      expect(changes, 2);
    });

    test('reste : stock partagé entre les options, chacune selon ce qu’elle consomme', () {
      final product = _product(stock: 10, variants: const [
        {'id': 'u', 'name': 'Unité'},
        {'id': 'pack', 'name': 'Pack de 6', 'stock_consumption': 6},
        {'id': 'rare', 'name': 'Rare', 'stock': 2},
      ]);
      final [unit, pack, rare] = product.variants;
      final cart = Cart();
      expect(cart.availableFor(product, unit), 10);
      expect(cart.availableFor(product, pack), 1);
      expect(cart.availableFor(product, rare), 2);

      cart.addMany(product, unit, 5);
      expect(cart.availableFor(product, unit), 5);
      expect(cart.availableFor(product, pack), 0);
      expect(cart.availableFor(product, rare), 2);

      // Ce qui est annoncé est exactement ce que le panier accepte
      for (final variant in product.variants) {
        final left = cart.availableFor(product, variant)!;
        expect(cart.addMany(product, variant, left + 3), left, reason: variant.name);
        expect(cart.availableFor(product, variant), 0, reason: variant.name);
      }
      expect(Cart().availableFor(_product()), isNull);
    });
  });

  group('fiche produit', () {
    late Cart cart;
    late List<(String?, int)> added;

    setUp(() {
      cart = Cart();
      added = [];
    });

    Future<void> open(
      WidgetTester tester,
      BoutiqueProduct product, {
      double textScale = 1,
      Size screen = const Size(360, 640),
    }) async {
      tester.view
        ..physicalSize = screen * 2
        ..devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: _theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showProductSheet(
                  context,
                  product: product,
                  currency: 'XOF',
                  cart: cart,
                  onAdd: (variant, quantity) => added.add((variant?.name, quantity)),
                  onShare: (_) {},
                  onReport: () {},
                ),
                child: const Text('Ouvrir'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Ouvrir'));
      await tester.pumpAndSettle();
    }

    testWidgets('petit écran, longue description : prix, options et bouton visibles sans défiler', (tester) async {
      await open(tester, _product(description: 'Très longue description. ' * 80, photo: 'https://x.test/a.jpg', variants: _sizes));
      expect(find.text('Ajouter au panier').hitTestable(), findsOneWidget);
      expect(find.text('M').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Augmenter la quantité').hitTestable(), findsOneWidget);
      // Toujours là une fois arrivé en bas de la description
      await _scrollDown(tester);
      expect(find.text('Ajouter au panier').hitTestable(), findsOneWidget);
      expect(find.text('Signaler ce produit').hitTestable(), findsOneWidget);
    });

    testWidgets('option et quantité choisies ici : prix, total, puis ajout', (tester) async {
      await open(tester, _product(variants: _sizes));
      expect(find.text('À partir de'), findsOneWidget);
      await tester.tap(find.text('L'));
      await tester.pump();
      expect(find.text('À partir de'), findsNothing);
      await tester.tap(find.byTooltip('Augmenter la quantité'));
      await tester.pump();
      expect(find.text('Ajouter 2 au panier'), findsOneWidget);
      expect(_text('12 000 FCFA'), findsOneWidget);
      await tester.tap(find.text('Ajouter 2 au panier'));
      await tester.pumpAndSettle();
      expect(added, [('L', 2)]);
      expect(find.text('T-shirt'), findsNothing);
    });

    testWidgets('sans option choisie : rien n’est ajouté, la fiche dit quoi faire', (tester) async {
      await open(tester, _product(description: 'Description. ' * 200, variants: _sizes));
      await _scrollDown(tester);
      expect(find.text('M').hitTestable(), findsNothing);
      await tester.tap(find.text('Ajouter au panier'));
      await tester.pumpAndSettle();
      expect(added, isEmpty);
      expect(find.text('Choisissez d’abord une option').hitTestable(), findsOneWidget);
      await tester.tap(find.text('M'));
      await tester.pump();
      expect(find.text('Choisissez d’abord une option'), findsNothing);
      await tester.tap(find.text('Ajouter au panier'));
      await tester.pumpAndSettle();
      expect(added, [('M', 1)]);
    });

    testWidgets('option épuisée : dite, et impossible à choisir', (tester) async {
      await open(tester, _product(stock: 4, variants: const [
        {'id': 'm', 'name': 'M', 'stock': 0},
        {'id': 'l', 'name': 'L'},
      ]));
      expect(find.text('Épuisé'), findsOneWidget);
      await tester.tap(find.text('M'));
      await tester.pump();
      await tester.tap(find.text('Ajouter au panier'));
      await tester.pumpAndSettle();
      expect(added, isEmpty);
    });

    testWidgets('une seule option : déjà choisie', (tester) async {
      await open(tester, _product(variants: [_sizes.last]));
      expect(_text('6 000 FCFA'), findsNWidgets(2));
      await tester.tap(find.text('Ajouter au panier'));
      await tester.pumpAndSettle();
      expect(added, [('L', 1)]);
    });

    testWidgets('« + » s’arrête à ce qui reste, panier compris', (tester) async {
      final product = _product(stock: 5);
      cart.addMany(product, null, 3);
      await open(tester, product);
      expect(find.text('Déjà 3 dans votre panier'), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        await tester.tap(find.byTooltip('Augmenter la quantité'));
        await tester.pump();
      }
      expect(find.text('Plus que 2 disponibles'), findsOneWidget);
      await tester.tap(find.text('Ajouter 2 au panier'));
      await tester.pumpAndSettle();
      expect(added, [(null, 2)]);
    });

    testWidgets('la photo laisse voir toutes les options ; choisir ne les déplace pas', (tester) async {
      await open(
        tester,
        _product(description: 'Coton bio', photo: 'https://x.test/a.jpg', stock: 9, variants: const [
          {'id': 'm', 'name': 'M', 'stock': 1},
          {'id': 'l', 'name': 'L', 'stock': 1},
          {'id': 'x', 'name': 'XL', 'stock': 1},
        ]),
        // Large : la police des tests a des lettres deux fois plus larges que les vraies
        screen: const Size(480, 860),
      );
      final before = tester.getTopLeft(find.text('XL'));
      expect(find.text('XL').hitTestable(), findsOneWidget);
      // Le début de la suite dépasse : il y a encore à lire
      expect(find.text('Coton bio').hitTestable(), findsOneWidget);
      // Un de chaque : « dernier » ne se dit qu'une fois l'option choisie
      expect(find.text('Dernier disponible'), findsNothing);
      await tester.tap(find.text('XL'));
      await tester.pumpAndSettle();
      expect(find.text('Dernier disponible'), findsOneWidget);
      expect(tester.getTopLeft(find.text('XL')), before);
    });

    testWidgets('téléphone couché : la photo ne cache ni le nom ni le prix', (tester) async {
      await open(tester, _product(photo: 'https://x.test/a.jpg', variants: _sizes), screen: const Size(740, 360));
      expect(find.text('T-shirt').hitTestable(), findsOneWidget);
      expect(_text('5 000 FCFA').first.hitTestable(), findsOneWidget);
      expect(find.text('Ajouter au panier').hitTestable(), findsOneWidget);
    });

    testWidgets('photo touchée : montrée en entier, retour à la fiche', (tester) async {
      await open(tester, _product(photo: 'https://x.test/a.jpg'));
      final photo = find.bySemanticsLabel('Voir la photo en entier');
      expect(tester.getSemantics(photo), isSemantics(isButton: true, hasTapAction: true));
      await tester.tap(photo);
      await tester.pumpAndSettle();
      expect(tester.widget<ProductImage>(find.byType(ProductImage)).zoomable, isTrue);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.text('Ajouter au panier').hitTestable(), findsOneWidget);
    });

    testWidgets('quantité ramenée à ce qui reste de l’option choisie', (tester) async {
      await open(tester, _product(stock: 10, variants: const [
        {'id': 'm', 'name': 'M', 'stock': 2},
        {'id': 'l', 'name': 'L'},
      ]));
      for (var i = 0; i < 4; i++) {
        await tester.tap(find.byTooltip('Augmenter la quantité'));
        await tester.pump();
      }
      expect(find.text('Ajouter 5 au panier'), findsOneWidget);
      await tester.tap(find.text('M'));
      await tester.pump();
      expect(find.text('Ajouter 2 au panier'), findsOneWidget);
      expect(find.text('Plus que 2 disponibles'), findsOneWidget);
      await tester.tap(find.text('L'));
      await tester.pump();
      expect(find.text('Ajouter 5 au panier'), findsOneWidget);
    });

    testWidgets('tout le stock déjà au panier, ou épuisé : bouton inactif qui dit pourquoi', (tester) async {
      final product = _product(stock: 2, variants: _sizes);
      cart.addMany(product, product.variants.first, 2);
      await open(tester, product);
      await tester.tap(find.text('Stock disponible atteint'));
      await tester.pumpAndSettle();
      expect(find.text('Déjà 2 dans votre panier'), findsOneWidget);
      expect(added, isEmpty);

      await tester.pumpWidget(const SizedBox());
      await open(tester, _product(stock: 0));
      await tester.tap(find.text('Épuisé'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Augmenter la quantité'), findsNothing);
      expect(added, isEmpty);
    });

    testWidgets('texte très agrandi, noms longs : rien ne déborde', (tester) async {
      await open(
        tester,
        _product(description: 'Description. ' * 30, photo: 'https://x.test/a.jpg', variants: [
          ..._sizes,
          {'id': 'x', 'name': 'Édition limitée en coton biologique, coupe ample', 'price_modifier': 1250000},
        ]),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.textContaining('Édition limitée'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Édition limitée'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Ajouter au panier').hitTestable(), findsOneWidget);
    });
  });

  testWidgets('lien partagé : fiche ouverte, ajout visible dans la barre du panier', (tester) async {
    SharedPreferences.setMockInitialValues({});
    // Large : la police des tests a des lettres deux fois plus larges que les vraies
    tester.view
      ..physicalSize = const Size(1200, 1600)
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final products = [_product(id: 'p1', variants: _sizes, stock: 9)];
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme,
        home: BoutiqueScreen(boutiqueId: 'b', repository: _Shop(products), store: LocalStore(), openProductId: 'p1'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('L'));
    await tester.pump();
    await tester.tap(find.byTooltip('Augmenter la quantité'));
    await tester.pump();
    await tester.tap(find.text('Ajouter 2 au panier'));
    await tester.pumpAndSettle();
    expect(find.text('Voir le panier'), findsOneWidget);
    expect(_text('12 000 FCFA'), findsOneWidget);
    // Gardé sur le téléphone, avec l'option et la quantité
    final saved = (await LocalStore().savedCart('b', VisitKind.boutique)).single;
    expect((saved.variantId, saved.quantity), ('l', 2));
  });
}

class _Shop extends BoutiqueRepository {
  _Shop(this._products)
      : super(SupabaseClient('https://x.test', 'k', authOptions: const AuthClientOptions(autoRefreshToken: false)));

  final List<BoutiqueProduct> _products;

  @override
  Future<BoutiqueInfo?> findBoutique(String rawRef) async =>
      const BoutiqueInfo(id: 'b', name: 'Chez Awa', currency: 'XOF');

  @override
  Future<List<BoutiqueProduct>> products(String businessId) async => _products;

  @override
  Future<bool> takesOrders(String businessId) async => true;

  @override
  Future<ReviewSummary> reviewSummary(String businessId) => throw Exception('hors ligne');
}
