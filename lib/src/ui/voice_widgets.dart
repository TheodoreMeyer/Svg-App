import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../l10n/generated/app_localizations.dart';
import 'skin_texture.dart';

const _gray = Color(0xFF898989);
const _green = Color(0xFF326F20);

const _skins = [0xFFF0C8A0, 0xFFD9A066, 0xFFB5764A, 0xFF8A5530, 0xFF5A3A24];
const _hairs = [
  0xFF2A1A10,
  0xFF5A3A1E,
  0xFFB5651D,
  0xFFE0B040,
  0xFF222222,
  0xFF8A3A2A,
];
const _irises = [0xFF3A5FCD, 0xFF2E7D32, 0xFF5D4037];

int litBars(double level, int steps) =>
    level <= 0 ? 0 : (math.sqrt(level) * steps).ceil().clamp(1, steps);

/// Inverts the plugin's cos² distance fade: 0 next to you, 1 at the edge of hearing.
double distanceFraction(double gain) =>
    2 / math.pi * math.acos(math.sqrt(gain.clamp(0.0, 1.0)));

int proximityCells(double gain) =>
    ((1 - distanceFraction(gain)) * 5).ceil().clamp(1, 5);

int panCell(double pan) => ((pan.clamp(-1.0, 1.0) + 1) / 2 * 4).round();

class PixelHead extends StatelessWidget {
  const PixelHead({
    super.key,
    required this.uuid,
    this.size = 40,
    this.skin,
    this.textureLoader,
  });

  final String uuid;
  final double size;
  final String? skin;
  final Future<ui.Image?> Function(String)? textureLoader;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: skin == null
        ? CustomPaint(size: Size.square(size), painter: _HeadPainter(uuid))
        : FutureBuilder<ui.Image?>(
            key: ValueKey(skin),
            future: (textureLoader ?? loadSkinTexture)(skin!),
            builder: (context, snapshot) => CustomPaint(
              size: Size.square(size),
              painter: snapshot.data == null
                  ? _HeadPainter(uuid)
                  : _SkinPainter(snapshot.data!),
            ),
          ),
  );
}

class _SkinPainter extends CustomPainter {
  _SkinPainter(this.image);

  final ui.Image image;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = image.width / 64;
    final target = Offset.zero & size;
    final paint = Paint()..filterQuality = FilterQuality.none;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(8 * scale, 8 * scale, 8 * scale, 8 * scale),
      target,
      paint,
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(40 * scale, 8 * scale, 8 * scale, 8 * scale),
      target,
      paint,
    );
  }

  @override
  bool shouldRepaint(_SkinPainter old) => old.image != image;
}

class _HeadPainter extends CustomPainter {
  _HeadPainter(this.uuid);

  final String uuid;

  @override
  void paint(Canvas canvas, Size size) {
    var h = 2166136261;
    for (final unit in uuid.codeUnits) {
      h = ((h ^ unit) * 16777619) & 0xFFFFFFFF;
    }
    final skin = Color(_skins[h % _skins.length]);
    final hair = Color(_hairs[(h >> 3) % _hairs.length]);
    final iris = Color(_irises[(h >> 6) % _irises.length]);
    final style = (h >> 9) % 3;
    final cell = size.width / 8;
    final paint = Paint()..isAntiAlias = false;
    void fill(int x, int y, Color color, {int w = 1}) {
      paint.color = color;
      canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, w * cell, cell), paint);
    }

    for (var y = 0; y < 8; y++) {
      fill(0, y, skin, w: 8);
    }
    fill(0, 0, hair, w: 8);
    fill(0, 1, hair, w: 8);
    switch (style) {
      case 0:
        fill(0, 2, hair);
        fill(7, 2, hair);
      case 1:
        fill(0, 2, hair, w: 3);
        fill(5, 2, hair, w: 3);
      default:
        for (final y in [2, 3]) {
          fill(0, y, hair);
          fill(7, y, hair);
        }
    }
    fill(1, 4, Colors.white);
    fill(2, 4, iris);
    fill(5, 4, iris);
    fill(6, 4, Colors.white);
    fill(3, 5, Color.lerp(skin, Colors.black, 0.15)!, w: 2);
    fill(2, 6, Color.lerp(skin, Colors.black, 0.35)!, w: 4);
  }

  @override
  bool shouldRepaint(_HeadPainter old) => old.uuid != uuid;
}

class LevelBars extends StatelessWidget {
  const LevelBars({super.key, required this.level, this.steps = 5});

  final double level;
  final int steps;

  @override
  Widget build(BuildContext context) {
    final lit = litBars(level, steps);
    return _Cells(
      count: steps,
      height: 14,
      isLit: (i) => i < lit,
      litColor: _green,
      unlitColor: const Color(0xFFB4B4B4),
    );
  }
}

class _Cells extends StatelessWidget {
  const _Cells({
    required this.count,
    required this.height,
    required this.isLit,
    required this.litColor,
    required this.unlitColor,
  });

  final int count;
  final double height;
  final bool Function(int) isLit;
  final Color litColor;
  final Color unlitColor;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < count; i++)
          Container(
            width: 10,
            height: height,
            margin: const EdgeInsets.only(right: 2),
            decoration: BoxDecoration(
              color: isLit(i) ? litColor : unlitColor,
              border: Border.all(color: const Color(0xFF535353)),
            ),
          ),
      ],
    ),
  );
}

class SpeakerCard extends StatelessWidget {
  const SpeakerCard({
    super.key,
    required this.uuid,
    required this.name,
    required this.level,
    this.pan,
    this.gain,
    this.group = false,
    this.self = false,
    this.skin,
  });

  final String uuid;
  final String name;
  final double level;
  final double? pan;
  final double? gain;
  final bool group;
  final bool self;
  final String? skin;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final steps = MediaQuery.disableAnimationsOf(context) ? 3 : 5;
    final fraction = gain == null ? null : distanceFraction(gain!);
    final distance = fraction == null
        ? null
        : fraction < 1 / 3
        ? l.distanceClose
        : fraction < 2 / 3
        ? l.distanceMedium
        : l.distanceFar;
    final direction = pan == null
        ? null
        : pan! < -0.25
        ? l.directionLeft
        : pan! > 0.25
        ? l.directionRight
        : l.directionCenter;
    final detail = [
      if (self) l.youAreHeard,
      if (group) l.groupLabel,
      ?distance,
      ?direction,
    ];
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: [name, ...detail].join(', '),
      child: Container(
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: self ? const Color(0xFFCFE6C2) : const Color(0xFFB2B2B2),
          border: const Border(
            top: BorderSide(color: Color(0xFF535353), width: 3),
            left: BorderSide(color: Color(0xFF535353), width: 3),
            right: BorderSide(color: Color(0xFFF4F4F4), width: 3),
            bottom: BorderSide(color: Color(0xFFF4F4F4), width: 3),
          ),
        ),
        child: Row(
          children: [
            PixelHead(uuid: uuid, size: 48, skin: skin),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        self ? l.youLabel : name,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (self) _Tag(l.youLabel.toUpperCase(), dark: true),
                      if (group) _Tag(l.groupLabel),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      LevelBars(level: level, steps: steps),
                      if (gain != null && !self)
                        _Cells(
                          count: 5,
                          height: 8,
                          isLit: (i) => i < proximityCells(gain!),
                          litColor: const Color(0xFF2F4F9A),
                          unlitColor: const Color(0xFFD4D4D4),
                        ),
                      if (pan != null)
                        _Cells(
                          count: 5,
                          height: 8,
                          isLit: (i) => i == panCell(pan!),
                          litColor: const Color(0xFF232323),
                          unlitColor: const Color(0xFFD4D4D4),
                        ),
                      if (self)
                        Text(l.youAreHeard)
                      else if (distance != null)
                        Text(distance),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, {this.dark = false});

  final String text;
  final bool dark;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    color: dark ? const Color(0xFF232323) : const Color(0xFF4C4879),
    child: Text(
      text,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 12,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class RosterChip extends StatelessWidget {
  const RosterChip({
    super.key,
    required this.uuid,
    required this.name,
    this.skin,
  });

  final String uuid;
  final String name;
  final String? skin;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: const BoxDecoration(
      color: Color(0xFFD4D4D4),
      border: Border(
        top: BorderSide(color: Color(0xFFF4F4F4), width: 2),
        left: BorderSide(color: Color(0xFFF4F4F4), width: 2),
        right: BorderSide(color: _gray, width: 2),
        bottom: BorderSide(color: _gray, width: 2),
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PixelHead(uuid: uuid, size: 24, skin: skin),
        const SizedBox(width: 6),
        Flexible(child: Text(name)),
        const SizedBox(width: 4),
      ],
    ),
  );
}

class MicModeSwitch extends StatelessWidget {
  const MicModeSwitch({
    super.key,
    required this.openMic,
    required this.onChanged,
  });

  final bool openMic;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Semantics(
      container: true,
      label: l.micMode,
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: const Color(0xFF232323), width: 2),
        ),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _ModeCell(
                  key: const Key('micModeOpen'),
                  label: l.micModeOpen,
                  selected: openMic,
                  onTap: () => onChanged(true),
                ),
              ),
              Container(width: 2, color: const Color(0xFF232323)),
              Expanded(
                child: _ModeCell(
                  key: const Key('micModePtt'),
                  label: l.micModePtt,
                  selected: !openMic,
                  onTap: () => onChanged(false),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeCell extends StatelessWidget {
  const _ModeCell({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    inMutuallyExclusiveGroup: true,
    excludeSemantics: true,
    label: label,
    onTap: onTap,
    child: Material(
      color: selected ? const Color(0xFF4C4879) : const Color(0xFFD4D4D4),
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (selected) ...[
                  const Icon(Icons.check, size: 18, color: Colors.white),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: selected ? Colors.white : const Color(0xFF232323),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
