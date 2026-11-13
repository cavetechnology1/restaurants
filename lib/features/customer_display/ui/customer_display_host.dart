import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:cave_restaurants/app/theme.dart';
import 'package:cave_restaurants/features/customer_display/display_models.dart';
import 'package:cave_restaurants/features/customer_display/ui/customer_display_screen.dart';

/// The theme the customer screen wears for a [DisplayConfig].
ThemeData customerDisplayTheme(DisplayConfig config) {
  final font = config.isArabic ? 'Almarai' : null;
  return switch (config.theme) {
    'dark' => PosTheme.dark(fontFamily: font),
    'black' => PosTheme.black(fontFamily: font),
    _ => PosTheme.light(fontFamily: font),
  };
}

/// Holds what the customer screen shows and the timing that belongs to it
/// (the thank-you goes back to the welcome screen by itself). Used by the
/// second window, the settings preview and the tests.
class CustomerDisplayHost extends StatefulWidget {
  const CustomerDisplayHost({
    super.key,
    required this.config,
    required this.snapshot,
  });

  final ValueListenable<DisplayConfig> config;
  final ValueListenable<DisplaySnapshot> snapshot;

  @override
  State<CustomerDisplayHost> createState() => _CustomerDisplayHostState();
}

class _CustomerDisplayHostState extends State<CustomerDisplayHost> {
  Timer? _thanksTimer;
  bool _thanksExpired = false;
  DisplayStage? _lastStage;

  @override
  void initState() {
    super.initState();
    widget.snapshot.addListener(_onSnapshot);
    widget.config.addListener(_rebuild);
  }

  @override
  void dispose() {
    _thanksTimer?.cancel();
    widget.snapshot.removeListener(_onSnapshot);
    widget.config.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _onSnapshot() {
    final stage = widget.snapshot.value.stage;
    if (stage == DisplayStage.thanks && _lastStage != DisplayStage.thanks) {
      _thanksExpired = false;
      _thanksTimer?.cancel();
      _thanksTimer = Timer(
        Duration(seconds: widget.config.value.thanksSeconds),
        () {
          if (!mounted) return;
          setState(() => _thanksExpired = true);
        },
      );
    }
    if (stage != DisplayStage.thanks) {
      _thanksTimer?.cancel();
      _thanksExpired = false;
    }
    _lastStage = stage;
    _rebuild();
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.config.value;
    var snapshot = widget.snapshot.value;
    if (snapshot.stage == DisplayStage.thanks && _thanksExpired) {
      snapshot = DisplaySnapshot.idle;
    }
    return Theme(
      data: customerDisplayTheme(config),
      child: CustomerDisplayScreen(config: config, snapshot: snapshot),
    );
  }
}
