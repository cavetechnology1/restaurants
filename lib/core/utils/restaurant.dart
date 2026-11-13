/// Restaurant rules - the same as the web (src/features/restaurant/tables.js)
/// and the other app, checked against test/fixtures/shared_cases.json
/// ("serviceCharge", "kitchenTickets").
library;

import 'package:cave_restaurants/core/utils/money.dart';

/// The service charge on a dine-in bill: [percent] of what the items cost
/// after discounts (before tax), at the sale currency's precision.
double serviceChargeFor(double base, double percent, {int decimalPlaces = 2}) =>
    base > 0 && percent > 0
        ? MoneyPrecision(decimalPlaces).percentage(base, percent)
        : 0;

/// A kitchen station (grill, bar...) and the categories it makes.
class KitchenStation {
  const KitchenStation(this.id, this.name, this.categoryIds);
  final String id;
  final String name;
  final List<String> categoryIds;

  factory KitchenStation.fromMap(Map<String, dynamic> m) => KitchenStation(
    m['id'] as String? ?? '',
    m['name'] as String? ?? '',
    [for (final c in (m['categoryIds'] as List? ?? const [])) '$c'],
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'categoryIds': categoryIds,
  };
}

/// A line for the kitchen.
typedef KitchenItem =
    ({String name, double qty, String note, String? categoryId});

/// Kitchen tickets for [lines]: one per station that has something to
/// make, in the stations' order, then one for the lines no station takes
/// (station null). No stations: one ticket.
List<({KitchenStation? station, List<KitchenItem> lines})> ticketsByStation(
  List<KitchenItem> lines,
  List<KitchenStation> stations,
) {
  final byId = <String, List<KitchenItem>>{};
  final rest = <KitchenItem>[];
  for (final l in lines) {
    final station =
        stations.where((s) => s.categoryIds.contains(l.categoryId)).firstOrNull;
    if (station == null) {
      rest.add(l);
    } else {
      (byId[station.id] ??= []).add(l);
    }
  }
  return [
    for (final s in stations)
      if (byId[s.id] != null) (station: s, lines: byId[s.id]!),
    if (rest.isNotEmpty) (station: null, lines: rest),
  ];
}

/// The lines a kitchen screen set to [station] shows ('all', a station's
/// id, or 'other' for what no station makes) - as the web and the phone.
List<KitchenItem> kitchenLinesFor(
  List<KitchenItem> lines,
  List<KitchenStation> stations,
  String station,
) {
  if (station == 'all' || stations.isEmpty) return lines;
  for (final ticket in ticketsByStation(lines, stations)) {
    if ((ticket.station?.id ?? 'other') == station) return ticket.lines;
  }
  return const [];
}

/// The next step of an order on the kitchen board (as the web's).
String? nextKitchenStatus(String? status, {String? orderType}) =>
    switch (status) {
      'pending' || 'confirmed' => 'preparing',
      'preparing' => 'ready',
      'ready' => orderType == 'delivery' ? 'on_the_way' : 'delivered',
      _ => null,
    };

/// [total] split between [people], to the cent: the first shares are
/// equal and the last one takes what's left from rounding.
List<double> splitEqually(double total, int people) {
  if (people <= 0) return const [];
  final cents = (total * 100).round();
  final each = cents ~/ people;
  return [
    for (var i = 0; i < people; i++)
      (i == people - 1 ? cents - each * (people - 1) : each) / 100,
  ];
}
