import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:gal/gal.dart';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SnapPdfApp());
}

enum DocFilter { original, magicColor, bwScan, hdSharpen }

String _uriToPath(String uri) {
  if (uri.startsWith('file://')) {
    return Uri.parse(uri).toFilePath();
  }
  return uri;
}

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
  final double trimTop;
  final double trimBottom;
  final double trimLeft;
  final double trimRight;

  const _ProcessRequest(
    this.bytes, {
    this.targetKb = 220,
    this.autoCrop = false,
    this.compress = true,
    this.filter = DocFilter.original,
    this.rotateTurns = 0,
    this.trimTop = 0,
    this.trimBottom = 0,
    this.trimLeft = 0,
    this.trimRight = 0,
  });
}

img.Image _autoCropDocument(img.Image src) {
  final img.Image oriented = img.bakeOrientation(src);
  if (oriented.width < 120 || oriented.height < 120) return oriented;

  final int sampleW = oriented.width > 300 ? 300 : oriented.width;
  final img.Image small = img.copyResize(oriented, width: sampleW);
  final int w = small.width;
  final int h = small.height;

  final List<double> lum = List<double>.filled(w * h, 0);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final p = small.getPixel(x, y);
      lum[y * w + x] = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
    }
  }

  int top = 0;
  for (int y = 4; y < (h * 0.40).round(); y++) {
    int edgeCount = 0;
    for (int x = (w * 0.12).round(); x < (w * 0.88).round(); x++) {
      final gy = (lum[(y + 2) * w + x] - lum[(y - 2) * w + x]).abs();
      if (gy > 10) edgeCount++;
    }
    if (edgeCount > w * 0.25) {
      top = y;
      break;
    }
  }

  int bottom = h - 1;
  for (int y = h - 5; y > (h * 0.60).round(); y--) {
    int edgeCount = 0;
    for (int x = (w * 0.12).round(); x < (w * 0.88).round(); x++) {
      final gy = (lum[(y + 2) * w + x] - lum[(y - 2) * w + x]).abs();
      if (gy > 10) edgeCount++;
    }
    if (edgeCount > w * 0.25) {
      bottom = y;
      break;
    }
  }

  final int docH = (bottom - top).clamp(1, h);

  int left = 0;
  for (int x = 4; x < (w * 0.30).round(); x++) {
    int edgeCount = 0;
    for (int y = top + (docH * 0.12).round();
        y < bottom - (docH * 0.12).round();
        y++) {
      final gx = (lum[y * w + (x + 2)] - lum[y * w + (x - 2)]).abs();
      if (gx > 10) edgeCount++;
    }
    if (edgeCount > docH * 0.25) {
      left = x;
      break;
    }
  }

  int right = w - 1;
  for (int x = w - 5; x > (w * 0.70).round(); x--) {
    int edgeCount = 0;
    for (int y = top + (docH * 0.12).round();
        y < bottom - (docH * 0.12).round();
        y++) {
      final gx = (lum[y * w + (x + 2)] - lum[y * w + (x - 2)]).abs();
      if (gx > 10) edgeCount++;
    }
    if (edgeCount > docH * 0.25) {
      right = x;
      break;
    }
  }

  final int padX = (w * 0.015).round();
  final int padY = (h * 0.015).round();
  left = (left - padX).clamp(0, w - 1);
  right = (right + padX).clamp(left + 1, w - 1);
  top = (top - padY).clamp(0, h - 1);
  bottom = (bottom + padY).clamp(top + 1, h - 1);

  final double cropWRatio = (right - left + 1) / w;
  final double cropHRatio = (bottom - top + 1) / h;
  if (cropWRatio < 0.35 || cropHRatio < 0.35) return oriented;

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

img.Image _applyManualTrim(
  img.Image src,
  double topPct,
  double bottomPct,
  double leftPct,
  double rightPct,
) {
  if (topPct == 0 && bottomPct == 0 && leftPct == 0 && rightPct == 0) {
    return src;
  }
  final int x = (src.width * leftPct).round().clamp(0, src.width - 10);
  final int y = (src.height * topPct).round().clamp(0, src.height - 10);
  final int rightCut = (src.width * rightPct).round();
  final int bottomCut = (src.height * bottomPct).round();
  final int w = (src.width - x - rightCut).clamp(10, src.width - x);
  final int h = (src.height - y - bottomCut).clamp(10, src.height - y);
  return img.copyCrop(src, x: x, y: y, width: w, height: h);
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

  working = _applyManualTrim(
    working,
    req.trimTop,
    req.trimBottom,
    req.trimLeft,
    req.trimRight,
  );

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
                const Icon(
                  Icons.document_scanner_rounded,
                  color: Colors.white,
                  size: 38,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'All-in-One Offline PDF Studio',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '4-Corner AI Scan, PDF Viewer, OCR Read Aloud, Fill & Sign aur KB Compress.',
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.92),
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            'Pro Scanner & PDF Tools',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          GridView.count(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: 0.96,
            children: [
              _FeatureCard(
                icon: Icons.document_scanner_rounded,
                color: Colors.teal,
                title: 'AI 4-Corner Scan',
                subtitle: 'Adobe Scan jaisa auto-crop, perspective & filters',
                onTap: () => _openTool(context, const SmartScannerScreen()),
              ),
              _FeatureCard(
                icon: Icons.picture_as_pdf_rounded,
                color: Colors.redAccent,
                title: 'PDF Viewer & Read',
                subtitle: 'Koi bhi PDF kholo, OCR karo aur Read Aloud suno',
                onTap: () => _openTool(context, const PdfViewerReaderScreen()),
              ),
              _FeatureCard(
                icon: Icons.record_voice_over_rounded,
                color: Colors.deepPurple,
                title: 'OCR & Read Aloud',
                subtitle: 'Photo se text nikalo, copy karo aur suno',
                onTap: () => _openTool(context, const OcrReadAloudScreen()),
              ),
              _FeatureCard(
                icon: Icons.draw_rounded,
                color: Colors.blueAccent,
                title: 'Fill & Sign / Mark',
                subtitle: 'Signature, Highlighter aur Text Note lagao',
                onTap: () => _openTool(context, const AnnotateSignScreen()),
              ),
              _FeatureCard(
                icon: Icons.compress_rounded,
                color: Colors.indigo,
                title: 'Photo KB Compress',
                subtitle: '50, 100, 200, 500 KB (Sarkari Forms ke liye)',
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
                icon: Icons.collections_bookmark_rounded,
                color: Colors.deepOrange,
                title: 'Photo to PDF',
                subtitle: 'Multiple photos se A4 ya Small PDF banao',
                onTap: () => _openTool(
                  context,
                  const ImageToPdfScreen(
                    title: 'Photo to PDF',
                    initialAutoCrop: true,
                    initialCompress: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Card(
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: Colors.indigo,
                child: Icon(Icons.auto_fix_high, color: Colors.white),
              ),
              title: const Text(
                'Manual Crop + Filters + KB Combo',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: const Text(
                'Manual Trim, Magic Color, B&W Scan aur target KB ek saath',
              ),
              trailing: const Icon(Icons.arrow_forward_ios, size: 16),
              onTap: () => _openTool(
                context,
                const PhotoCompressorScreen(
                  title: 'Auto-Crop & Editor',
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
                radius: 23,
                backgroundColor: color.withOpacity(0.14),
                child: Icon(icon, color: color, size: 26),
              ),
              const Spacer(),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Google ML Kit 4-Corner Document Scanner (Adobe Scan / CamScanner Quality)
class SmartScannerScreen extends StatefulWidget {
  const SmartScannerScreen({super.key});

  @override
  State<SmartScannerScreen> createState() => _SmartScannerScreenState();
}

class _SmartScannerScreenState extends State<SmartScannerScreen> {
  List<String> _scannedImages = [];
  String? _scannedPdfPath;
  bool _isScanning = false;

  Future<void> _startScan() async {
    setState(() => _isScanning = true);
    final options = DocumentScannerOptions(
      documentFormats: const {DocumentFormat.jpeg, DocumentFormat.pdf},
      mode: ScannerMode.full,
      pageLimit: 10,
      isGalleryImport: true,
    );
    final scanner = DocumentScanner(options: options);
    try {
      final DocumentScanningResult result = await scanner.scanDocument();
      final List<String> imgs =
 (result.images ?? const <String>[]).map((p) => _uriToPath(p)).toList();        
      final String? pdfUri = result.pdf?.uri;
      if (!mounted) return;
      setState(() {
        _scannedImages = imgs;
        _scannedPdfPath = pdfUri != null ? _uriToPath(pdfUri) : null;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Scanner band ho gaya ya error aaya: $e')),
      );
    } finally {
      scanner.close();
      if (mounted) setState(() => _isScanning = false);
    }
  }

  Future<void> _saveAllToGallery() async {
    if (_scannedImages.isEmpty) return;
    try {
      for (final path in _scannedImages) {
        await Gal.putImage(path, album: 'SnapPDF');
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${_scannedImages.length} scanned photo(s) Gallery (SnapPDF) mein save ho gayi!',
          ),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gallery save error: $e')),
      );
    }
  }

  Future<void> _sharePdf() async {
    if (_scannedPdfPath == null) return;
    await Share.shareXFiles(
      [XFile(_scannedPdfPath!)],
      text: 'Scanned PDF created with SnapPDF & KB',
    );
  }

  Future<void> _viewScannedPdf() async {
    if (_scannedPdfPath == null) return;
    final bytes = await File(_scannedPdfPath!).readAsBytes();
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PdfViewerReaderScreen(
          initialBytes: bytes,
          initialName: 'Scanned_Document.pdf',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('AI 4-Corner Scanner')),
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
                    'Adobe Scan Jaisa 4-Corner Auto-Crop',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Camera ya Gallery dono se document scan karo — background automatic hatega, tedha page seedha hoga, aur shadows/stains clean honge.',
                    style: TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: _isScanning ? null : _startScan,
                    icon: _isScanning
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.document_scanner_rounded),
                    label: Text(
                      _isScanning
                          ? 'Scanner khul raha hai...'
                          : 'Start 4-Corner Scan (Camera / Gallery)',
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_scannedImages.isNotEmpty) ...[
            const SizedBox(height: 14),
            Card(
              color: Colors.green.shade50,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Scanned Ready! (${_scannedImages.length} Page)',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.green,
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 240,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _scannedImages.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 10),
                        itemBuilder: (_, idx) {
                          return ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.file(
                              File(_scannedImages[idx]),
                              height: 240,
                              fit: BoxFit.contain,
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _saveAllToGallery,
                      icon: const Icon(Icons.download_rounded),
                      label: const Text('Download to Gallery'),
                    ),
                    const SizedBox(height: 8),
                    if (_scannedPdfPath != null)
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _viewScannedPdf,
                              icon: const Icon(Icons.visibility_rounded),
                              label: const Text('View PDF'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _sharePdf,
                              icon: const Icon(Icons.share),
                              label: const Text('Share PDF'),
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => OcrReadAloudScreen(
                                    initialFile: File(_scannedImages.first),
                                  ),
                                ),
                              );
                            },
                            icon: const Icon(Icons.record_voice_over_rounded),
                            label: const Text('OCR & Listen'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => AnnotateSignScreen(
                                    initialFile: File(_scannedImages.first),
                                  ),
                                ),
                              );
                            },
                            icon: const Icon(Icons.draw_rounded),
                            label: const Text('Sign / Mark'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => PhotoCompressorScreen(
                              title: 'Compress Scanned Photo',
                              initialAutoCrop: false,
                              compressEnabled: true,
                              initialFile: File(_scannedImages.first),
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.compress_rounded),
                      label: const Text('Compress to 50 / 100 / 200 KB'),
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

/// PDF Viewer + Offline OCR + Read Aloud + Sign Page 1
class PdfViewerReaderScreen extends StatefulWidget {
  final Uint8List? initialBytes;
  final String? initialName;

  const PdfViewerReaderScreen({
    super.key,
    this.initialBytes,
    this.initialName,
  });

  @override
  State<PdfViewerReaderScreen> createState() => _PdfViewerReaderScreenState();
}

class _PdfViewerReaderScreenState extends State<PdfViewerReaderScreen> {
  Uint8List? _pdfBytes;
  String _pdfName = 'Document.pdf';
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    _pdfBytes = widget.initialBytes;
    if (widget.initialName != null) {
      _pdfName = widget.initialName!;
    }
  }

  Future<void> _pickPdf() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.first;
    Uint8List? bytes = picked.bytes;
    if (bytes == null && picked.path != null) {
      bytes = await File(picked.path!).readAsBytes();
    }
    if (bytes == null || !mounted) return;
    setState(() {
      _pdfBytes = bytes;
      _pdfName = picked.name;
    });
  }

  Future<void> _extractPdfTextAndRead() async {
    if (_pdfBytes == null) return;
    setState(() => _isBusy = true);
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final dir = await getTemporaryDirectory();
      final buffer = StringBuffer();
      int pageIdx = 0;
      await for (final page in Printing.raster(_pdfBytes!, dpi: 130)) {
        pageIdx++;
        if (pageIdx > 5) break; // Fast extraction for first 5 pages
        final pngBytes = await page.toPng();
        final tmpFile = File('${dir.path}/pdf_ocr_$pageIdx.png');
        await tmpFile.writeAsBytes(pngBytes);
        final input = InputImage.fromFilePath(tmpFile.path);
        final recognized = await recognizer.processImage(input);
        if (recognized.text.trim().isNotEmpty) {
          buffer.writeln('--- Page $pageIdx ---');
          buffer.writeln(recognized.text.trim());
          buffer.writeln();
        }
      }
      if (!mounted) return;
      final extracted = buffer.toString().trim();
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => OcrReadAloudScreen(
            initialText: extracted.isEmpty
                ? 'Is PDF se koi readable text nahi mila.'
                : extracted,
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('PDF OCR Error: $e')),
      );
    } finally {
      await recognizer.close();
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _signFirstPage() async {
    if (_pdfBytes == null) return;
    setState(() => _isBusy = true);
    try {
      final dir = await getTemporaryDirectory();
      await for (final page
          in Printing.raster(_pdfBytes!, pages: [0], dpi: 160)) {
        final pngBytes = await page.toPng();
        final tmpFile = File(
          '${dir.path}/pdf_sign_${DateTime.now().millisecondsSinceEpoch}.png',
        );
        await tmpFile.writeAsBytes(pngBytes);
        if (!mounted) return;
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => AnnotateSignScreen(initialFile: tmpFile),
          ),
        );
        break;
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error opening PDF for sign: $e')),
      );
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _pdfBytes == null ? 'PDF Viewer & Reader' : _pdfName,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.folder_open_rounded),
            tooltip: 'Open PDF',
            onPressed: _isBusy ? null : _pickPdf,
          ),
        ],
      ),
      body: _pdfBytes == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.picture_as_pdf_rounded,
                      size: 72,
                      color: Colors.redAccent.shade200,
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Phone se koi bhi PDF open karo, zoom karke padho, text nikalo (OCR), Read Aloud suno ya Sign lagao.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: _pickPdf,
                      icon: const Icon(Icons.file_open_rounded),
                      label: const Text('PDF File Select Karo'),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                if (_isBusy) const LinearProgressIndicator(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  color: Colors.indigo.shade50,
                  child: Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _isBusy ? null : _extractPdfTextAndRead,
                          icon: const Icon(Icons.record_voice_over_rounded,
                              size: 18),
                          label: const Text('OCR & Read Aloud'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isBusy ? null : _signFirstPage,
                          icon: const Icon(Icons.draw_rounded, size: 18),
                          label: const Text('Sign / Mark'),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: PdfPreview(
                    build: (_) async => _pdfBytes!,
                    allowPrinting: true,
                    allowSharing: true,
                    canChangeOrientation: false,
                    canChangePageFormat: false,
                    canDebug: false,
                    pdfFileName: _pdfName,
                  ),
                ),
              ],
            ),
    );
  }
}

/// Offline OCR (Image to Text) + Read Aloud (TTS)
class OcrReadAloudScreen extends StatefulWidget {
  final File? initialFile;
  final String? initialText;

  const OcrReadAloudScreen({super.key, this.initialFile, this.initialText});

  @override
  State<OcrReadAloudScreen> createState() => _OcrReadAloudScreenState();
}

class _OcrReadAloudScreenState extends State<OcrReadAloudScreen> {
  final ImagePicker _picker = ImagePicker();
  final FlutterTts _tts = FlutterTts();
  final TextEditingController _textController = TextEditingController();

  File? _imageFile;
  bool _isExtracting = false;
  bool _isSpeaking = false;
  double _speechRate = 0.5;

  @override
  void initState() {
    super.initState();
    _tts.setCompletionHandler(() {
      if (mounted) setState(() => _isSpeaking = false);
    });
    _tts.setErrorHandler((_) {
      if (mounted) setState(() => _isSpeaking = false);
    });
    if (widget.initialText != null) {
      _textController.text = widget.initialText!;
    }
    if (widget.initialFile != null) {
      _imageFile = widget.initialFile;
      WidgetsBinding.instance.addPostFrameCallback((_) => _runOcr());
    }
  }

  @override
  void dispose() {
    _tts.stop();
    _textController.dispose();
    super.dispose();
  }

  Future<void> _pickAndExtract(ImageSource source) async {
    final XFile? picked = await _picker.pickImage(source: source);
    if (picked == null) return;
    setState(() => _imageFile = File(picked.path));
    await _runOcr();
  }

  Future<void> _runOcr() async {
    if (_imageFile == null) return;
    setState(() => _isExtracting = true);
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final input = InputImage.fromFilePath(_imageFile!.path);
      final recognized = await recognizer.processImage(input);
      if (!mounted) return;
      setState(() {
        _textController.text = recognized.text.trim().isEmpty
            ? 'Photo mein koi clear text nahi mila.'
            : recognized.text.trim();
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('OCR Error: $e')),
      );
    } finally {
      await recognizer.close();
      if (mounted) setState(() => _isExtracting = false);
    }
  }

  Future<void> _toggleSpeak() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    if (_isSpeaking) {
      await _tts.stop();
      setState(() => _isSpeaking = false);
    } else {
      await _tts.setLanguage('en-IN');
      await _tts.setSpeechRate(_speechRate);
      setState(() => _isSpeaking = true);
      await _tts.speak(text);
    }
  }

  Future<void> _copyText() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Text clipboard par copy ho gaya!'),
        backgroundColor: Colors.green,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('OCR & Read Aloud')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Photo se Text Nikalo (100% Offline)',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isExtracting
                              ? null
                              : () => _pickAndExtract(ImageSource.gallery),
                          icon: const Icon(Icons.photo_library_outlined),
                          label: const Text('Gallery'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isExtracting
                              ? null
                              : () => _pickAndExtract(ImageSource.camera),
                          icon: const Icon(Icons.camera_alt_outlined),
                          label: const Text('Camera'),
                        ),
                      ),
                    ],
                  ),
                  if (_isExtracting) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Extracted Text (Edit / Copy / Listen)',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _textController,
                    maxLines: 10,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      hintText:
                          'Photo select karo ya yahan text paste karke Read Aloud suno...',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Text('Speed: '),
                      ChoiceChip(
                        label: const Text('Slow'),
                        selected: _speechRate == 0.35,
                        onSelected: (_) => setState(() => _speechRate = 0.35),
                      ),
                      const SizedBox(width: 6),
                      ChoiceChip(
                        label: const Text('Normal'),
                        selected: _speechRate == 0.5,
                        onSelected: (_) => setState(() => _speechRate = 0.5),
                      ),
                      const SizedBox(width: 6),
                      ChoiceChip(
                        label: const Text('Fast'),
                        selected: _speechRate == 0.7,
                        onSelected: (_) => setState(() => _speechRate = 0.7),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _toggleSpeak,
                    icon: Icon(
                      _isSpeaking
                          ? Icons.stop_circle_rounded
                          : Icons.volume_up_rounded,
                    ),
                    label: Text(
                      _isSpeaking ? 'Stop Reading' : 'Read Aloud (Suno)',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _copyText,
                          icon: const Icon(Icons.copy_rounded),
                          label: const Text('Copy Text'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            final t = _textController.text.trim();
                            if (t.isNotEmpty) Share.share(t);
                          },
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
      ),
    );
  }
}

class PhotoCompressorScreen extends StatefulWidget {
  final String title;
  final bool initialAutoCrop;
  final bool compressEnabled;
  final File? initialFile;

  const PhotoCompressorScreen({
    super.key,
    required this.title,
    this.initialAutoCrop = true,
    this.compressEnabled = true,
    this.initialFile,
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

  bool _showManualTrim = false;
  double _trimTop = 0;
  double _trimBottom = 0;
  double _trimLeft = 0;
  double _trimRight = 0;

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
    if (widget.initialFile != null) {
      _originalFile = widget.initialFile;
      widget.initialFile!.length().then((len) {
        if (mounted) setState(() => _originalSize = len);
      });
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
      _trimTop = 0;
      _trimBottom = 0;
      _trimLeft = 0;
      _trimRight = 0;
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
          trimTop: _trimTop,
          trimBottom: _trimBottom,
          trimLeft: _trimLeft,
          trimRight: _trimRight,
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
          build: (_) =>
              pw.Center(child: pw.Image(pwImage, fit: pw.BoxFit.contain)),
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
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _isProcessing
                            ? null
                            : () => setState(
                                () => _showManualTrim = !_showManualTrim),
                        icon: const Icon(Icons.crop),
                        label: const Text('Manual Trim'),
                      ),
                    ],
                  ),
                  if (_showManualTrim) ...[
                    const SizedBox(height: 10),
                    Text('Top Cut: ${(_trimTop * 100).round()}%'),
                    Slider(
                      value: _trimTop,
                      min: 0,
                      max: 0.35,
                      onChanged: (v) => setState(() => _trimTop = v),
                    ),
                    Text('Bottom Cut: ${(_trimBottom * 100).round()}%'),
                    Slider(
                      value: _trimBottom,
                      min: 0,
                      max: 0.35,
                      onChanged: (v) => setState(() => _trimBottom = v),
                    ),
                    Text('Left Cut: ${(_trimLeft * 100).round()}%'),
                    Slider(
                      value: _trimLeft,
                      min: 0,
                      max: 0.35,
                      onChanged: (v) => setState(() => _trimLeft = v),
                    ),
                    Text('Right Cut: ${(_trimRight * 100).round()}%'),
                    Slider(
                      value: _trimRight,
                      min: 0,
                      max: 0.35,
                      onChanged: (v) => setState(() => _trimRight = v),
                    ),
                  ],
                  const Divider(height: 20),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Smart Auto-Crop Document'),
                    subtitle: const Text(
                      'Best 4-corner crop ke liye main screen par AI 4-Corner Scan use karein',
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
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => AnnotateSignScreen(
                              initialFile: _processedFile,
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.draw_rounded),
                      label: const Text('Sign / Highlight / Add Note'),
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

class _DrawStroke {
  final List<Offset> points;
  final Color color;
  final double width;
  _DrawStroke(this.points, this.color, this.width);
}

class _TextNote {
  String text;
  Offset position;
  _TextNote(this.text, this.position);
}

class _StrokePainter extends CustomPainter {
  final List<_DrawStroke> strokes;
  _StrokePainter(this.strokes);

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      if (s.points.length < 2) continue;
      final paint = Paint()
        ..color = s.color
        ..strokeWidth = s.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
      for (int i = 1; i < s.points.length; i++) {
        path.lineTo(s.points[i].dx, s.points[i].dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _StrokePainter oldDelegate) => true;
}

class AnnotateSignScreen extends StatefulWidget {
  final File? initialFile;
  const AnnotateSignScreen({super.key, this.initialFile});

  @override
  State<AnnotateSignScreen> createState() => _AnnotateSignScreenState();
}

class _AnnotateSignScreenState extends State<AnnotateSignScreen> {
  final ImagePicker _picker = ImagePicker();
  final GlobalKey _repaintKey = GlobalKey();

  File? _imageFile;
  final List<_DrawStroke> _strokes = [];
  final List<_TextNote> _notes = [];
  int _toolMode = 0; // 0 = Sign/Pen, 1 = Highlighter
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _imageFile = widget.initialFile;
  }

  Future<void> _pickImage() async {
    final XFile? picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    setState(() {
      _imageFile = File(picked.path);
      _strokes.clear();
      _notes.clear();
    });
  }

  Future<void> _addTextNoteDialog() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Text Note'),
        content: TextField(
          controller: controller,
          decoration:
              const InputDecoration(hintText: 'Apna text ya date likho...'),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (text != null && text.isNotEmpty) {
      setState(() {
        _notes.add(_TextNote(text, const Offset(40, 40)));
      });
    }
  }

  Future<File?> _captureAnnotatedFile() async {
    final boundary = _repaintKey.currentContext?.findRenderObject()
        as RenderRepaintBoundary?;
    if (boundary == null) return null;
    final ui.Image image = await boundary.toImage(pixelRatio: 2.5);
    final ByteData? byteData =
        await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) return null;
    final dir = await getTemporaryDirectory();
    final file = File(
      '${dir.path}/SnapPDF_Signed_${DateTime.now().millisecondsSinceEpoch}.png',
    );
    await file.writeAsBytes(byteData.buffer.asUint8List());
    return file;
  }

  Future<void> _saveToGallery() async {
    if (_imageFile == null) return;
    setState(() => _isSaving = true);
    try {
      final file = await _captureAnnotatedFile();
      if (file != null) {
        await Gal.putImage(file.path, album: 'SnapPDF');
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Signed document Gallery mein save ho gaya!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e')),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _exportPdf() async {
    if (_imageFile == null) return;
    setState(() => _isSaving = true);
    try {
      final file = await _captureAnnotatedFile();
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final pdf = pw.Document();
      final pwImg = pw.MemoryImage(bytes);
      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(16),
          build: (_) =>
              pw.Center(child: pw.Image(pwImg, fit: pw.BoxFit.contain)),
        ),
      );
      final dir = await getTemporaryDirectory();
      final pdfFile = File(
        '${dir.path}/SnapPDF_Signed_${DateTime.now().millisecondsSinceEpoch}.pdf',
      );
      await pdfFile.writeAsBytes(await pdf.save());
      await Share.shareXFiles([XFile(pdfFile.path)], text: 'Signed PDF');
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('PDF Error: $e')),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Fill & Sign / Highlight'),
        actions: [
          if (_strokes.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.undo),
              tooltip: 'Undo',
              onPressed: () => setState(() => _strokes.removeLast()),
            ),
          if (_strokes.isNotEmpty || _notes.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Clear All',
              onPressed: () => setState(() {
                _strokes.clear();
                _notes.clear();
              }),
            ),
        ],
      ),
      body: Column(
        children: [
          if (_imageFile == null)
            Expanded(
              child: Center(
                child: FilledButton.icon(
                  onPressed: _pickImage,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('Document Photo Select Karo'),
                ),
              ),
            )
          else
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: RepaintBoundary(
                      key: _repaintKey,
                      child: GestureDetector(
                        onPanStart: (details) {
                          setState(() {
                            _strokes.add(
                              _DrawStroke(
                                [details.localPosition],
                                _toolMode == 0
                                    ? Colors.indigo.shade900
                                    : Colors.yellow.withOpacity(0.45),
                                _toolMode == 0 ? 3.0 : 16.0,
                              ),
                            );
                          });
                        },
                        onPanUpdate: (details) {
                          setState(() {
                            _strokes.last.points.add(details.localPosition);
                          });
                        },
                        child: Stack(
                          children: [
                            Image.file(_imageFile!, fit: BoxFit.contain),
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _StrokePainter(_strokes),
                              ),
                            ),
                            ..._notes.map((note) {
                              return Positioned(
                                left: note.position.dx,
                                top: note.position.dy,
                                child: GestureDetector(
                                  onPanUpdate: (d) {
                                    setState(() {
                                      note.position += d.delta;
                                    });
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.amber.shade100
                                          .withOpacity(0.9),
                                      border: Border.all(
                                        color: Colors.indigo,
                                        width: 1,
                                      ),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      note.text,
                                      style: const TextStyle(
                                        color: Colors.black,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (_imageFile != null)
            SafeArea(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  border: Border(top: BorderSide(color: Colors.grey.shade300)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        ChoiceChip(
                          label: const Text('Sign / Pen'),
                          selected: _toolMode == 0,
                          onSelected: (_) => setState(() => _toolMode = 0),
                        ),
                        ChoiceChip(
                          label: const Text('Highlighter'),
                          selected: _toolMode == 1,
                          onSelected: (_) => setState(() => _toolMode = 1),
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.text_fields, size: 18),
                          label: const Text('Add Text'),
                          onPressed: _addTextNoteDialog,
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _isSaving ? null : _saveToGallery,
                            icon: const Icon(Icons.download_rounded),
                            label: const Text('Download'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _isSaving ? null : _exportPdf,
                            icon: const Icon(Icons.picture_as_pdf),
                            label: const Text('Save PDF'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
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

  Future<void> _viewGeneratedPdf() async {
    if (_generatedPdf == null) return;
    final bytes = await _generatedPdf!.readAsBytes();
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PdfViewerReaderScreen(
          initialBytes: bytes,
          initialName: 'SnapPDF_Output.pdf',
        ),
      ),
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
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _viewGeneratedPdf,
                            icon: const Icon(Icons.visibility_rounded),
                            label: const Text('View PDF'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _sharePdf,
                            icon: const Icon(Icons.share),
                            label: const Text('Share PDF'),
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
