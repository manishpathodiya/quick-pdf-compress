import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SnapPdfApp());
}

enum DocFilter { original, magicColor, bwScan, hdSharpen }

class SnapPdfApp extends StatelessWidget {
  const SnapPdfApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SnapPDF & KB',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}

class _ProcessRequest {
  final Uint8List bytes;
  final int targetKb;
  final bool autoCrop;
  final bool compress;
  final DocFilter filter;
  final int rotateTurns;

  const _ProcessRequest(
    this.bytes, {
    this.targetKb = 220,
    this.autoCrop = false,
    this.compress = true,
    this.filter = DocFilter.original,
    this.rotateTurns = 0,
  });
}

/// Smart Edge + Border Difference Auto-Crop (works even on light tables)
img.Image _autoCropDocument(img.Image src) {
  final img.Image oriented = img.bakeOrientation(src);
  if (oriented.width < 120 || oriented.height < 120) return oriented;

  final int sampleW = oriented.width > 300 ? 300 : oriented.width;
  final img.Image small = img.copyResize(oriented, width: sampleW);
  final int w = small.width;
  final int h = small.height;

  // Compute grayscale luminance grid
  final List<double> lum = List<double>.filled(w * h, 0);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final p = small.getPixel(x, y);
      lum[y * w + x] = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
    }
  }

  // Border average luminance & color
  double bgR = 0, bgG = 0, bgB = 0;
  int bgCount = 0;
  for (int x = 0; x < w; x++) {
    final pTop = small.getPixel(x, 0);
    final pBot = small.getPixel(x, h - 1);
    bgR += pTop.r + pBot.r;
    bgG += pTop.g + pBot.g;
    bgB += pTop.b + pBot.b;
    bgCount += 2;
  }
  for (int y = 1; y < h - 1; y++) {
    final pLeft = small.getPixel(0, y);
    final pRight = small.getPixel(w - 1, y);
    bgR += pLeft.r + pRight.r;
    bgG += pLeft.g + pRight.g;
    bgB += pLeft.b + pRight.b;
    bgCount += 2;
  }
  bgR /= bgCount;
  bgG /= bgCount;
  bgB /= bgCount;

  // Detect strong edges (gradient) OR color difference from border
  bool isDocPixel(int x, int y) {
    final p = small.getPixel(x, y);
    final colorDiff =
        (p.r - bgR).abs() + (p.g - bgG).abs() + (p.b - bgB).abs();
    if (colorDiff > 42) return true;

    if (x > 0 && x < w - 1 && y > 0 && y < h - 1) {
      final gx = (lum[y * w + (x + 1)] - lum[y * w + (x - 1)]).abs();
      final gy = (lum[(y + 1) * w + x] - lum[(y - 1) * w + x]).abs();
      if (gx + gy > 22) return true;
    }
    return false;
  }

  int top = 0;
  for (int y = 2; y < h - 2; y++) {
    int count = 0;
    for (int x = 2; x < w - 2; x++) {
      if (isDocPixel(x, y)) count++;
    }
    if (count > w * 0.14) {
      top = y;
      break;
    }
  }

  int bottom = h - 1;
  for (int y = h - 3; y >= top; y--) {
    int count = 0;
    for (int x = 2; x < w - 2; x++) {
      if (isDocPixel(x, y)) count++;
    }
    if (count > w * 0.14) {
      bottom = y;
      break;
    }
  }

  int left = 0;
  for (int x = 2; x < w - 2; x++) {
    int count = 0;
    for (int y = top; y <= bottom; y++) {
      if (isDocPixel(x, y)) count++;
    }
    if (count > (bottom - top + 1) * 0.14) {
      left = x;
      break;
    }
  }

  int right = w - 1;
  for (int x = w - 3; x >= left; x--) {
    int count = 0;
    for (int y = top; y <= bottom; y++) {
      if (isDocPixel(x, y)) count++;
    }
    if (count > (bottom - top + 1) * 0.14) {
      right = x;
      break;
    }
  }

  // Slight inward trim to remove outer shadow edge cleanly
  final int trimX = (w * 0.008).round();
  final int trimY = (h * 0.008).round();
  left = (left + trimX).clamp(0, w - 1);
  right = (right - trimX).clamp(left + 1, w - 1);
  top = (top + trimY).clamp(0, h - 1);
  bottom = (bottom - trimY).clamp(top + 1, h - 1);

  final double cropWRatio = (right - left + 1) / w;
  final double cropHRatio = (bottom - top + 1) / h;

  if (cropWRatio < 0.30 || cropHRatio < 0.30) return oriented;
  if (cropWRatio * cropHRatio > 0.97) return oriented;

  final double scaleX = oriented.width / w;
  final double scaleY = oriented.height / h;

  final int origX = (left * scaleX).round().clamp(0, oriented.width - 1);
  final int origY = (top * scaleY).round().clamp(0, oriented.height - 1);
  final int origW = ((right - left + 1) * scaleX)
      .round()
      .clamp(1, oriented.width - origX);
  final int origH = ((bottom - top + 1) * scaleY)
      .round()
      .clamp(1, oriented.height - origY);

  return img.copyCrop(oriented, x: origX, y: origY, width: origW, height: origH);
}

img.Image _applyFilter(img.Image src, DocFilter filter) {
  switch (filter) {
    case DocFilter.original:
      return src;
    case DocFilter.magicColor:
      return img.adjustColor(
        src,
        contrast: 1.35,
        brightness: 1.08,
        saturation: 1.25,
      );
    case DocFilter.bwScan:
      final gray = img.grayscale(src);
      return img.adjustColor(gray, contrast: 1.75, brightness: 1.12);
    case DocFilter.hdSharpen:
      final sharp = img.convolution(
        src,
        filter: [0, -1, 0, -1, 5, -1, 0, -1, 0],
      );
      return img.adjustColor(sharp, contrast: 1.15, brightness: 1.04);
  }
}

Uint8List _processImage(_ProcessRequest req) {
  final img.Image? decoded = img.decodeImage(req.bytes);
  if (decoded == null) {
    throw Exception('Image read nahi ho paayi.');
  }

  img.Image working =
      req.autoCrop ? _autoCropDocument(decoded) : img.bakeOrientation(decoded);

  if (req.rotateTurns % 4 != 0) {
    working = img.copyRotate(working, angle: (req.rotateTurns % 4) * 90);
  }

  working = _applyFilter(working, req.filter);

  if (!req.compress) {
    return img.encodeJpg(working, quality: 92);
  }

  final int targetBytes = req.targetKb * 1024;
  int quality = 88;
  Uint8List output = img.encodeJpg(working, quality: quality);

  int attempts = 0;
  while (output.lengthInBytes > targetBytes && attempts < 18) {
    attempts++;
    if (quality > 28) {
      quality -= 12;
    } else if (working.width > 240) {
      final int newWidth = (working.width * 0.78).round();
      working = img.copyResize(working, width: newWidth);
      quality = 62;
    } else {
      quality = (quality - 6).clamp(10, 100);
      output = img.encodeJpg(working, quality: quality);
      break;
    }
    output = img.encodeJpg(working, quality: quality);
  }

  return output;
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  void _openTool(BuildContext context, Widget screen) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'SnapPDF & KB',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        centerTitle: false,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [colorScheme.primary, colorScheme.primaryContainer],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              children: [
                const Icon(Icons.bolt_rounded, color: Colors.white, size: 38),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'All Tools Ready Offline',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Auto-Crop, Magic Scan, Gallery Download aur PDF — sab ek hi screen par.',
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.92),
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'Saare Features',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          GridView.count(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: 0.95,
            children: [
              _FeatureCard(
                icon: Icons.crop_free_rounded,
                color: Colors.teal,
                title: 'Auto-Crop & Scan',
                subtitle: 'Background hatao + Magic Color / B&W',
                onTap: () => _openTool(
                  context,
                  const PhotoCompressorScreen(
                    title: 'Auto-Crop & Editor',
                    initialAutoCrop: true,
                    compressEnabled: false,
                  ),
                ),
              ),
              _FeatureCard(
                icon: Icons.compress_rounded,
                color: Colors.indigo,
                title: 'Photo KB Compress',
                subtitle: '50, 100, 200, 500 KB (Forms ke liye)',
                onTap: () => _openTool(
                  context,
                  const PhotoCompressorScreen(
                    title: 'Photo KB Compressor',
                    initialAutoCrop: false,
                    compressEnabled: true,
                  ),
                ),
              ),
              _FeatureCard(
                icon: Icons.picture_as_pdf_rounded,
                color: Colors.deepOrange,
                title: 'Photo to PDF',
                subtitle: 'Multiple photos se A4 PDF banao',
                onTap: () => _openTool(
                  context,
                  const ImageToPdfScreen(
                    title: 'Photo to PDF',
                    initialAutoCrop: true,
                    initialCompress: false,
                  ),
                ),
              ),
              _FeatureCard(
                icon: Icons.speed_rounded,
                color: Colors.purple,
                title: 'Small PDF Mode',
                subtitle: 'Auto-Crop + kam size PDF (fast upload)',
                onTap: () => _openTool(
                  context,
                  const ImageToPdfScreen(
                    title: 'Small PDF Mode',
                    initialAutoCrop: true,
                    initialCompress: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: Colors.indigo,
                child: Icon(Icons.auto_fix_high, color: Colors.white),
              ),
              title: const Text(
                'Auto-Crop + Magic Scan + KB',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: const Text(
                'Document crop, enhance aur 100/200 KB compress ek saath',
              ),
              trailing: const Icon(Icons.arrow_forward_ios, size: 16),
              onTap: () => _openTool(
                context,
                const PhotoCompressorScreen(
                  title: 'Auto-Crop + KB Compress',
                  initialAutoCrop: true,
                  compressEnabled: true,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FeatureCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _FeatureCard({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 1.5,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 24,
                backgroundColor: color.withOpacity(0.14),
                child: Icon(icon, color: color, size: 28),
              ),
              const Spacer(),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class PhotoCompressorScreen extends StatefulWidget {
  final String title;
  final bool initialAutoCrop;
  final bool compressEnabled;

  const PhotoCompressorScreen({
    super.key,
    required this.title,
    this.initialAutoCrop = true,
    this.compressEnabled = true,
  });

  @override
  State<PhotoCompressorScreen> createState() => _PhotoCompressorScreenState();
}

class _PhotoCompressorScreenState extends State<PhotoCompressorScreen> {
  final ImagePicker _picker = ImagePicker();
  final List<int> _presetKb = [50, 100, 200, 500];

  File? _originalFile;
  int _originalSize = 0;
  int _selectedTargetKb = 100;
  late bool _autoCrop;
  late bool _compress;
  DocFilter _selectedFilter = DocFilter.magicColor;
  int _rotateTurns = 0;

  File? _processedFile;
  int _processedSize = 0;
  bool _isProcessing = false;

  @override
  void initState() {
    super.initState();
    _autoCrop = widget.initialAutoCrop;
    _compress = widget.compressEnabled;
    if (!widget.initialAutoCrop) {
      _selectedFilter = DocFilter.original;
    }
  }

  Future<void> _pickPhoto(ImageSource source) async {
    final XFile? picked = await _picker.pickImage(source: source);
    if (picked == null) return;

    final file = File(picked.path);
    final size = await file.length();
    if (!mounted) return;

    setState(() {
      _originalFile = file;
      _originalSize = size;
      _processedFile = null;
      _processedSize = 0;
      _rotateTurns = 0;
    });
  }

  Future<void> _processPhoto() async {
    if (_originalFile == null) return;
    setState(() => _isProcessing = true);

    try {
      final rawBytes = await _originalFile!.readAsBytes();
      final resultBytes = await compute(
        _processImage,
        _ProcessRequest(
          rawBytes,
          targetKb: _selectedTargetKb,
          autoCrop: _autoCrop,
          compress: _compress,
          filter: _selectedFilter,
          rotateTurns: _rotateTurns,
        ),
      );

      final dir = await getTemporaryDirectory();
      final fileName =
          'SnapPDF_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final outFile = File('${dir.path}/$fileName');
      await outFile.writeAsBytes(resultBytes);

      if (!mounted) return;
      setState(() {
        _processedFile = outFile;
        _processedSize = resultBytes.lengthInBytes;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e')),
      );
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _downloadToGallery() async {
    if (_processedFile == null) return;
    try {
      await Gal.putImage(_processedFile!.path, album: 'SnapPDF');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Photo Gallery (SnapPDF album) mein save ho gayi!'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save karne mein error: $e')),
      );
    }
  }

  Future<void> _saveSinglePdf() async {
    if (_processedFile == null) return;
    try {
      final bytes = await _processedFile!.readAsBytes();
      final pdf = pw.Document();
      final pwImage = pw.MemoryImage(bytes);
      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(16),
          build: (_) => pw.Center(child: pw.Image(pwImage, fit: pw.BoxFit.contain)),
        ),
      );
      final pdfBytes = await pdf.save();
      final dir = await getTemporaryDirectory();
      final pdfFile = File(
        '${dir.path}/SnapPDF_${DateTime.now().millisecondsSinceEpoch}.pdf',
      );
      await pdfFile.writeAsBytes(pdfBytes);
      await Share.shareXFiles([XFile(pdfFile.path)], text: 'SnapPDF Document');
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('PDF error: $e')),
      );
    }
  }

  Future<void> _shareProcessed() async {
    if (_processedFile == null) return;
    await Share.shareXFiles(
      [XFile(_processedFile!.path)],
      text: 'Processed with SnapPDF & KB',
    );
  }

  String _formatSize(int bytes) {
    final kb = bytes / 1024;
    if (kb >= 1024) return '${(kb / 1024).toStringAsFixed(2)} MB';
    return '${kb.toStringAsFixed(1)} KB';
  }

  String _filterName(DocFilter f) {
    switch (f) {
      case DocFilter.original:
        return 'Original';
      case DocFilter.magicColor:
        return 'Magic Color';
      case DocFilter.bwScan:
        return 'B&W Scan';
      case DocFilter.hdSharpen:
        return 'HD Sharpen';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    '1. Photo / Document Chuno',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  if (_originalFile != null) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(
                        _originalFile!,
                        height: 180,
                        fit: BoxFit.contain,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Original Size: ${_formatSize(_originalSize)}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isProcessing
                              ? null
                              : () => _pickPhoto(ImageSource.gallery),
                          icon: const Icon(Icons.photo_library_outlined),
                          label: const Text('Gallery'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isProcessing
                              ? null
                              : () => _pickPhoto(ImageSource.camera),
                          icon: const Icon(Icons.camera_alt_outlined),
                          label: const Text('Camera'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    '2. Filters & Tools',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: DocFilter.values.map((f) {
                      return ChoiceChip(
                        label: Text(_filterName(f)),
                        selected: _selectedFilter == f,
                        onSelected: _isProcessing
                            ? null
                            : (_) => setState(() => _selectedFilter = f),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: _isProcessing
                            ? null
                            : () => setState(() => _rotateTurns++),
                        icon: const Icon(Icons.rotate_right),
                        label: Text('Rotate (${(_rotateTurns % 4) * 90}°)'),
                      ),
                    ],
                  ),
                  const Divider(height: 20),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Smart Auto-Crop Document'),
                    subtitle: const Text(
                      'Edges & shadows detect karke background hatayega',
                    ),
                    value: _autoCrop,
                    onChanged: _isProcessing
                        ? null
                        : (val) => setState(() => _autoCrop = val),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('KB Compress Mode'),
                    subtitle: const Text('Target KB size par compress karega'),
                    value: _compress,
                    onChanged: _isProcessing
                        ? null
                        : (val) => setState(() => _compress = val),
                  ),
                  if (_compress) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      children: _presetKb.map((kb) {
                        return ChoiceChip(
                          label: Text('$kb KB'),
                          selected: _selectedTargetKb == kb,
                          onSelected: _isProcessing
                              ? null
                              : (_) => setState(() => _selectedTargetKb = kb),
                        );
                      }).toList(),
                    ),
                  ],
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: (_originalFile == null || _isProcessing)
                        ? null
                        : _processPhoto,
                    icon: _isProcessing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_fix_high),
                    label: Text(
                      _isProcessing ? 'Process ho raha hai...' : 'Apply & Process',
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_processedFile != null) ...[
            const SizedBox(height: 12),
            Card(
              color: Colors.green.shade50,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Ready! Processed Document',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.green,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(
                        _processedFile!,
                        height: 220,
                        fit: BoxFit.contain,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Before: ${_formatSize(_originalSize)}  ->  After: ${_formatSize(_processedSize)}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _downloadToGallery,
                      icon: const Icon(Icons.download_rounded),
                      label: const Text('Download to Gallery'),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _saveSinglePdf,
                            icon: const Icon(Icons.picture_as_pdf),
                            label: const Text('Save as PDF'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _shareProcessed,
                            icon: const Icon(Icons.share),
                            label: const Text('Share'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class ImageToPdfScreen extends StatefulWidget {
  final String title;
  final bool initialAutoCrop;
  final bool initialCompress;

  const ImageToPdfScreen({
    super.key,
    required this.title,
    this.initialAutoCrop = true,
    this.initialCompress = true,
  });

  @override
  State<ImageToPdfScreen> createState() => _ImageToPdfScreenState();
}

class _ImageToPdfScreenState extends State<ImageToPdfScreen> {
  final ImagePicker _picker = ImagePicker();
  final List<File> _selectedImages = [];
  late bool _autoCropPages;
  late bool _compressPages;
  DocFilter _pdfFilter = DocFilter.magicColor;
  bool _isGenerating = false;
  File? _generatedPdf;
  int _pdfSize = 0;

  @override
  void initState() {
    super.initState();
    _autoCropPages = widget.initialAutoCrop;
    _compressPages = widget.initialCompress;
  }

  Future<void> _pickImages() async {
    final List<XFile> picked = await _picker.pickMultiImage();
    if (picked.isEmpty) return;
    if (!mounted) return;

    setState(() {
      _selectedImages.addAll(picked.map((x) => File(x.path)));
      _generatedPdf = null;
    });
  }

  Future<void> _generatePdf() async {
    if (_selectedImages.isEmpty) return;
    setState(() => _isGenerating = true);

    try {
      final pdf = pw.Document();

      for (final file in _selectedImages) {
        Uint8List bytes = await file.readAsBytes();
        bytes = await compute(
          _processImage,
          _ProcessRequest(
            bytes,
            targetKb: 220,
            autoCrop: _autoCropPages,
            compress: _compressPages,
            filter: _pdfFilter,
          ),
        );
        final pwImage = pw.MemoryImage(bytes);
        pdf.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.all(16),
            build: (_) =>
                pw.Center(child: pw.Image(pwImage, fit: pw.BoxFit.contain)),
          ),
        );
      }

      final pdfBytes = await pdf.save();
      final dir = await getTemporaryDirectory();
      final fileName =
          'SnapPDF_${DateTime.now().millisecondsSinceEpoch}.pdf';
      final outFile = File('${dir.path}/$fileName');
      await outFile.writeAsBytes(pdfBytes);

      if (!mounted) return;
      setState(() {
        _generatedPdf = outFile;
        _pdfSize = pdfBytes.lengthInBytes;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('PDF banane mein error: $e')),
      );
    } finally {
      if (mounted) setState(() => _isGenerating = false);
    }
  }

  Future<void> _sharePdf() async {
    if (_generatedPdf == null) return;
    await Share.shareXFiles(
      [XFile(_generatedPdf!.path)],
      text: 'PDF created with SnapPDF & KB',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Selected Photos (${_selectedImages.length})',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (_selectedImages.isNotEmpty)
                        TextButton(
                          onPressed: _isGenerating
                              ? null
                              : () => setState(() {
                                    _selectedImages.clear();
                                    _generatedPdf = null;
                                  }),
                          child: const Text('Clear All'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_selectedImages.isNotEmpty) ...[
                    SizedBox(
                      height: 92,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _selectedImages.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (context, index) {
                          return Stack(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.file(
                                  _selectedImages[index],
                                  width: 76,
                                  height: 92,
                                  fit: BoxFit.cover,
                                ),
                              ),
                              Positioned(
                                top: 2,
                                right: 2,
                                child: GestureDetector(
                                  onTap: () => setState(() {
                                    _selectedImages.removeAt(index);
                                    _generatedPdf = null;
                                  }),
                                  child: const CircleAvatar(
                                    radius: 11,
                                    backgroundColor: Colors.black87,
                                    child: Icon(
                                      Icons.close,
                                      size: 14,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  OutlinedButton.icon(
                    onPressed: _isGenerating ? null : _pickImages,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    label: const Text('Photos Add Karo'),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Original'),
                        selected: _pdfFilter == DocFilter.original,
                        onSelected: _isGenerating
                            ? null
                            : (_) =>
                                setState(() => _pdfFilter = DocFilter.original),
                      ),
                      ChoiceChip(
                        label: const Text('Magic Color'),
                        selected: _pdfFilter == DocFilter.magicColor,
                        onSelected: _isGenerating
                            ? null
                            : (_) => setState(
                                () => _pdfFilter = DocFilter.magicColor),
                      ),
                      ChoiceChip(
                        label: const Text('B&W Scan'),
                        selected: _pdfFilter == DocFilter.bwScan,
                        onSelected: _isGenerating
                            ? null
                            : (_) =>
                                setState(() => _pdfFilter = DocFilter.bwScan),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Smart Auto-Crop Document'),
                    value: _autoCropPages,
                    onChanged: _isGenerating
                        ? null
                        : (val) => setState(() => _autoCropPages = val),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Small PDF Size Mode'),
                    value: _compressPages,
                    onChanged: _isGenerating
                        ? null
                        : (val) => setState(() => _compressPages = val),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: (_selectedImages.isEmpty || _isGenerating)
                        ? null
                        : _generatePdf,
                    icon: _isGenerating
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.picture_as_pdf),
                    label: Text(
                      _isGenerating ? 'PDF ban raha hai...' : 'Create PDF',
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_generatedPdf != null) ...[
            const SizedBox(height: 12),
            Card(
              color: Colors.green.shade50,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'PDF Taiyaar Hai!',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.green,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Total Pages: ${_selectedImages.length}  |  Size: ${(_pdfSize / 1024).toStringAsFixed(1)} KB',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _sharePdf,
                      icon: const Icon(Icons.share),
                      label: const Text('PDF Save ya Share Karo'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
