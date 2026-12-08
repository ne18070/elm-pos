import 'package:flutter/material.dart';

import '../data/local_store.dart';
import '../models/boutique.dart';
import '../models/directory.dart';

/// Cœur de la barre d'une boutique ou d'un établissement de services : l'ajoute aux
/// favoris, affichés en tête de l'accueil (sur ce téléphone, sans compte).
class FavoriteButton extends StatefulWidget {
  const FavoriteButton({super.key, required this.store, required this.info, required this.kind});

  final LocalStore store;
  final BoutiqueInfo info;
  final VisitKind kind;

  @override
  State<FavoriteButton> createState() => _FavoriteButtonState();
}

class _FavoriteButtonState extends State<FavoriteButton> {
  bool? _favorite;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(covariant FavoriteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.info.id != widget.info.id || oldWidget.kind != widget.kind) _read();
  }

  Future<void> _read() async {
    final favorite = await widget.store.isFavorite(widget.info.id, widget.kind);
    if (mounted) setState(() => _favorite = favorite);
  }

  Future<void> _toggle() async {
    final add = !(_favorite ?? false);
    setState(() => _favorite = add); // immédiat : l'écriture locale ne peut pas échouer
    if (add) {
      await widget.store.addFavorite(widget.info, widget.kind);
    } else {
      await widget.store.removeFavorite(widget.info.id, widget.kind);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(add
            ? '${widget.info.name} ajoutée à vos favoris, en haut de l’accueil.'
            : '${widget.info.name} retirée de vos favoris.'),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final favorite = _favorite ?? false;
    return IconButton(
      tooltip: favorite ? 'Retirer des favoris' : 'Ajouter aux favoris',
      onPressed: _favorite == null ? null : _toggle,
      icon: AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        transitionBuilder: (child, animation) => ScaleTransition(scale: animation, child: child),
        child: favorite
            ? Icon(Icons.favorite_rounded, key: const ValueKey(true), color: Theme.of(context).colorScheme.error)
            : const Icon(Icons.favorite_border_rounded, key: ValueKey(false)),
      ),
    );
  }
}
