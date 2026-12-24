import 'package:flutter/material.dart';

import '../models/opening_hours.dart';
import '../theme.dart';

/// « Ouvert · ferme à 23 h » : touché, montre les horaires de la semaine.
class OpeningHoursLine extends StatelessWidget {
  const OpeningHoursLine({super.key, required this.opening});

  final ShopOpening opening;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = opening.isOpen ? theme.colorScheme.success : theme.colorScheme.error;
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: color,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          minimumSize: const Size(0, 44),
        ),
        onPressed: () => showOpeningHours(context, opening),
        icon: const Icon(Icons.schedule_rounded, size: 18),
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(opening.statusLabel)),
            const Icon(Icons.expand_more_rounded, size: 18),
          ],
        ),
      ),
    );
  }
}

Future<void> showOpeningHours(BuildContext context, ShopOpening opening) => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Horaires', style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                for (var day = 1; day <= 7; day++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: DefaultTextStyle.merge(
                      style: theme.textTheme.bodyLarge
                          ?.copyWith(fontWeight: day == opening.today ? FontWeight.w700 : FontWeight.w400),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 2, child: Text(openingDayNames[day - 1])),
                          Expanded(
                            flex: 3,
                            child: Text(opening.hours.dayLabel(day), textAlign: TextAlign.end),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );

/// Hors horaires : ce que le client peut faire. [refusesOrders] : un restaurant ne
/// prend pas de commande fermé ; une boutique la traite à l'ouverture.
class OutsideHoursBanner extends StatelessWidget {
  const OutsideHoursBanner({super.key, required this.opening, required this.refusesOrders});

  final ShopOpening opening;
  final bool refusesOrders;

  static String message(ShopOpening opening, {required bool refusesOrders}) => refusesOrders
      ? 'Fermé pour le moment. Vous pourrez commander dès l’ouverture, ${opening.nextOpeningLabel}.'
      : 'Fermé pour le moment. Vous pouvez commander : la boutique s’en occupe à l’ouverture, '
          '${opening.nextOpeningLabel}.';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: scheme.warningContainer, borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          Icon(Icons.schedule_rounded, size: 20, color: scheme.onWarningContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message(opening, refusesOrders: refusesOrders),
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onWarningContainer),
            ),
          ),
        ],
      ),
    );
  }
}
