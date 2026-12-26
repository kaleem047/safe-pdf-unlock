import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SafePdfApp());
}

class SafePdfApp extends StatelessWidget {
  const SafePdfApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Safe PDF Unlock',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF1565C0), useMaterial3: true),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _salt = 'SafePDF_2026_SecureSalt_#991';
  static const Map<String, int> _packCredits = {
    'credits_5': 5,
    'credits_15': 15,
    'credits_35': 35,
  };
  static const int _maxBytes = 50 * 1024 * 1024;

  int _credits = 1;
  File? _selectedFile;
  String? _unlockedFilePath;
  bool _isProcessing = false;
  List<Map<String, String>> _history = [];
  final _passwordController = TextEditingController();
  StreamSubscription<List<PurchaseDetails>>? _purchaseSub;
  Map<String, ProductDetails> _products = {};

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 300), () {
      _initWalletAndHistory();
      _initBillingSafe();
    });
  }

  String _sign(int val) => sha256.convert(utf8.encode('$_salt:$val')).toString();

  Future<void> _initWalletAndHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final dir = await getApplicationDocumentsDirectory();
      final backupFlag = File('${dir.path}/trial_claimed.flag');
      final initialized = prefs.getBool('wallet_initialized') ?? false;

      if (!initialized && !await backupFlag.exists()) {
        await prefs.setBool('wallet_initialized', true);
        await _saveCredits(prefs, 1);
        await backupFlag.writeAsString('1');
      } else if (!initialized && await backupFlag.exists()) {
        await prefs.setBool('wallet_initialized', true);
        await _saveCredits(prefs, 0);
      }

      final storedVal = prefs.getInt('credits') ?? 0;
      final storedSig = prefs.getString('credits_sig') ?? '';
      final validCredits = (storedSig == _sign(storedVal)) ? storedVal : 0;

      final rawHist = prefs.getString('unlock_history');
      List<Map<String, String>> loadedHist = [];
      if (rawHist != null) {
        final decoded = jsonDecode(rawHist) as List;
        loadedHist = decoded
            .map((e) => Map<String, String>.from(e))
            .where((item) => File(item['path'] ?? '').existsSync())
            .toList();
      }
      if (mounted) {
        setState(() {
          _credits = validCredits;
          _history = loadedHist;
        });
      }
    } catch (_) {}
  }

  Future<void> _saveCredits(SharedPreferences prefs, int val) async {
    await prefs.setInt('credits', val);
    await prefs.setString('credits_sig', _sign(val));
  }

  Future<void> _updateCredits(int val) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await _saveCredits(prefs, val);
    } catch (_) {}
    if (mounted) setState(() => _credits = val);
  }

  Future<void> _addToHistory(String name, String path) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final dateStr = '${now.day}/${now.month}/${now.year}';
      _history.insert(0, {'name': name, 'path': path, 'date': dateStr});
      if (_history.length > 5) {
        final removed = _history.removeLast();
        final oldFile = File(removed['path'] ?? '');
        if (await oldFile.exists()) await oldFile.delete();
      }
      await prefs.setString('unlock_history', jsonEncode(_history));
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _clearHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final item in _history) {
        final f = File(item['path'] ?? '');
        if (await f.exists()) await f.delete();
      }
      _history.clear();
      await prefs.setString('unlock_history', jsonEncode(_history));
      if (mounted) setState(() {});
      _showSnack('Local history cleared.');
    } catch (_) {}
  }

  Future<void> _initBillingSafe() async {
    try {
      final iap = InAppPurchase.instance;
      if (!await iap.isAvailable()) return;
      _purchaseSub = iap.purchaseStream.listen((purchases) async {
        for (final p in purchases) {
          if (p.status == PurchaseStatus.purchased) {
            if (p.pendingCompletePurchase) await iap.completePurchase(p);
            final bonus = _packCredits[p.productID] ?? 5;
            await _updateCredits(_credits + bonus);
            if (mounted) _showSnack('Success! +$bonus Credits added to your wallet.');
          } else if (p.status == PurchaseStatus.error && mounted) {
            _showSnack('Payment failed or cancelled.');
          }
        }
      }, onError: (_) {});
      final res = await iap.queryProductDetails(_packCredits.keys.toSet());
      if (res.productDetails.isNotEmpty && mounted) {
        setState(() {
          _products = {for (var p in res.productDetails) p.id: p};
        });
      }
    } catch (_) {}
  }
  Future<void> _buyPack(String productId) async {
    try {
      final prod = _products[productId];
      if (prod == null) {
        _showSnack('Play Billing ready! Upload to Play Console Internal Testing to test live UPI payment.');
        return;
      }
      await InAppPurchase.instance.buyConsumable(purchaseParam: PurchaseParam(productDetails: prod));
    } catch (_) {
      _showSnack('Play Billing available once installed from Google Play Store.');
    }
  }

  Future<void> _pickPdf() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    if (res == null || res.files.single.path == null) return;
    final file = File(res.files.single.path!);
    if (await file.length() > _maxBytes) {
      _showSnack('File exceeds 50 MB limit (0 credits used). Please choose a smaller PDF.');
      return;
    }
    try {
      final bytes = await file.readAsBytes();
      final testDoc = PdfDocument(inputBytes: bytes);
      testDoc.dispose();
      setState(() {
        _selectedFile = null;
        _unlockedFilePath = null;
      });
      _showSnack('This PDF is already unlocked! No password needed (0 credits used).');
      return;
    } catch (_) {}
    setState(() {
      _selectedFile = file;
      _unlockedFilePath = null;
      _passwordController.clear();
    });
  }

  Future<void> _unlockPdf() async {
    if (_selectedFile == null) return;
    if (_credits <= 0) {
      _showSnack('0 credits left! Please choose a credit pack below.');
      return;
    }
    if (_passwordController.text.isEmpty) {
      _showSnack('Please enter the PDF password.');
      return;
    }
    setState(() => _isProcessing = true);
    try {
      final bytes = await _selectedFile!.readAsBytes();
      final doc = PdfDocument(inputBytes: bytes, password: _passwordController.text.trim());
      doc.security.userPassword = '';
      doc.security.ownerPassword = '';
      final outBytes = await doc.save();
      doc.dispose();
      final dir = await getApplicationDocumentsDirectory();
      final origName = _selectedFile!.path.split('/').last.replaceAll('.pdf', '');
      final fileName = '${origName}_Unlocked_${DateTime.now().millisecondsSinceEpoch}.pdf';
      final outFile = File('${dir.path}/$fileName');
      await outFile.writeAsBytes(outBytes, flush: true);
      await _updateCredits(_credits - 1);
      await _addToHistory('${origName}_Unlocked.pdf', outFile.path);
      setState(() => _unlockedFilePath = outFile.path);
      _showSnack('PDF Unlocked locally! 0 KB uploaded.');
    } catch (e) {
      _showSnack('Wrong password or corrupted PDF (0 credits deducted).');
    } finally {
      setState(() => _isProcessing = false);
    }
  }

  Future<void> _saveFileToDownloads(String sourcePath, String displayName) async {
    try {
      final bytes = await File(sourcePath).readAsBytes();
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Save Unlocked PDF',
        fileName: displayName,
        type: FileType.custom,
        allowedExtensions: ['pdf'],
        bytes: bytes,
      );
      if (savedPath != null && mounted) _showSnack('Saved to your phone storage!');
    } catch (_) {
      try {
        final bytes = await File(sourcePath).readAsBytes();
        final dlFile = File('/storage/emulated/0/Download/$displayName');
        await dlFile.writeAsBytes(bytes, flush: true);
        if (mounted) _showSnack('Saved to Downloads/$displayName');
      } catch (_) {
        if (mounted) _showSnack('Use the Share button to save to Files/Drive.');
      }
    }
  }

  void _showSnack(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  @override
  void dispose() {
    _purchaseSub?.cancel();
    _passwordController.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFEEF3FA),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0D47A1),
        foregroundColor: Colors.white,
        elevation: 2,
        title: const Text('Safe PDF Unlock', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 14),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(color: const Color(0xFFFFD54F), borderRadius: BorderRadius.circular(20)),
            child: Text('$_credits Credits', style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF0D47A1))),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              color: Colors.blue.shade50,
              elevation: 0,
              child: const Padding(
                padding: EdgeInsets.all(14),
                child: Text(
                  '100% Offline • Zero Server Upload\n• Test in Airplane Mode — your files never leave this phone.\n• Max file size: 50 MB (0 credits used if already unlocked).',
                  style: TextStyle(fontSize: 13, height: 1.4),
                ),
              ),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: _pickPdf,
              icon: const Icon(Icons.picture_as_pdf),
              label: Text(_selectedFile == null ? 'Select Locked PDF (Max 50 MB)' : 'Selected: ${_selectedFile!.path.split('/').last}'),
              style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
            ),
            if (_selectedFile != null) ...[
              const SizedBox(height: 16),
              TextField(
                controller: _passwordController,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Enter PDF Password', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _isProcessing ? null : _unlockPdf,
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
                child: _isProcessing
                    ? const CircularProgressIndicator(color: Colors.white)
                    : Text(_credits > 0 ? 'Unlock PDF Now (Uses 1 Credit)' : '0 Credits Left — Top Up Below'),
              ),
            ],
            if (_unlockedFilePath != null) ...[
              const SizedBox(height: 20),
              Card(
                color: Colors.green.shade50,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('PDF Unlocked Successfully!', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.bold, color: Colors.green, fontSize: 16)),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: () => _saveFileToDownloads(_unlockedFilePath!, _unlockedFilePath!.split('/').last),
                        icon: const Icon(Icons.download),
                        label: const Text('Save to Phone Downloads'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () => Share.shareXFiles([XFile(_unlockedFilePath!)]),
                        icon: const Icon(Icons.share),
                        label: const Text('Share via WhatsApp / Apps'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const Divider(height: 36),
            Card(
              color: Colors.white,
              elevation: 2,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('Top Up Offline Unlocks', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF0D47A1))),
                    const SizedBox(height: 4),
                    Text('One-time credits • Never expire • Works offline', style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
                    const SizedBox(height: 16),
                    OutlinedButton(
                      onPressed: () => _buyPack('credits_5'),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: const Color(0xFFE3F2FD),
                        foregroundColor: const Color(0xFF0D47A1),
                        side: const BorderSide(color: Color(0xFF64B5F6), width: 1.5),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('1. Starter: 5 Unlocks — ₹10 (₹2/file)', style: TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(height: 10),
                    FilledButton(
                      onPressed: () => _buyPack('credits_15'),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF1565C0),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('★ 2. Value Pack: 15 Unlocks — ₹25 (Best Value)', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: () => _buyPack('credits_35'),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: const Color(0xFFEDE7F6),
                        foregroundColor: const Color(0xFF4527A0),
                        side: const BorderSide(color: Color(0xFF9575CD), width: 1.5),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('3. Pro Pack: 35 Unlocks — ₹50 (Max Savings)', style: TextStyle(fontWeight: FontWeight.w600)),
                    ),
                  ],
                ),
              ),
            ),
            if (_history.isNotEmpty) ...[
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Recent Unlocked PDFs (Last 5)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  TextButton(onPressed: _clearHistory, child: const Text('Clear')),
                ],
              ),
              ..._history.map((item) => Card(
                    child: ListTile(
                      leading: const Icon(Icons.description, color: Colors.blue),
                      title: Text(item['name'] ?? 'Unlocked.pdf', maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('Unlocked on ${item['date']} • 0 credits to reuse'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(icon: const Icon(Icons.download), onPressed: () => _saveFileToDownloads(item['path']!, item['name']!)),
                          IconButton(icon: const Icon(Icons.share), onPressed: () => Share.shareXFiles([XFile(item['path']!)])),
                        ],
                      ),
                    ),
                  )),
            ],
          ],
        ),
      ),
    );
  }
}
