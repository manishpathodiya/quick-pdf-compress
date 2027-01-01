import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SnapPdfApp());
  _initAdsSafely();
}

Future<void> _initAdsSafely() async {
  try {
    await MobileAds.instance.initialize();
    AdManager.instance.loadInterstitialAd();
    AdManager.instance.loadRewardedAd();
  } catch (e) {
    debugPrint('AdMob init skipped: $e');
  }
}

class AdManager {
  AdManager._();
  static final AdManager instance = AdManager._();

  // Official Google AdMob Test IDs
  static const String _interstitialUnitId =
      'ca-app-pub-3940256099942544/1033173712';
  static const String _rewardedUnitId =
      'ca-app-pub-3940256099942544/5224354917';

  InterstitialAd? _interstitialAd;
  RewardedAd? _rewardedAd;

  void loadInterstitialAd() {
    InterstitialAd.load(
      adUnitId: _interstitialUnitId,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) => _interstitialAd = ad,
        onAdFailedToLoad: (error) => _interstitialAd = null,
      ),
    );
  }

  void showInterstitialAd({VoidCallback? onDone}) {
    if (_interstitialAd == null) {
      loadInterstitialAd();
      onDone?.call();
      return;
    }

    _interstitialAd!.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        _interstitialAd = null;
        loadInterstitialAd();
        onDone?.call();
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        ad.dispose();
        _interstitialAd = null;
        loadInterstitialAd();
        onDone?.call();
      },
    );

    _interstitialAd!.show();
  }

  void loadRewardedAd() {
    RewardedAd.load(
      adUnitId: _rewardedUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) => _rewardedAd = ad,
        onAdFailedToLoad: (error) => _rewardedAd = null,
      ),
    );
  }

  void showRewardedAd({required VoidCallback onRewardEarned}) {
    if (_rewardedAd == null) {
      loadRewardedAd();
      onRewardEarned();
      return;
    }

    bool rewardGiven = false;
    _rewardedAd!.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        _rewardedAd = null;
        loadRewardedAd();
        if (rewardGiven) onRewardEarned();
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        ad.dispose();
        _rewardedAd = null;
        loadRewardedAd();
        onRewardEarned();
      },
    );

    _rewardedAd!.show(
      onUserEarnedReward: (ad, reward) => rewardGiven = true,
    );
  }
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

  // Border pixels se background color ka average nikalen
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

  // Thoda sa safety padding rakhen taaki document ke edges na katen
  final int padX = (w * 0.015).round();
  final int padY = (h * 0.015).round();
  left = (left - padX).clamp(0, w - 1);
  right = (right + padX).clamp(0, w - 1);
  top = (top - padY).clamp(0, h - 1);
  bottom = (bottom + padY).clamp(0, h - 1);

  final double cropWRatio = (right - left + 1) / w;
  final double cropHRatio = (bottom - top + 1) / h;

  // Safety check: agar crop area bahut chhota ya almost full image ho toh original rakhen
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

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _currentTab = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'SnapPDF & KB',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        centerTitle: false,
      ),
      body: IndexedStack(
        index: _currentTab,
        children: const [
          PhotoCompressorTab(),
          ImageToPdfTab(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentTab,
        onDestinationSelected: (index) => setState(() => _currentTab = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.compress_outlined),
            selectedIcon: Icon(Icons.compress),
            label: 'Photo KB',
          ),
          NavigationDestination(
            icon: Icon(Icons.picture_as_pdf_outlined),
            selectedIcon: Icon(Icons.picture_as_pdf),
            label: 'Photo to PDF',
          ),
        ],
      ),
    );
  }
}

class PhotoCompressorTab extends StatefulWidget {
  const PhotoCompressorTab({super.key});

  @override
  State<PhotoCompressorTab> createState() => _PhotoCompressorTabState();
}

class _PhotoCompressorTabState extends State<PhotoCompressorTab> {
  final ImagePicker _picker = ImagePicker();
  final List<int> _presetKb = [50, 100, 200, 500];

  File? _originalFile;
  int _originalSize = 0;
  int _selectedTargetKb = 100;
  bool _autoCrop = true;

  File? _compressedFile;
  int _compressedSize = 0;
  bool _isProcessing = false;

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

  Future<void> _compressPhoto() async {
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
          compress: true,
        ),
      );

      final dir = await getTemporaryDirectory();
      final fileName =
          'compressed_${_selectedTargetKb}kb_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final outFile = File('${dir.path}/$fileName');
      await outFile.writeAsBytes(resultBytes);

      if (!mounted) return;
      setState(() {
        _compressedFile = outFile;
        _compressedSize = resultBytes.lengthInBytes;
      });

      AdManager.instance.showInterstitialAd();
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
      text: 'Compressed with SnapPDF & KB',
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
    return ListView(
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
                const Text(
                  '2. Target Size Chuno (Forms & Upload ke liye)',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 10),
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
                const SizedBox(height: 8),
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
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: (_originalFile == null || _isProcessing)
                      ? null
                      : _compressPhoto,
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
                        : 'Compress to $_selectedTargetKb KB',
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
    );
  }
}

class ImageToPdfTab extends StatefulWidget {
  const ImageToPdfTab({super.key});

  @override
  State<ImageToPdfTab> createState() => _ImageToPdfTabState();
}

class _ImageToPdfTabState extends State<ImageToPdfTab> {
  final ImagePicker _picker = ImagePicker();
  final List<File> _selectedImages = [];
  bool _autoCropPages = true;
  bool _compressPages = true;
  bool _isGenerating = false;
  File? _generatedPdf;
  int _pdfSize = 0;

  Future<void> _pickImages() async {
    final List<XFile> picked = await _picker.pickMultiImage();
    if (picked.isEmpty) return;
    if (!mounted) return;

    setState(() {
      _selectedImages.addAll(picked.map((x) => File(x.path)));
      _generatedPdf = null;
    });
  }

  void _onCreatePdfPressed() {
    if (_selectedImages.isEmpty) return;

    if (_selectedImages.length > 3) {
      AdManager.instance.showRewardedAd(
        onRewardEarned: () {
          if (mounted) _generatePdf();
        },
      );
    } else {
      _generatePdf();
    }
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
    final bool needsRewardAd = _selectedImages.length > 3;

    return ListView(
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
                  subtitle: const Text('PDF size kam rakhta hai (fast upload)'),
                  value: _compressPages,
                  onChanged: _isGenerating
                      ? null
                      : (val) => setState(() => _compressPages = val),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: (_selectedImages.isEmpty || _isGenerating)
                      ? null
                      : _onCreatePdfPressed,
                  icon: _isGenerating
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          needsRewardAd
                              ? Icons.play_circle_outline
                              : Icons.picture_as_pdf,
                        ),
                  label: Text(
                    _isGenerating
                        ? 'PDF ban raha hai...'
                        : needsRewardAd
                            ? 'Watch Ad & Create PDF (${_selectedImages.length} pages)'
                            : 'Create PDF',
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
    );
  }
}
