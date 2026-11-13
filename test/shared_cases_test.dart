// The cases the web, mobile and desktop apps must all pass
// (test/fixtures/shared_cases.json, copied from the web repo's
// docs/shared-cases.json by scripts/sync-shared-cases.mjs).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/utils/expenses.dart';
import 'package:cave_restaurants/core/utils/profit_report.dart';
import 'package:cave_restaurants/core/utils/purchases.dart';
import 'package:cave_restaurants/core/utils/restaurant.dart';
import 'package:cave_restaurants/core/utils/receipt_text.dart';
import 'package:cave_restaurants/core/utils/search_text.dart';

void main() {
  final cases =
      jsonDecode(File('test/fixtures/shared_cases.json').readAsStringSync())
          as Map<String, dynamic>;
  String money(double v) => '\$${v.toStringAsFixed(2)}';

  test('search', () {
    for (final c in cases['search'] as List) {
      expect(
        matchesSearch(c[0] as String, [c[1]]),
        c[2],
        reason: '${c[0]} in ${c[1]}',
      );
    }
  });

  test('order update messages', () {
    for (final c in cases['orderUpdate'] as List) {
      final i = c['input'] as Map<String, dynamic>;
      expect(
        orderUpdateText(
          arabic: i['lang'] == 'ar',
          name: i['name'] as String? ?? '',
          number: i['number'] as String? ?? '',
          shopName: i['shopName'] as String? ?? '',
          status: i['status'] as String,
          orderType: i['orderType'] as String?,
          trackLink: i['trackLink'] as String?,
          reviewLink: i['reviewLink'] as String?,
        ),
        c['text'],
      );
    }
  });

  test('phone keys', () {
    for (final c in cases['phoneKey'] as List) {
      expect(phoneKey(c[0] as String), c[1], reason: c[0] as String);
    }
  });

  test('WhatsApp numbers', () {
    for (final c in cases['whatsappNumber'] as List) {
      expect(whatsappNumber(c[0] as String), c[1], reason: c[0] as String);
    }
  });

  test('receipts', () {
    for (final c in cases['receipt'] as List) {
      final i = c['input'] as Map<String, dynamic>;
      final loyalty = i['loyalty'] as Map<String, dynamic>?;
      final text = receiptText(
        arabic: i['arabic'] as bool,
        shopName: i['shopName'] as String,
        branchName: i['branchName'] as String? ?? '',
        number: i['number'] as String? ?? '',
        items: [
          for (final it in i['items'] as List)
            ReceiptTextLine(
              qty: (it['qty'] as num).toDouble(),
              name: it['name'] as String,
              total: (it['total'] as num).toDouble(),
            ),
        ],
        discount: (i['discount'] as num?)?.toDouble() ?? 0,
        serviceCharge: (i['serviceCharge'] as num?)?.toDouble() ?? 0,
        serviceChargePercent:
            (i['serviceChargePercent'] as num?)?.toDouble() ?? 0,
        deliveryFee: (i['deliveryFee'] as num?)?.toDouble() ?? 0,
        deliveryArea: i['deliveryArea'] as String? ?? '',
        total: (i['total'] as num).toDouble(),
        paid: (i['paid'] as num?)?.toDouble(),
        change: (i['change'] as num?)?.toDouble() ?? 0,
        due: (i['due'] as num?)?.toDouble() ?? 0,
        money: money,
        loyalty:
            loyalty == null
                ? null
                : ReceiptLoyalty(
                  stamps: loyalty['stamps'] as int,
                  required: loyalty['required'] as int,
                  reward: loyalty['reward'] as String? ?? '',
                  link: loyalty['link'] as String?,
                ),
        reviewLink: i['reviewLink'] as String?,
        trackLink: i['trackLink'] as String?,
      );
      for (final s in c['contains'] as List) {
        expect(text, contains(s));
      }
      expect(text.endsWith(c['endsWith'] as String), isTrue);
    }
  });

  test('profit', () {
    for (final c in cases['profit'] as List) {
      final discounts = (c['discounts'] as Map).cast<String, num>();
      final lines = [
        for (final l in c['lines'] as List)
          ProfitLine(
            orderId: (l['order'] as String).codeUnitAt(0),
            productKey: l['product'] as String,
            productName: l['product'] as String,
            day: '2026-10-01',
            qty: (l['qty'] as num).toDouble(),
            lineTotal: (l['total'] as num).toDouble(),
            unitCost: (l['cost'] as num).toDouble(),
          ),
      ];
      final charges =
          (c['serviceCharges'] as Map? ?? const {}).cast<String, num>();
      final r = computeProfit(
        lines,
        {
          for (final e in discounts.entries)
            e.key.codeUnitAt(0): e.value.toDouble(),
        },
        serviceChargeByOrder: {
          for (final e in charges.entries)
            e.key.codeUnitAt(0): e.value.toDouble(),
        },
      );
      final e = c['expect'] as Map<String, dynamic>;
      expect(r.sales, closeTo((e['sales'] as num).toDouble(), 1e-6));
      expect(r.cost, closeTo((e['cost'] as num).toDouble(), 1e-6));
      expect(r.profit, closeTo((e['profit'] as num).toDouble(), 1e-6));
      expect(
        r.unknownSales,
        closeTo((e['unknownSales'] as num).toDouble(), 1e-6),
      );
      expect(r.orders, e['orders']);
      expect(
        r.serviceCharges,
        closeTo((e['serviceCharges'] as num? ?? 0).toDouble(), 1e-6),
      );
    }
  });

  test('expenses', () {
    DateTime day(String d) => DateTime.parse('${d}T00:00:00');
    for (final c in cases['expenses'] as List) {
      final expenses = <ExpenseLine>[
        for (final e in c['expenses'] as List)
          (
            date: day(e['date'] as String),
            category: e['category'] as String?,
            amount: (e['amount'] as num).toDouble(),
            branchId: e['branchId'] as String?,
          ),
      ];
      final want = c['expect'] as Map<String, dynamic>;
      for (final branch in want.keys) {
        final w = want[branch] as Map<String, dynamic>;
        final got = sumExpenses(
          expenses,
          from: day(c['from'] as String),
          to: day(c['to'] as String),
          branch: branch,
        );
        expect(got.total, closeTo((w['total'] as num).toDouble(), 1e-6));
        expect(got.count, w['count'], reason: branch);
        expect(
          {for (final e in got.byCategory) e.key: e.value},
          {
            for (final e in (w['byCategory'] as Map).entries)
              e.key: (e.value as num).toDouble(),
          },
          reason: branch,
        );
        expect(
          netProfit((c['profit'] as num).toDouble(), got.total),
          closeTo((w['net'] as num).toDouble(), 1e-6),
        );
      }
    }
  });

  test('purchase order text', () {
    for (final c in cases['purchaseOrderText'] as List) {
      final i = c['input'] as Map<String, dynamic>;
      expect(
        purchaseOrderText(
          shopName: i['shopName'] as String,
          supplierName: i['supplierName'] as String?,
          items: [
            for (final it in i['items'] as List)
              (name: it['name'] as String, qty: it['qty'] as num),
          ],
          note: i['note'] as String?,
          lang: i['lang'] as String,
        ),
        c['text'],
      );
    }
  });

  test('service charge', () {
    for (final c in cases['serviceCharge'] as List) {
      expect(
        serviceChargeFor((c[0] as num).toDouble(), (c[1] as num).toDouble()),
        closeTo((c[2] as num).toDouble(), 1e-9),
        reason: '$c',
      );
    }
  });

  test('kitchen tickets by station', () {
    for (final c in cases['kitchenTickets'] as List) {
      final stations = [
        for (final s in c['stations'] as List)
          KitchenStation.fromMap(Map<String, dynamic>.from(s as Map)),
      ];
      final lines = <KitchenItem>[
        for (final l in c['lines'] as List)
          (
            name: l['name'] as String,
            qty: (l['qty'] as num).toDouble(),
            note: l['note'] as String? ?? '',
            categoryId: l['categoryId'] as String?,
          ),
      ];
      expect(
        [
          for (final t in ticketsByStation(lines, stations))
            {
              'station': t.station?.id,
              'lines': [for (final l in t.lines) l.name],
            },
        ],
        c['tickets'],
        reason: c['about'] as String,
      );
    }
  });
}
