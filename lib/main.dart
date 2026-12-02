// Mask Studio - video/photo se mask lagao aur transparent PNG nikalo
//
// pubspec.yaml dependencies:
//   video_player: ^2.8.0
//   image_picker: ^1.0.7
//   video_thumbnail: ^0.5.3
//   path_provider: ^2.1.2
//   gal: ^2.3.0
//
// Android: android/app/build.gradle mein minSdkVersion 24 rakhein.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import 'package:video_thumbnail/video_thumbnail.dart';

void main() => runApp(const MaskStudioApp());

class MaskStudioApp extends StatelessWidget {
  const MaskStudioApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Mask Studio',
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(useMaterial3: true),
        home: const EditorPage(),
      );
}

// ---------------------------------------------------------------- MODEL

enum MaskType {
  linear,
  mirror,
  roundCorners,
  circle,
  rectangle,
  heart,
  star,
  triangle,
  diamond,
  hexagon,
}

extension MaskTypeLabel on MaskType {
  String get label => switch (this) {
        MaskType.linear => 'Linear',
        MaskType.mirror => 'Mirror',
        MaskType.roundCorners => 'Round Corners',
        MaskType.circle => 'Circle',
        MaskType.rectangle => 'Rectangle',
        MaskType.heart => 'Heart',
        MaskType.star => 'Star',
        MaskType.triangle => 'Triangle',
        MaskType.diamond => 'Diamond',
        MaskType.hexagon => 'Hexagon',
      };
}

/// Sab values normalized hain (0..1), is liye preview aur full-res export
/// dono mein same result aata hai.
class MaskModel {
  final MaskType type;
  final double cx, cy; // center
  final double w, h; // size (frame ke hisaab se)
  final double rotation; // radians
  final double feather; // 0..1
  final double opacity; // 0..1
  final double corner; // rectangle ke corners 0..1
  final bool inverted;

  const MaskModel({
    this.type = MaskType.circle,
    this.cx = 0.5,
    this.cy = 0.5,
    this.w = 0.5,
    this.h = 0.5,
    this.rotation = 0,
    this.feather = 0,
    this.opacity = 1,
    this.corner = 0.15,
    this.inverted = false,
  });

  MaskModel copyWith({
    MaskType? type,
    double? cx,
    double? cy,
    double? w,
    double? h,
    double? rotation,
    double? feather,
    double? opacity,
    double? corner,
    bool? inverted,
  }) =>
      MaskModel(
        type: type ?? this.type,
        cx: cx ?? this.cx,
        cy: cy ?? this.cy,
        w: w ?? this.w,
        h: h ?? this.h,
        rotation: rotation ?? this.rotation,
        feather: feather ?? this.feather,
        opacity: opacity ?? this.opacity,
        corner: corner ?? this.corner,
        inverted: inverted ?? this.inverted,
      );
}

// ---------------------------------------------------------------- SHAPES

Path _polygon(List<Offset> pts) {
  final p = Path()..moveTo(pts.first.dx, pts.first.dy);
  for (final o in pts.skip(1)) {
    p.lineTo(o.dx, o.dy);
  }
  return p..close();
}

Path _localShape(MaskModel m, Rect r, double big) {
  final rx = r.width / 2, ry = r.height / 2;
  switch (m.type) {
    case MaskType.circle:
      return Path()..addOval(r);
    case MaskType.rectangle:
    case MaskType.roundCorners:
      return Path()
        ..addRRect(RRect.fromRectAndRadius(
            r, Radius.circular(m.corner * math.min(r.width, r.height) / 2)));
    case MaskType.heart:
      final p = Path()..moveTo(0, r.bottom);
      p.cubicTo(r.left - r.width * 0.1, r.top + r.height * 0.65,
          r.left, r.top - r.height * 0.05, 0, r.top + r.height * 0.28);
      p.cubicTo(r.right, r.top - r.height * 0.05,
          r.right + r.width * 0.1, r.top + r.height * 0.65, 0, r.bottom);
      return p..close();
    case MaskType.star:
      final pts = <Offset>[];
      for (int i = 0; i < 10; i++) {
        final a = -math.pi / 2 + i * math.pi / 5;
        final k = i.isEven ? 1.0 : 0.42;
        pts.add(Offset(math.cos(a) * rx * k, math.sin(a) * ry * k));
      }
      return _polygon(pts);
    case MaskType.triangle:
      return _polygon([
        Offset(0, r.top),
        Offset(r.right, r.bottom),
        Offset(r.left, r.bottom),
      ]);
    case MaskType.diamond:
      return _polygon([
        Offset(0, r.top),
        Offset(r.right, 0),
        Offset(0, r.bottom),
        Offset(r.left, 0),
      ]);
    case MaskType.hexagon:
      return _polygon([
        for (int i = 0; i < 6; i++)
          Offset(math.cos(i * math.pi / 3) * rx, math.sin(i * math.pi / 3) * ry)
      ]);
    case MaskType.linear:
      // line ke neeche wala hissa visible
      return Path()..addRect(Rect.fromLTRB(-big, 0, big, big));
    case MaskType.mirror:
      // beech ki patti visible
      return Path()..addRect(Rect.fromLTRB(-big, -ry, big, ry));
  }
}

Path buildMaskPath(MaskModel m, Size size) {
  final big = size.longestSide * 3;
  final r = Rect.fromCenter(
      center: Offset.zero, width: m.w * size.width, height: m.h * size.height);
  final local = _localShape(m, r, big);
  final matrix = Matrix4.identity()
    ..translate(m.cx * size.width, m.cy * size.height)
    ..rotateZ(m.rotation);
  Path path = local.transform(matrix.storage);
  if (m.inverted) {
    path = Path.combine(
        PathOperation.difference, Path()..addRect(Offset.zero & size), path);
  }
  return path;
}

// ---------------------------------------------------------------- EXPORT

/// Full resolution frame par mask lagata hai aur transparent PNG bytes deta hai.
Future<Uint8List> renderMaskedPng(ui.Image img, MaskModel m,
    {bool trim = false}) async {
  final size = Size(img.width.toDouble(), img.height.toDouble());
  final full = Offset.zero & size;
  final path = buildMaskPath(m, size);

  Rect crop = full;
  if (trim) {
    final pad = m.feather * size.shortestSide * 0.15 * 3;
    crop = path.getBounds().inflate(pad).intersect(full);
    if (crop.isEmpty) crop = full;
  }

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.translate(-crop.left, -crop.top);

  canvas.saveLayer(full, Paint());
  canvas.drawImage(img, Offset.zero, Paint()..filterQuality = FilterQuality.high);

  final maskPaint = Paint()
    ..blendMode = BlendMode.dstIn
    ..color = Colors.white.withOpacity(m.opacity)
    ..isAntiAlias = true;
  if (m.feather > 0) {
    maskPaint.maskFilter = MaskFilter.blur(
        BlurStyle.normal, m.feather * size.shortestSide * 0.15);
  }
  canvas.drawPath(path, maskPaint);
  canvas.restore();

  final out = await recorder
      .endRecording()
      .toImage(crop.width.round(), crop.height.round());
  final data = await out.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

// ---------------------------------------------------------------- PREVIEW OVERLAY

class MaskOverlayPainter extends CustomPainter {
  final MaskModel mask;
  MaskOverlayPainter(this.mask);

  @override
  void paint(Canvas canvas, Size size) {
    final visible = buildMaskPath(mask, size);
    final outside = Path.combine(
        PathOperation.difference, Path()..addRect(Offset.zero & size), visible);
    canvas.drawPath(outside, Paint()..color = Colors.black.withOpacity(0.65));
    canvas.drawPath(
        visible,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.white);
  }

  @override
  bool shouldRepaint(MaskOverlayPainter old) => old.mask != mask;
}

// ---------------------------------------------------------------- EDITOR

class EditorPage extends StatefulWidget {
  const EditorPage({super.key});
  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final _picker = ImagePicker();
  MaskModel mask = const MaskModel();
  bool trim = true;
  bool busy = false;

  String? path;
  bool isVideo = false;
  VideoPlayerController? video;
  double videoMs = 0; // slider position

  // gesture start values
  double _sw = 0.5, _sh = 0.5, _sr = 0;

  @override
  void dispose() {
    video?.dispose();
    super.dispose();
  }

  Future<void> pickMedia() async {
    final f = await _picker.pickMedia();
    if (f == null) return;
    video?.dispose();
    video = null;
    final lower = f.path.toLowerCase();
    final vid = ['.mp4', '.mov', '.mkv', '.webm', '.3gp', '.avi']
        .any((e) => lower.endsWith(e));
    if (vid) {
      final c = VideoPlayerController.file(File(f.path));
      await c.initialize();
      await c.setLooping(true);
      video = c;
    }
    setState(() {
      path = f.path;
      isVideo = vid;
      videoMs = 0;
      mask = const MaskModel();
    });
  }

  Future<void> exportPng() async {
    if (path == null) return;
    setState(() => busy = true);
    try {
      Uint8List frameBytes;
      if (isVideo) {
        await video!.pause();
        final data = await VideoThumbnail.thumbnailData(
          video: path!,
          imageFormat: ImageFormat.PNG,
          timeMs: video!.value.position.inMilliseconds,
          quality: 100, // maxWidth/maxHeight nahi diya = original resolution
        );
        if (data == null) throw 'Frame nahi nikla';
        frameBytes = data;
      } else {
        frameBytes = await File(path!).readAsBytes();
      }
      final img = await decodeImageFromList(frameBytes);
      final png = await renderMaskedPng(img, mask, trim: trim);

      final dir = await getTemporaryDirectory();
      final file = File(
          '${dir.path}/mask_${DateTime.now().millisecondsSinceEpoch}.png');
      await file.writeAsBytes(png);
      final granted = await Gal.requestAccess();
      if (!granted) {
        throw 'Gallery permission nahi mili. Phone Settings > Apps > '
            'Mask Studio > Permissions mein Storage allow karein.';
      }
      await Gal.putImage(file.path);
      _toast('PNG gallery mein save ho gayi (${img.width}x${img.height})');
    } catch (e) {
      _toast('Error: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _toast(String s) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(s)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      bottomNavigationBar: const SafeArea(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 6),
          child: Text(
            'CREATED BY MUHAMMAD ALI',
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 11, letterSpacing: 2, color: Colors.white54),
          ),
        ),
      ),
      appBar: AppBar(title: const Text('Mask Studio'), actions: [
        IconButton(
            onPressed: pickMedia, icon: const Icon(Icons.video_library)),
      ]),
      body: path == null
          ? Center(
              child: FilledButton.icon(
                  onPressed: pickMedia,
                  icon: const Icon(Icons.add),
                  label: const Text('Video ya Photo chunein')))
          : Column(children: [
              Expanded(child: _preview()),
              if (isVideo) _seekBar(),
              _shapeList(),
              Expanded(child: _controls()),
            ]),
    );
  }

  Widget _preview() {
    final aspect = isVideo ? video!.value.aspectRatio : null;
    final media = isVideo
        ? VideoPlayer(video!)
        : Image.file(File(path!), fit: BoxFit.contain);

    return Center(
      child: LayoutBuilder(builder: (context, box) {
        Widget stack(Size size) => GestureDetector(
              onScaleStart: (_) {
                _sw = mask.w;
                _sh = mask.h;
                _sr = mask.rotation;
              },
              onScaleUpdate: (d) => setState(() {
                mask = mask.copyWith(
                  cx: (mask.cx + d.focalPointDelta.dx / size.width)
                      .clamp(0.0, 1.0),
                  cy: (mask.cy + d.focalPointDelta.dy / size.height)
                      .clamp(0.0, 1.0),
                  w: (_sw * d.scale).clamp(0.05, 3.0),
                  h: (_sh * d.scale).clamp(0.05, 3.0),
                  rotation: _sr + d.rotation,
                );
              }),
              child: Stack(fit: StackFit.expand, children: [
                media,
                CustomPaint(painter: MaskOverlayPainter(mask)),
              ]),
            );

        if (aspect != null) {
          return AspectRatio(
              aspectRatio: aspect,
              child: LayoutBuilder(
                  builder: (_, b) => stack(Size(b.maxWidth, b.maxHeight))));
        }
        // photo: pehle size pata karni padti hai
        return FutureBuilder<ui.Image>(
          future: File(path!)
              .readAsBytes()
              .then((b) => decodeImageFromList(b)),
          builder: (_, snap) {
            if (!snap.hasData) return const CircularProgressIndicator();
            final a = snap.data!.width / snap.data!.height;
            return AspectRatio(
                aspectRatio: a,
                child: LayoutBuilder(
                    builder: (_, b) => stack(Size(b.maxWidth, b.maxHeight))));
          },
        );
      }),
    );
  }

  Widget _seekBar() {
    final total = video!.value.duration.inMilliseconds.toDouble();
    return Row(children: [
      IconButton(
        icon: Icon(video!.value.isPlaying ? Icons.pause : Icons.play_arrow),
        onPressed: () => setState(() =>
            video!.value.isPlaying ? video!.pause() : video!.play()),
      ),
      Expanded(
        child: Slider(
          value: videoMs.clamp(0, total),
          max: total,
          onChanged: (v) {
            setState(() => videoMs = v);
            video!.seekTo(Duration(milliseconds: v.round()));
          },
        ),
      ),
    ]);
  }

  Widget _shapeList() => SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          children: [
            for (final t in MaskType.values)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(t.label),
                  selected: mask.type == t,
                  onSelected: (_) => setState(() {
                    if (t == MaskType.roundCorners) {
                      // poori video frame, corners round
                      mask = mask.copyWith(
                          type: t,
                          cx: 0.5,
                          cy: 0.5,
                          w: 1.0,
                          h: 1.0,
                          rotation: 0,
                          corner: 0.25);
                    } else {
                      mask = mask.copyWith(type: t);
                    }
                  }),
                ),
              ),
          ],
        ),
      );

  Widget _slider(String name, double v, double min, double max,
          ValueChanged<double> on) =>
      Row(children: [
        SizedBox(width: 78, child: Text(name)),
        Expanded(
            child: Slider(value: v.clamp(min, max), min: min, max: max, onChanged: on)),
      ]);

  Widget _controls() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _slider('Width', mask.w, 0.05, 2,
              (v) => setState(() => mask = mask.copyWith(w: v))),
          _slider('Height', mask.h, 0.05, 2,
              (v) => setState(() => mask = mask.copyWith(h: v))),
          _slider('Rotate', mask.rotation, -math.pi, math.pi,
              (v) => setState(() => mask = mask.copyWith(rotation: v))),
          _slider('Feather', mask.feather, 0, 1,
              (v) => setState(() => mask = mask.copyWith(feather: v))),
          _slider('Opacity', mask.opacity, 0, 1,
              (v) => setState(() => mask = mask.copyWith(opacity: v))),
          if (mask.type == MaskType.rectangle ||
              mask.type == MaskType.roundCorners)
            _slider('Corners', mask.corner, 0, 1,
                (v) => setState(() => mask = mask.copyWith(corner: v))),
          SwitchListTile(
            title: const Text('Invert'),
            value: mask.inverted,
            onChanged: (v) => setState(() => mask = mask.copyWith(inverted: v)),
          ),
          SwitchListTile(
            title: const Text('Shape ke hisaab se PNG crop karo'),
            value: trim,
            onChanged: (v) => setState(() => trim = v),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: busy ? null : exportPng,
            icon: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.image),
            label: const Text('Transparent PNG export'),
          ),
        ],
      );
}
