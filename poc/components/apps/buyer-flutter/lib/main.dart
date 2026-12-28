// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 42b99bce-3cb7-4303-b6d5-2d5e0ad5c7b8
// The Android app and the buyer CLI use the same API.
// For the automated tests, Yuruna uses the CLI.

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

const AMISAD_NAVY = Color(0xFF2B3A67);
const AMISAD_TERRACOTTA = Color(0xFFE2725B);

// The Android emulator uses 10.0.2.2 for the host.
// The ports are the NodePorts for the test services.
// To use a different address, set the URL at build time.
//   flutter build apk --dart-define=COORDINATOR_URL=http://<vm-ip>:30080 ...
const COORDINATOR_URL =
    String.fromEnvironment('COORDINATOR_URL', defaultValue: 'http://10.0.2.2:30080');
const IDENTITY_URL =
    String.fromEnvironment('IDENTITY_URL', defaultValue: 'http://10.0.2.2:30084');

Future<Map<String, dynamic>> postJson(String url, Map<String, dynamic> body) =>
    requestJson(url, body: body);

Future<Map<String, dynamic>> getJson(String url) => requestJson(url);

Future<Map<String, dynamic>> requestJson(String url,
    {Map<String, dynamic>? body, Duration timeout = const Duration(seconds: 20)}) async {
  final client = HttpClient();
  try {
    return await (() async {
      final request = await client.openUrl(body == null ? 'GET' : 'POST', Uri.parse(url));
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode >= 300) {
        throw HttpException('$url -> ${response.statusCode}: $text');
      }
      return jsonDecode(text) as Map<String, dynamic>;
    })().timeout(timeout);
  } finally {
    // The time limit also applies while the client reads the response body.
    client.close(force: true);
  }
}

void main() {
  runApp(const AmisAdBuyerApp());
}

class AmisAdBuyerApp extends StatelessWidget {
  const AmisAdBuyerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AmisAd',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: AMISAD_NAVY,
          secondary: AMISAD_TERRACOTTA,
        ),
        useMaterial3: true,
      ),
      home: const NeedsScreen(),
    );
  }
}

class NeedsScreen extends StatefulWidget {
  const NeedsScreen({super.key, this.post = postJson, this.get = getJson});

  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>) post;
  final Future<Map<String, dynamic>> Function(String) get;

  @override
  State<NeedsScreen> createState() => _NeedsScreenState();
}

class _NeedsScreenState extends State<NeedsScreen> {
  final _need_context_controller = TextEditingController(
    text: "Wedding gift from the couple's wish list, deliver to their city",
  );
  final _buyer_budget_controller = TextEditingController(text: '120.00');

  int _generation = 0;
  bool _busy = false;
  String? _error;
  String? _handle;
  String? _offer_title;
  int? _price_cents;
  String _status = '-';

  @override
  void dispose() {
    _generation++;
    _need_context_controller.dispose();
    _buyer_budget_controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final generation = ++_generation;
    final need_context = _need_context_controller.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final buyer_budget_cents =
          (double.parse(_buyer_budget_controller.text.trim()) * 100).round();
      final token_reply = await widget.post('$IDENTITY_URL/v1/tokens',
          {'actor': 'maya', 'class': 'person'});
      if (!mounted || generation != _generation) return;
      final need = {
        'category': 'housewares',
        'budget_cents': buyer_budget_cents,
        'region': 'region-a',
        'deadline_days': 14,
        'auto_close': true,
        'context': need_context,
      };
      final result = await widget.post('$COORDINATOR_URL/v1/needs', {
        'token': token_reply['token'],
        'jurisdiction': 'region-a',
        // The coordinator does not parse this JSON string. It sends the string to the match environment.
        'envelope': jsonEncode(need),
      });
      if (!mounted || generation != _generation) return;
      final offer = result['offer'] as Map<String, dynamic>? ?? {};
      setState(() {
        _handle = result['handle'] as String?;
        _offer_title = offer['title'] as String?;
        _price_cents = (offer['price_cents'] as num?)?.toInt();
        _status = 'matched';
      });
    } catch (e) {
      if (mounted && generation == _generation) setState(() => _error = '$e');
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() async {
    final handle = _handle;
    if (handle == null || _busy) return;
    final generation = ++_generation;
    try {
      final order = await widget.get('$COORDINATOR_URL/v1/orders/$handle');
      if (!mounted || generation != _generation || handle != _handle) return;
      setState(() => _status = order['status'] as String? ?? 'unknown');
    } catch (e) {
      if (mounted && generation == _generation) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AMISAD_NAVY,
        foregroundColor: Colors.white,
        title: const Text('AmisAd - my needs and wants'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Image.asset('assets/icon-64.png', width: 40, height: 40),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'This app sends your request and budget to AmisAd. Use test data only.',
                  style: TextStyle(color: AMISAD_NAVY),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _need_context_controller,
            decoration: const InputDecoration(
              labelText: 'What do you need?',
              border: OutlineInputBorder(),
            ),
            maxLines: 2,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _buyer_budget_controller,
            decoration: const InputDecoration(
              labelText: 'Buyer budget',
              prefixText: r'$ ',
              border: OutlineInputBorder(),
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          const SizedBox(height: 12),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AMISAD_TERRACOTTA),
            onPressed: _busy ? null : _submit,
            child: Text(_busy ? 'Wait for a match...' : 'Submit'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
          if (_handle != null) ...[
            const SizedBox(height: 24),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _offer_title ?? 'Matched offer',
                      style: const TextStyle(
                        fontSize: 18,
                        color: AMISAD_NAVY,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (_price_cents != null)
                      Text('\$${(_price_cents! / 100).toStringAsFixed(2)}'),
                    const SizedBox(height: 8),
                    Text('Order status: $_status'),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: _busy ? null : _refresh,
                      child: const Text('Refresh status'),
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
