import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:cave_restaurants/core/l10n/app_localizations.dart';

/// Where the Cave mark and name lead.
final Uri caveWebsite = Uri.parse('https://disabled.invalid');

/// A small "Powered by Cave" line for under the product logo. One design in
/// every Cave app and page: a 12 px caption, the 16 px Cave mark and the name in
/// semibold, 6 px apart. The mark and the name open cave.technology. The name is
/// `brandShort` ("Cave" / "كهف").
class PoweredByCave extends StatelessWidget {
  const PoweredByCave({super.key, this.startup = false});

  final bool startup;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final style = (Theme.of(context).textTheme.bodySmall ?? const TextStyle())
        .copyWith(
          fontFamily: t.isRtl ? 'IBMPlexSansArabic' : 'IBMPlexSans',
          fontFamilyFallback: const ['IBMPlexSansArabic', 'IBMPlexSans'],
          fontSize: 12,
          fontWeight: FontWeight.w400,
          height: 1.6,
          letterSpacing: .25,
          color:
              startup
                  ? const Color(0xBDFFFFFF)
                  : Theme.of(context).colorScheme.onSurfaceVariant,
        );
    final name = t.tr('brandShort');
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 4,
      children: [
        Text(t.tr('poweredBy'), style: style),
        Semantics(
          link: true,
          label: name,
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap:
                () => launchUrl(
                  caveWebsite,
                  mode: LaunchMode.externalApplication,
                ),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: startup ? 14 : 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SvgPicture.asset(
                    'assets/images/cave-symbol-color.svg',
                    width: 16,
                    height: 16,
                    excludeFromSemantics: true,
                    matchTextDirection: false,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    name,
                    style: style.copyWith(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
