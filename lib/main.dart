import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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
  const _ProcessRequest(
    this.bytes, {
    this.targetKb = 220,
    this.autoCrop = false,
    this.compress = true,
  });
}

img.Image _autoCropDocument(img.Image src) {
  final img.Image oriented = img.bakeOrientation(src);
  if (oriented.width < 120 || oriented.height < 120) return oriented;

  final int sampleW = oriented.width > 240 ? 240 : oriented.width;
  final img.Image small = img.copyResize(oriented, width: sampleW);
  final int w = small.width;
  final int h = small.height;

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

  bool isForeground(int x, int y) {
    final p = small.getPixel(x, y);
    final dr = (p.r - bgR).abs();
    final dg = (p.g - bgG).abs();
    final db = (p.b - bgB).abs();
    return (dr + dg + db) > 85;
  }

  int top = 0;
  for (int y = 0; y < h; y++) {
    int fg = 0;
    for (int x = 0; x < w; x++) {
      if (isForeground(x, y)) fg++;
    }
    if (fg > w * 0.12) {
      top = y;
      break;
    }
  }

  int bottom = h - 1;
  for (int y = h - 1; y >= top; y--) {
    int fg = 0;
    for (int x = 0; x < w; x++) {
      if (isForeground(x, y)) fg++;
    }
    if (fg > w * 0.12) {
      bottom = y;
      break;
    }
  }

  int left = 0;
  for (int x = 0; x < w; x++) {
    int fg = 0;
    for (int y = top; y <= bottom; y++) {
      if (isForeground(x, y)) fg++;
    }
    if (fg > (bottom - top + 1) * 0.12) {
      left = x;
      break;
    }
  }

  int right = w - 1;
  for (int x = w - 1; x >= left; x--) {
    int fg = 0;
    for (int y = top; y <= bottom; y++) {
      if (isForeground(x, y)) fg++;
    }
    if (fg > (bottom - top + 1) * 0.12) {
      right = x;
      break;
    }
  }

  final int padX = (w * 0.015).round();
  final int padY = (h * 0.015).round();
  left = (left - padX).clamp(0, w - 1);
  right = (right + padX).clamp(0, w - 1);
  top = (top - padY).clamp(0, h - 1);
  bottom = (bottom + padY).clamp(0, h - 1);

  final double cropWRatio = (right - left + 1) / w;
  final double cropHRatio = (bottom - top + 1) / h;

  if (cropWRatio < 0.35 || cropHRatio < 0.35) return oriented;
  if (cropWRatio * cropHRatio > 0.96) return oriented;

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

Uint8List _processImage(_ProcessRequest req) {
  final img.Image? decoded = img.decodeImage(req.bytes);
  if (decoded == null) {
    throw Exception('Image read nahi ho paayi.');
  }

  img.Image working =
      req.autoCrop ? _autoCropDocument(decoded) : img.bakeOrientation(decoded);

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
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => screen),
    );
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
                  Icons.bolt_rounded,
                  color: Colors.white,
                  size: 38,
                ),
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
                        'Photo compress, Auto-Crop aur PDF banana — sab ek hi screen par.',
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
                icon: Icons.crop_free_rounded,
                color: Colors.teal,
                title: 'Auto-Crop Document',
                subtitle: 'Extra border hata kar sahi size set karo',
                onTap: () => _openTool(
                  context,
                  const PhotoCompressorScreen(
                    title: 'Auto-Crop Document',
                    initialAutoCrop: true,
                    compressEnabled: false,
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
                'Auto-Crop + KB Compress (Combo)',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: const Text(
                'Document ko auto-crop karke seedha 100 KB ya 200 KB banao',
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
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.grey.shade700,
                ),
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

  File? _compressedFile;
  int _compressedSize = 0;
  bool _isProcessing = false;

  @override
  void initState() {
    super.initState();
    _autoCrop = widget.initialAutoCrop;
    _compress = widget.compressEnabled;
  }

  Future<void> _pickPhoto() async {
    final XFile? picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null) return;

    final file = File(picked.path);
    final size = await file.length();
    if (!mounted) return;

    setState(() {
      _originalFile = file;
      _originalSize = size;
      _compressedFile = null;
      _compressedSize = 0;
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
        ),
      );

      final dir = await getTemporaryDirectory();
      final fileName =
          'snappdf_${_compress ? "${_selectedTargetKb}kb" : "cropped"}_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final outFile = File('${dir.path}/$fileName');
      await outFile.writeAsBytes(resultBytes);

      if (!mounted) return;
      setState(() {
        _compressedFile = outFile;
        _compressedSize = resultBytes.lengthInBytes;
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

  Future<void> _shareCompressed() async {
    if (_compressedFile == null) return;
    await Share.shareXFiles(
      [XFile(_compressedFile!.path)],
      text: 'Processed with SnapPDF & KB',
    );
  }

  String _formatSize(int bytes) {
    final kb = bytes / 1024;
    if (kb >= 1024) {
      return '${(kb / 1024).toStringAsFixed(2)} MB';
    }
    return '${kb.toStringAsFixed(1)} KB';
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
                        fit: BoxFit.cover,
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
                  OutlinedButton.icon(
                    onPressed: _isProcessing ? null : _pickPhoto,
                    icon: const Icon(Icons.photo_library_outlined),
                    label: Text(
                      _originalFile == null
                          ? 'Gallery se Photo Select Karo'
                          : 'Doosri Photo Chuno',
                    ),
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
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-Crop Document'),
                    subtitle: const Text(
                      'Extra background hata kar sahi length aur height set karega',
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
                    const SizedBox(height: 8),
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
                        : const Icon(Icons.bolt),
                    label: Text(
                      _isProcessing
                          ? 'Process ho raha hai...'
                          : _compress
                              ? 'Process & Compress ($_selectedTargetKb KB)'
                              : 'Auto-Crop Document',
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_compressedFile != null) ...[
            const SizedBox(height: 12),
            Card(
              color: Colors.green.shade50,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Ready! Processed File',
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
                        _compressedFile!,
                        height: 180,
                        fit: BoxFit.contain,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Before: ${_formatSize(_originalSize)}  ->  After: ${_formatSize(_compressedSize)}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _shareCompressed,
                      icon: const Icon(Icons.share),
                      label: const Text('Save ya Share Karo'),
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
        if (_autoCropPages || _compressPages) {
          bytes = await compute(
            _processImage,
            _ProcessRequest(
              bytes,
              targetKb: 220,
              autoCrop: _autoCropPages,
              compress: _compressPages,
            ),
          );
        }
        final pwImage = pw.MemoryImage(bytes);
        pdf.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.all(16),
            build: (pw.Context context) {
              return pw.Center(
                child: pw.Image(pwImage, fit: pw.BoxFit.contain),
              );
            },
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
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-Crop Document'),
                    subtitle: const Text(
                      'Document ke extra borders hata kar sahi size par crop karega',
                    ),
                    value: _autoCropPages,
                    onChanged: _isGenerating
                        ? null
                        : (val) => setState(() => _autoCropPages = val),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Small PDF Size Mode'),
                    subtitle:
                        const Text('PDF size kam rakhta hai (fast upload)'),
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
