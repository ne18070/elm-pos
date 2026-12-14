import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/delivery_point.dart';
import '../services/location_service.dart';
import '../widgets/delivery_map.dart';

/// Choix d'un point sur la carte (livraison, position de la boutique) : le repère reste au centre, le
/// client déplace la carte dessous. « Ma position » centre la carte sur le
/// téléphone (permission demandée à ce moment-là). Renvoie le [DeliveryPoint]
/// choisi, ou null si le client revient sans confirmer.
class LocationPickerScreen extends StatefulWidget {
  const LocationPickerScreen({
    super.key,
    this.initial,
    this.title = 'Point de livraison',
    this.confirmLabel = 'Livrer ici',
    this.target = 'votre porte',
  });

  final String title;
  final String confirmLabel;

  /// Où placer le repère : « Déplacez la carte pour placer le repère sur … »
  final String target;

  /// Point déjà choisi (modification) ; sans point, la carte cherche la
  /// position du téléphone dès l'ouverture
  final DeliveryPoint? initial;

  @override
  State<LocationPickerScreen> createState() => _LocationPickerScreenState();
}

class _LocationPickerScreenState extends State<LocationPickerScreen> {
  final _map = MapController();
  late LatLng _center = widget.initial == null
      ? ElmMap.defaultCenter
      : LatLng(widget.initial!.latitude, widget.initial!.longitude);

  bool _ready = false;
  bool _locating = false;

  /// Position du téléphone (point bleu) et sa précision en mètres
  LatLng? _me;
  double? _accuracy;
  LocationProblem? _problem;

  void _onReady() {
    setState(() => _ready = true);
    if (widget.initial == null) _locate();
  }

  Future<void> _locate() async {
    setState(() {
      _locating = true;
      _problem = null;
    });
    try {
      final position = await LocationService.currentPosition();
      if (!mounted) return;
      final point = LatLng(position.latitude, position.longitude);
      _map.move(point, 17);
      setState(() {
        _me = point;
        _center = point;
        _accuracy = position.accuracy;
      });
    } on LocationProblem catch (problem) {
      if (mounted) setState(() => _problem = problem);
    } catch (_) {
      if (mounted) {
        setState(() => _problem = const LocationProblem(
              'Position introuvable pour le moment. Déplacez la carte jusqu’à votre adresse.',
            ));
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  void _confirm() {
    final center = _map.camera.center;
    if (!DeliveryPoint.isValid(center.latitude, center.longitude)) return;
    Navigator.of(context).pop(
      DeliveryPoint(latitude: center.latitude, longitude: center.longitude, address: widget.initial?.address),
    );
  }

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final approximate = _accuracy != null && _accuracy! > 80;
    final problem = _problem;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: _center,
              initialZoom: widget.initial == null ? 12 : 17,
              minZoom: 3,
              maxZoom: 19,
              onMapReady: _onReady,
              interactionOptions: const InteractionOptions(
                // Pas de rotation : le nord reste en haut, plus simple à lire
                flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
              ),
            ),
            children: [
              ElmMap.tiles(),
              if (_me != null)
                MarkerLayer(
                  markers: [
                    Marker(
                      point: _me!,
                      width: 20,
                      height: 20,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.blue,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 3),
                          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
                        ),
                      ),
                    ),
                  ],
                ),
              ElmMap.attribution(),
            ],
          ),
          // Repère fixe : sa pointe est au centre exact de la carte
          const IgnorePointer(
            child: Center(
              child: Padding(
                padding: EdgeInsets.only(bottom: 48),
                child: DeliveryPin(),
              ),
            ),
          ),
          Positioned(
            left: 12,
            right: 12,
            top: 12,
            child: problem == null
                ? _Hint(
                    text: approximate
                        ? 'Position approximative (± ${_accuracy!.round()} m) : déplacez la carte pour placer le repère sur ${widget.target}.'
                        : 'Déplacez la carte pour placer le repère sur ${widget.target}.',
                  )
                : _Hint(
                    text: problem.message,
                    warning: true,
                    action: problem.settings == LocationSettingsTarget.none
                        ? null
                        : TextButton(
                            onPressed: () => LocationService.openSettings(problem.settings),
                            child: const Text('Réglages'),
                          ),
                  ),
          ),
          Positioned(
            right: 16,
            bottom: 16,
            child: FloatingActionButton.extended(
              heroTag: null,
              onPressed: !_ready || _locating ? null : _locate,
              backgroundColor: scheme.surface,
              foregroundColor: scheme.primary,
              icon: _locating
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Icon(Icons.my_location),
              label: const Text('Ma position'),
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            onPressed: _ready ? _confirm : null,
            icon: const Icon(Icons.check_rounded),
            label: Text(widget.confirmLabel),
          ),
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.text, this.warning = false, this.action});

  final String text;
  final bool warning;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 2,
      borderRadius: BorderRadius.circular(12),
      color: warning ? scheme.errorContainer : scheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Icon(
              warning ? Icons.location_disabled_outlined : Icons.touch_app_outlined,
              size: 20,
              color: warning ? scheme.onErrorContainer : scheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: warning ? scheme.onErrorContainer : scheme.onSurface),
              ),
            ),
            if (action != null) action!,
          ],
        ),
      ),
    );
  }
}
